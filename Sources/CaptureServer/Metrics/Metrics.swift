import Foundation

import struct os.OSAllocatedUnfairLock

private let processStart = Date()
private struct RequestKey: Hashable { let route: String, code: Int }
private let requestCounts = OSAllocatedUnfairLock<[RequestKey: Int]>(initialState: [:])

func recordRequest(route: String, code: Int) {
  requestCounts.withLock { $0[RequestKey(route: route, code: code), default: 0] += 1 }
}

// Prometheus metric types the exposition uses.
enum MetricType: String { case counter, gauge }
private func familyHeader(_ name: String, _ type: MetricType, _ help: String) -> [String] {
  ["# HELP \(name) \(help)", "# TYPE \(name) \(type.rawValue)"]
}

// Served even when the capture gauges are not: a failed read must not blank the request,
// liveness, and capture-cli series that explain it.
func runtimeMetrics() -> String {
  var lines: [String] = []
  lines += familyHeader(
    "process_start_time_seconds", .gauge,
    "Start time of the process since the Unix epoch; a change is a restart.")
  lines.append("process_start_time_seconds \(Int(processStart.timeIntervalSince1970))")
  lines += familyHeader(
    "capture_http_requests_total", .counter,
    "HTTP requests answered, by route and status code.")
  let counts = requestCounts.withLock { $0 }
  for (key, count) in counts.sorted(by: {
    ($0.key.route, $0.key.code) < ($1.key.route, $1.key.code)
  }) {
    lines.append(
      "capture_http_requests_total{route=\"\(metricEscape(key.route))\",code=\"\(key.code)\"} \(count)"
    )
  }
  lines += familyHeader(
    "capture_main_actor_heartbeat_age_seconds", .gauge,
    "Seconds since the main actor last ran a watchdog heartbeat; the process exits past \(mainActorWatchdogLimit.components.seconds)."
  )
  lines.append(
    "capture_main_actor_heartbeat_age_seconds \(mainActorHeartbeatAge() / .seconds(1))")
  lines += familyHeader(
    "capture_database_up", .gauge,
    "1 when the last read of Capture's store succeeded; 0 also while Full Disk Access is missing."
  )
  lines.append("capture_database_up \(storeUp() ? 1 : 0)")
  lines += familyHeader(
    "capture_app_running", .gauge,
    "1 while the Capture app runs on this Mac. Only the app syncs with iCloud, so while this is 0 the store neither receives other devices' changes nor sends this Mac's."
  )
  lines.append("capture_app_running \(captureAppRunning() ? 1 : 0)")
  lines += familyHeader(
    "capture_cli_available", .gauge,
    "1 when capture-cli is installed where the server runs it for writes.")
  lines.append("capture_cli_available \(cliAvailable() ? 1 : 0)")
  lines += familyHeader(
    "capture_cli_invocations_total", .counter,
    "capture-cli runs for writes, by command and outcome: ok, rejected with an error code, error, or timeout."
  )
  let invocations = cliMetrics()
  for command in CLICommand.allCases {
    for outcome in CLIOutcome.allCases {
      lines.append(
        "capture_cli_invocations_total{command=\"\(command.rawValue)\",outcome=\"\(outcome.rawValue)\"} \(invocations[command]?[outcome] ?? 0)"
      )
    }
  }
  return lines.joined(separator: "\n") + "\n"
}

func metricEscape(_ text: String) -> String {
  text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
    .replacingOccurrences(of: "\"", with: "\\\"")
}
actor MetricsCollector {
  private(set) var exposition: String?

  func run(interval: Duration) async {
    var failed = false
    var delay = interval
    while !Task.isCancelled {
      do {
        exposition = try await collectMetrics()
        if failed { serverLogger.info("Metrics collection recovered") }
        failed = false
        delay = interval
      } catch {
        logFailure("Metrics collection failed", error: error)
        exposition = nil
        // Retry after a minute, doubling toward the interval so a lasting failure stays quiet.
        delay = failed ? min(delay * 2, interval) : min(.seconds(60), interval)
        failed = true
      }
      do { try await Task.sleep(for: delay) } catch { return }
    }
  }
}

// Capture gauges. Aggregates only: content and list names never become labels, since they
// are the user's own words. Names, labels, and label values are a contract with dashboards.
func collectMetrics() async throws -> String {
  let now = Date()
  let data = try await currentCaptures()
  var lines: [String] = []
  func family(_ name: String, _ help: String) { lines += familyHeader(name, .gauge, help) }
  func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }
  family(
    "capture_observation_timestamp_seconds",
    "When the capture gauges were read, since the Unix epoch.")
  lines.append("capture_observation_timestamp_seconds \(seconds(now))")
  family(
    "capture_database_modified_timestamp_seconds",
    "When Capture's store was last written on this Mac, since the Unix epoch; the app, capture-cli, and iCloud bookkeeping all advance it."
  )
  lines.append("capture_database_modified_timestamp_seconds \(seconds(data.databaseModified))")
  if let latest = data.captures.map(\.creationDate).max() {
    family(
      "capture_latest_creation_timestamp_seconds",
      "When the newest capture was made, since the Unix epoch; it stops advancing while no new captures reach this Mac."
    )
    lines.append("capture_latest_creation_timestamp_seconds \(seconds(latest))")
  }
  if let latest = data.captures.compactMap(\.editDate).max() {
    family(
      "capture_latest_edit_timestamp_seconds",
      "When a capture was last changed, since the Unix epoch.")
    lines.append("capture_latest_edit_timestamp_seconds \(seconds(latest))")
  }
  family(
    "capture_captures_count",
    "Captures by whether they are in Recently Deleted and whether they are filed in a list; the four series sum to every capture."
  )
  for deleted in [false, true] {
    for listed in [false, true] {
      let count = data.captures.filter {
        $0.isDeleted == deleted && ($0.listName != nil) == listed
      }.count
      lines.append(
        "capture_captures_count{deleted=\"\(deleted)\",listed=\"\(listed)\"} \(count)")
    }
  }
  family("capture_lists_count", "Lists.")
  lines.append("capture_lists_count \(data.lists.count)")
  family("capture_attachments_count", "Files attached across all captures.")
  lines.append("capture_attachments_count \(data.captures.reduce(0) { $0 + $1.attachmentCount })")
  return lines.joined(separator: "\n") + "\n"
}
