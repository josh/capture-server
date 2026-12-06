import Foundation
import Logging

import struct os.OSAllocatedUnfairLock

// Runs capture-cli for every write. Capture has no other write path a third party can use:
// the CLI is signed into the app's group container and saves through Core Data, so the
// app's search index, Spotlight, and iCloud export see the change. Reads never use it.

let defaultCLIPath =
  "/Applications/Capture.app/Contents/Helpers/CaptureCLI.app/Contents/MacOS/capture-cli"

// The capture-cli commands the server runs; the raw value is the metric label.
enum CLICommand: String, CaseIterable, Sendable {
  case add, update, archive, delete
  case addList = "add_list"
  var argument: String { self == .addList ? "add-list" : rawValue }
}
// How one run ended: ok, rejected when capture-cli refused with an error code, error when
// it failed some other way, timeout when it did not finish in time.
enum CLIOutcome: String, CaseIterable, Sendable {
  case ok, rejected, error, timeout
}

private struct CLISettings: Sendable {
  var path = defaultCLIPath
  var timeout: Duration = .seconds(20)
  // Why writes are refused, when they are.
  var refusal: String?
}
private let settings = OSAllocatedUnfairLock(initialState: CLISettings())
private let invocations = OSAllocatedUnfairLock<[CLICommand: [CLIOutcome: Int]]>(
  initialState: [:])
private let running = OSAllocatedUnfairLock(initialState: 0)

// Called once at startup. A server reading a copy of the store must not write to the real
// one, so it writes only to a stand-in named by CAPTURE_CLI_PATH.
func configureCLI(_ config: ServerConfig) {
  settings.withLock {
    $0.path = config.cliPath ?? defaultCLIPath
    $0.timeout = config.cliTimeout
    if config.databasePath != defaultDatabasePath && config.cliPath == nil {
      $0.refusal =
        "Writes are refused while the server reads a copy of the store; set \(ConfigVariable.cliPath.rawValue) to a stand-in to test them"
    }
  }
}
func cliMetrics() -> [CLICommand: [CLIOutcome: Int]] { invocations.withLock { $0 } }
// Whether capture-cli is where the server will run it.
func cliAvailable() -> Bool {
  access(settings.withLock { $0.path }, X_OK) == 0
}
// Whether a capture-cli run is in progress, which keeps an idle server from exiting.
func cliRunning() -> Bool { running.withLock { $0 > 0 } }

// What a write command printed in data. Only the fields the server reads back are decoded.
struct CLIWritten: Decodable, Sendable {
  var id: String?
  var name: String?
  private enum CodingKeys: String, CodingKey { case id, name }
  init(from decoder: Decoder) throws {
    guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
    id = try? c.decode(String.self, forKey: .id)
    name = try? c.decode(String.self, forKey: .name)
  }
}
private struct Envelope: Decodable {
  struct Failure: Decodable {
    let code: String
    let message: String
  }
  let ok: Bool
  let data: CLIWritten?
  let error: Failure?
}

// Writes run one at a time, in arrival order: capture-cli opens the store afresh each run,
// and two at once would race each other's reads. Actors are reentrant, so this is a queue
// of waiters rather than actor isolation.
private actor WriteLock {
  private var busy = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  func acquire() async {
    guard busy else {
      busy = true
      return
    }
    await withCheckedContinuation { waiters.append($0) }
  }
  func release() {
    if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
  }
}
private let writeLock = WriteLock()
// A write starts only if it can still finish inside the 60-second request deadline.
private let writeBudget: Duration = .seconds(50)

// Runs one write command and returns what it printed in data. Nothing is retried: a write
// that failed partway may have been saved.
func runCLI(_ command: CLICommand, _ arguments: [String]) async throws -> CLIWritten {
  let current = settings.withLock { $0 }
  if let refusal = current.refusal { throw ServerError.unsupportedOperation(refusal) }
  guard access(current.path, X_OK) == 0 else {
    throw ServerError.unsupportedOperation(
      "capture-cli is not at \(current.path); install Capture 2.15 or later in /Applications, or set \(ConfigVariable.cliPath.rawValue)"
    )
  }
  let arrived = ContinuousClock.now
  await writeLock.acquire()
  // Released by the run itself, so a caller that leaves cannot free the lock early.
  let waited = arrived.duration(to: .now)
  if Task.isCancelled || waited + current.timeout > writeBudget {
    await writeLock.release()
    throw ServerError.upstreamFailed(
      "capture-cli is busy with other writes; nothing was written, try again")
  }
  running.withLock { $0 += 1 }
  // Detached, so the HTTP deadline cancelling the request cannot cut a started write short.
  let run = Task.detached {
    defer { running.withLock { $0 -= 1 } }
    return await spawn(
      path: current.path, arguments: [command.argument] + arguments, timeout: current.timeout)
  }
  let raw = await run.value
  await writeLock.release()
  let (outcome, result, cliCode) = interpret(raw, timeout: current.timeout)
  invocations.withLock { $0[command, default: [:]][outcome, default: 0] += 1 }
  var metadata: Logger.Metadata = [
    "command": "\(command.argument)", "outcome": "\(outcome.rawValue)",
    "duration_ms": "\(raw.duration / .milliseconds(1))",
  ]
  if let status = raw.status { metadata["exit_status"] = "\(status)" }
  if case .failure(let error as ServerError) = result {
    metadata["code"] = "\(error.code.rawValue)"
    if let cliCode { metadata["cli_code"] = "\(cliCode)" }
  }
  // Arguments and output hold the user's notes, so neither is logged.
  serverLogger.log(
    level: outcome == .ok ? .info : cliCode == "invalidUsage" ? .warning : .notice,
    "capture-cli", metadata: metadata)
  return try result.get()
}

