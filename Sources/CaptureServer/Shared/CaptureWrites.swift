import Foundation

// Every write, shared by GraphQL and MCP: check against the store, run capture-cli, and read
// the result back from the store, so a write returns the same record a read would. Changes
// reach other devices only while the Capture app runs, since only it syncs with iCloud.

// The capture an id names, refusing an id that more than one capture shares.
private func existing(_ id: String, in data: CaptureData) throws -> CaptureRecord {
  guard let capture = data.capture(id: id) else {
    throw ServerError.notFound("No capture has id \(id)")
  }
  guard !data.ambiguousIDs.contains(id) else {
    throw ServerError.invalidArgument(
      "More than one capture has id \(id); change it in the Capture app instead")
  }
  return capture
}
private func requireList(_ name: String, in data: CaptureData) throws {
  guard data.list(name: name) != nil else {
    throw ServerError.notFound("No list is named \(name); lists names them, and addList makes one")
  }
}
// The capture as stored after a write that capture-cli reported as saved.
private func reread(_ id: String) async throws -> CaptureRecord {
  guard let capture = try await currentCaptures(fresh: true).capture(id: id) else {
    throw ServerError.upstreamFailed(
      "capture-cli saved the change, but capture \(id) is not in the store yet; read it again shortly"
    )
  }
  return capture
}

func addCapture(_ input: AddCaptureInput) async throws -> CaptureRecord {
  if let listName = input.listName { try requireList(listName, in: try await currentCaptures()) }
  let started = Date()
  var arguments = ["--content", input.content]
  if let listName = input.listName { arguments += ["--list", listName] }
  let written = try await runCLI(.add, arguments)
  let id: String
  if let writtenID = written.id {
    id = writtenID
  } else {
    // Without an id in capture-cli's answer, the newest capture with this content made
    // since the write began is the one it added.
    let data = try await currentCaptures(fresh: true)
    guard
      let capture = data.captures.first(where: {
        $0.content == input.content && $0.creationDate >= started.addingTimeInterval(-1)
      })
    else {
      throw ServerError.upstreamFailed(
        "capture-cli saved the capture, but it is not in the store yet; search for it shortly")
    }
    guard input.startDate != nil else { return capture }
    id = capture.id
  }
  if let startDate = input.startDate {
    // capture-cli add has no --start-date option, so set it with a follow-up update.
    do {
      _ = try await runCLI(.update, ["--id", id, "--start-date", startDate])
    } catch let error as ServerError {
      throw ServerError(
        code: error.code,
        message: "Capture \(id) was added, but setting startDate failed: \(error.message)")
    }
  }
  return try await reread(id)
}

func updateCapture(_ input: UpdateCaptureInput) async throws -> CaptureRecord {
  let data = try await currentCaptures()
  _ = try existing(input.id, in: data)
  if let listName = input.listName { try requireList(listName, in: data) }
  var arguments = ["--id", input.id]
  if let content = input.content { arguments += ["--content", content] }
  if let listName = input.listName { arguments += ["--list", listName] }
  if input.clearList { arguments.append("--clear-list") }
  if let startDate = input.startDate { arguments += ["--start-date", startDate] }
  if input.clearStartDate { arguments.append("--clear-start-date") }
  _ = try await runCLI(.update, arguments)
  return try await reread(input.id)
}

// Moves a capture to Recently Deleted for 30 days; restoreCapture reverses it.
func deleteCapture(id: String) async throws -> CaptureRecord {
  _ = try existing(id, in: try await currentCaptures())
  _ = try await runCLI(.delete, ["--id", id])
  return try await reread(id)
}

func restoreCapture(id: String) async throws -> CaptureRecord {
  _ = try existing(id, in: try await currentCaptures())
  _ = try await runCLI(.restore, ["--id", id])
  return try await reread(id)
}

func addList(_ input: AddListInput) async throws -> ListRecord {
  guard try await currentCaptures().list(name: input.name) == nil else {
    throw ServerError(code: .alreadyExists, message: "A list is already named \(input.name)")
  }
  let written = try await runCLI(.addList, ["--name", input.name])
  let name = written.name ?? input.name
  guard let list = try await currentCaptures(fresh: true).list(name: name) else {
    throw ServerError.upstreamFailed(
      "capture-cli saved the list, but it is not in the store yet; read the lists again shortly")
  }
  return list
}
