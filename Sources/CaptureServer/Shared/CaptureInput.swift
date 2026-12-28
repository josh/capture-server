import Foundation

// Write inputs, checked here before capture-cli runs. Text is kept exactly as given, since
// a capture's whitespace and newlines are its content; it only has to fit in an argument.

private let maxContentBytes = 262_144
private let maxNameBytes = 1024

private func text(
  _ value: String?, _ key: some CodingKey, maxBytes: Int, required: Bool
) throws -> String? {
  guard let value else {
    if required { throw ServerError.invalidArgument("\(key.stringValue) is required") }
    return nil
  }
  guard value.contains(where: { !$0.isWhitespace }) else {
    throw ServerError.invalidArgument("\(key.stringValue) must contain text")
  }
  guard !value.unicodeScalars.contains("\0") else {
    throw ServerError.invalidArgument("\(key.stringValue) must not contain NUL characters")
  }
  guard value.utf8.count <= maxBytes else {
    throw ServerError.invalidArgument("\(key.stringValue) must be at most \(maxBytes) bytes")
  }
  return value
}
private func id(_ value: String, _ key: some CodingKey) throws -> String {
  guard !value.isEmpty else { throw ServerError.invalidArgument("\(key.stringValue) is required") }
  return value
}

struct AddCaptureInput: Decodable, Sendable {
  let content: String
  let listName: String?
  // Already in capture-cli's form.
  let startDate: String?

  enum CodingKeys: String, CodingKey, CaseIterable { case content, listName, startDate }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    content = try text(
      c.decodeIfPresent(String.self, forKey: .content), CodingKeys.content,
      maxBytes: maxContentBytes, required: true)!
    listName = try text(
      c.decodeIfPresent(String.self, forKey: .listName), CodingKeys.listName,
      maxBytes: maxNameBytes, required: false)
    startDate = try c.decodeIfPresent(String.self, forKey: .startDate).map {
      cliTimestamp(try parseTimestamp($0))
    }
  }
}

struct UpdateCaptureInput: Decodable, Sendable {
  let id: String
  let content: String?
  let listName: String?
  let clearList: Bool
  // Already in capture-cli's form.
  let startDate: String?
  let clearStartDate: Bool

  enum CodingKeys: String, CodingKey, CaseIterable {
    case id, content, listName, clearList, startDate, clearStartDate
  }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    id = try CaptureServer.id(c.decode(String.self, forKey: .id), CodingKeys.id)
    content = try text(
      c.decodeIfPresent(String.self, forKey: .content), CodingKeys.content,
      maxBytes: maxContentBytes, required: false)
    listName = try text(
      c.decodeIfPresent(String.self, forKey: .listName), CodingKeys.listName,
      maxBytes: maxNameBytes, required: false)
    clearList = try c.decodeIfPresent(Bool.self, forKey: .clearList) ?? false
    startDate = try c.decodeIfPresent(String.self, forKey: .startDate).map {
      cliTimestamp(try parseTimestamp($0))
    }
    clearStartDate = try c.decodeIfPresent(Bool.self, forKey: .clearStartDate) ?? false
    if listName != nil && clearList {
      throw ServerError.invalidArgument("Use either listName or clearList, not both")
    }
    if startDate != nil && clearStartDate {
      throw ServerError.invalidArgument("Use either startDate or clearStartDate, not both")
    }
    guard content != nil || listName != nil || clearList || startDate != nil || clearStartDate
    else {
      throw ServerError.invalidArgument(
        "Give at least one of content, listName, clearList, startDate, or clearStartDate")
    }
  }
}

struct AddListInput: Decodable, Sendable {
  let name: String

  enum CodingKeys: String, CodingKey, CaseIterable { case name }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    name = try text(
      c.decodeIfPresent(String.self, forKey: .name), CodingKeys.name, maxBytes: maxNameBytes,
      required: true)!
  }
}

// One capture to delete or restore.
struct CaptureIDInput: Decodable, Sendable {
  let id: String
  enum CodingKeys: String, CodingKey, CaseIterable { case id }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    id = try CaptureServer.id(c.decode(String.self, forKey: .id), CodingKeys.id)
  }
}