private struct RawRun: Sendable {
  var status: Int32?
  var signaled = false
  var stdout = Data()
  var overflow = false
  var timedOut = false
  var launchFailure: String?
  var duration: Duration = .zero
}

// The outcome, the result, and capture-cli's own error code when it gave one.
private func interpret(_ raw: RawRun, timeout: Duration) -> (
  CLIOutcome, Result<CLIWritten, Error>, String?
) {
  let maybeSaved = "the change may have been saved, so read the capture before trying again"
  if let failure = raw.launchFailure {
    return (
      .error, .failure(ServerError.upstreamFailed("capture-cli could not start: \(failure)")), nil
    )
  }
  if raw.timedOut {
    return (
      .timeout,
      .failure(
        ServerError.upstreamFailed(
          "capture-cli did not finish in \(timeout.components.seconds) seconds; \(maybeSaved)")),
      nil
    )
  }
  guard !raw.overflow, let envelope = try? JSONDecoder().decode(Envelope.self, from: raw.stdout)
  else {
    let how = raw.signaled ? "was killed" : "answered something unreadable"
    return (.error, .failure(ServerError.upstreamFailed("capture-cli \(how); \(maybeSaved)")), nil)
  }
  if envelope.ok {
    guard raw.status == 0 else {
      return (
        .error,
        .failure(
          ServerError.upstreamFailed(
            "capture-cli reported success but exited with status \(raw.status ?? -1); \(maybeSaved)"
          )), nil
      )
    }
    return (.ok, .success(envelope.data ?? CLIWritten(empty: ())), nil)
  }
  guard let error = envelope.error else {
    return (
      .error, .failure(ServerError.upstreamFailed("capture-cli failed without a reason")), nil
    )
  }
  let code: ErrorCode
  switch error.code {
  case "captureNotFound", "listNotFound", "attachmentNotFound": code = .notFound
  case "emptyContent", "emptyListName", "nothingToUpdate", "invalidUsage": code = .invalidArgument
  case "listExists": code = .alreadyExists
  case "limitReached": code = .limitReached
  default: code = .upstreamFailed
  }
  return (.rejected, .failure(ServerError(code: code, message: error.message)), error.code)
}
extension CLIWritten {
  fileprivate init(empty: Void) {}
}

private let maxStdout = 4 << 20
private let maxStderr = 64 << 10

// Starts capture-cli without a shell and collects what it prints. Both pipes are drained
// while it runs, so a large answer cannot block it. On timeout it is asked to stop, then
// killed; if a pipe still never closes, the run is given up on a little later regardless.
private func spawn(path: String, arguments: [String], timeout: Duration) async -> RawRun {
  let started = ContinuousClock.now
  let process = Process()
  process.executableURL = URL(fileURLWithPath: path)
  process.arguments = arguments
  // capture-cli reads an attachment from stdin; none is ever sent.
  process.standardInput = FileHandle.nullDevice
  process.currentDirectoryURL = URL(fileURLWithPath: "/")
  process.environment = ProcessInfo.processInfo.environment.filter {
    !$0.key.hasPrefix("CAPTURE_")
  }
  let stdout = Pipe()
  let stderr = Pipe()
  process.standardOutput = stdout
  process.standardError = stderr

  let result = OSAllocatedUnfairLock(initialState: RawRun())
  let settled = OSAllocatedUnfairLock<CheckedContinuation<RawRun, Never>?>(initialState: nil)
  let finish: @Sendable () -> Void = {
    let run = result.withLock {
      $0.duration = started.duration(to: .now)
      return $0
    }
    settled.withLock {
      $0?.resume(returning: run)
      $0 = nil
    }
  }
  return await withCheckedContinuation { continuation in
    settled.withLock { $0 = continuation }
    let group = DispatchGroup()
    group.enter()
    process.terminationHandler = { process in
      result.withLock {
        $0.status = process.terminationStatus
        $0.signaled = process.terminationReason == .uncaughtSignal
      }
      group.leave()
    }
    do {
      try process.run()
    } catch {
      result.withLock { $0.launchFailure = error.localizedDescription }
      finish()
      return
    }
    for (pipe, limit, isStdout) in [(stdout, maxStdout, true), (stderr, maxStderr, false)] {
      group.enter()
      DispatchQueue.global().async {
        let (data, overflow) = readAll(pipe.fileHandleForReading, limit: limit)
        if isStdout {
          result.withLock {
            $0.stdout = data
            $0.overflow = overflow
          }
        }
        group.leave()
      }
    }
    group.notify(queue: .global()) { finish() }
    let pid = process.processIdentifier
    let seconds = Double(timeout.components.seconds)
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
      guard process.isRunning else { return }
      result.withLock { $0.timedOut = true }
      process.terminate()
      DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
        if process.isRunning { kill(pid, SIGKILL) }
      }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + seconds + 5) {
      result.withLock { $0.timedOut = true }
      finish()
    }
  }
}

// Reads a pipe to its end, keeping at most limit bytes.
private func readAll(_ handle: FileHandle, limit: Int) -> (Data, overflow: Bool) {
  var data = Data()
  var overflow = false
  while let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty {
    if data.count + chunk.count > limit {
      overflow = true
    } else {
      data.append(chunk)
    }
  }
  return (data, overflow)
}
