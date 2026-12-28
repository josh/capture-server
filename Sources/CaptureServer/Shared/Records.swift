import Foundation

// Codes are the client contract. GraphQL reports them in extensions.code and
// MCP in the error payload; the message is a sentence for people.
enum ErrorCode: String, Encodable, Sendable {
  case invalidArgument = "INVALID_ARGUMENT"
  case notFound = "NOT_FOUND"
  case alreadyExists = "ALREADY_EXISTS"
  case forbidden = "FORBIDDEN"
  case notAuthorized = "NOT_AUTHORIZED"
  case unsupportedOperation = "UNSUPPORTED_OPERATION"
  case limitReached = "LIMIT_REACHED"
  case upstreamFailed = "UPSTREAM_FAILED"
  case internalError = "INTERNAL"
}
struct ServerError: Error, CustomStringConvertible, Sendable {
  let code: ErrorCode
  let message: String
  var description: String { message }
  static func invalidArgument(_ message: String) -> Self {
    .init(code: .invalidArgument, message: message)
  }
  static func notFound(_ message: String) -> Self { .init(code: .notFound, message: message) }
  static func forbidden(_ message: String) -> Self { .init(code: .forbidden, message: message) }
  static func notAuthorized(_ message: String) -> Self {
    .init(code: .notAuthorized, message: message)
  }
  static func unsupportedOperation(_ message: String) -> Self {
    .init(code: .unsupportedOperation, message: message)
  }
  static func upstreamFailed(_ message: String) -> Self {
    .init(code: .upstreamFailed, message: message)
  }
  static func internalError(_ message: String) -> Self {
    .init(code: .internalError, message: message)
  }
}

// Seconds between the Unix epoch and Core Data's reference date, 2001-01-01 UTC.
private let referenceDateOffset = 978_307_200.0

// A capture's id as capture-cli prints it: its creation time in Unix seconds, in the
// shortest form that reads back as the same Double. Capture has no other identity, so this
// is the only place the form is decided, and lookups compare these strings, never numbers.
func captureID(creationDate: Double) -> String {
  "\(creationDate + referenceDateOffset)"
}
func deepLinkURL(id: String) -> String { "capture://item?creationDate=\(id)" }

// One file attached to a capture. Its bytes are never read.
struct AttachmentRecord: Encodable, Sendable {
  // Position among the capture's attachments, in Capture's order; capture-cli's --index.
  let index: Int
  let name: String?
  let contentType: String?
  let byteSize: Int?
  let extractedText: String?
  let creationDate: Date?

  enum CodingKeys: String, CodingKey {
    case index, name, contentType, byteSize, extractedText, creationDate
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(index, forKey: .index)
    try c.encodeIfPresent(name, forKey: .name)
    try c.encodeIfPresent(contentType, forKey: .contentType)
    try c.encodeIfPresent(byteSize, forKey: .byteSize)
    try c.encodeIfPresent(extractedText, forKey: .extractedText)
    try c.encodeIfPresent(creationDate.map(timestamp), forKey: .creationDate)
  }
}

// One capture, with the fields capture-cli prints.
struct CaptureRecord: Encodable, Sendable {
  let id: String
  let content: String
  let creationDate: Date
  let editDate: Date?
  let startDate: Date?
  let isDeleted: Bool
  let listName: String?
  let urls: [String]
  let phoneNumbers: [String]
  let attachments: [AttachmentRecord]
  // The text Capture's own search index holds for the capture; matched, never served.
  var searchText: String? = nil

  var attachmentCount: Int { attachments.count }
  var deepLinkURL: String { CaptureServer.deepLinkURL(id: id) }

  enum CodingKeys: String, CodingKey {
    case id, content, creationDate, editDate, startDate, isDeleted, listName, urls
    case phoneNumbers, attachmentCount, deepLinkURL, attachments
  }
  func encode(to encoder: Encoder) throws {
    try encode(to: encoder, attachments: true)
  }
  // Searches leave the attachment list out, as capture-cli's list does; attachmentCount
  // stays.
  func encode(to encoder: Encoder, attachments includeAttachments: Bool) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(content, forKey: .content)
    try c.encode(timestamp(creationDate), forKey: .creationDate)
    try c.encodeIfPresent(editDate.map(timestamp), forKey: .editDate)
    try c.encodeIfPresent(startDate.map(timestamp), forKey: .startDate)
    try c.encode(isDeleted, forKey: .isDeleted)
    try c.encodeIfPresent(listName, forKey: .listName)
    try c.encode(urls, forKey: .urls)
    try c.encode(phoneNumbers, forKey: .phoneNumbers)
    try c.encode(attachmentCount, forKey: .attachmentCount)
    try c.encode(deepLinkURL, forKey: .deepLinkURL)
    if includeAttachments { try c.encode(attachments, forKey: .attachments) }
  }
}
// A capture as a search item: everything but the attachment list.
struct CaptureListing: Encodable, Sendable {
  let capture: CaptureRecord
  func encode(to encoder: Encoder) throws {
    try capture.encode(to: encoder, attachments: false)
  }
}

// One of the user's lists. Its name is its id, as in capture-cli.
struct ListRecord: Encodable, Sendable {
  let name: String
  let creationDate: Date?
  let orderIndex: Int?
  var id: String { name }

  enum CodingKeys: String, CodingKey { case id, name, creationDate, orderIndex }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(name, forKey: .name)
    try c.encodeIfPresent(creationDate.map(timestamp), forKey: .creationDate)
    try c.encodeIfPresent(orderIndex, forKey: .orderIndex)
  }
}

// Everything in scope from one read of the store.
struct CaptureData: Sendable {
  // Newest first, as capture-cli lists them.
  let captures: [CaptureRecord]
  // In Capture's order: orderIndex, then creation.
  let lists: [ListRecord]
  // The store's last write on this Mac: the newer of the file and its write-ahead log.
  let databaseModified: Date
  // Ids that more than one capture shares, which no write may target.
  let ambiguousIDs: Set<String>
  private let positions: [String: Int]

  init(
    captures: [CaptureRecord], lists: [ListRecord], databaseModified: Date,
    ambiguousIDs: Set<String>
  ) {
    self.captures = captures
    self.lists = lists
    self.databaseModified = databaseModified
    self.ambiguousIDs = ambiguousIDs
    positions = Dictionary(
      captures.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
  }

  func capture(id: String) -> CaptureRecord? { positions[id].map { captures[$0] } }
  func list(name: String) -> ListRecord? { lists.first { $0.name == name } }
}

struct CaptureSummary: Encodable, Sendable {
  let captures: Int
  let deletedCaptures: Int
  let unlistedCaptures: Int
  let attachments: Int
  let lists: Int
  let latestCreationDate: Date?
  let latestEditDate: Date?
  let databaseModified: Date
  let appRunning: Bool

  init(_ data: CaptureData, appRunning: Bool) {
    let active = data.captures.filter { !$0.isDeleted }
    captures = active.count
    deletedCaptures = data.captures.count - active.count
    unlistedCaptures = active.filter { $0.listName == nil }.count
    attachments = data.captures.reduce(0) { $0 + $1.attachmentCount }
    lists = data.lists.count
    latestCreationDate = data.captures.map(\.creationDate).max()
    latestEditDate = data.captures.compactMap(\.editDate).max()
    databaseModified = data.databaseModified
    self.appRunning = appRunning
  }
  enum CodingKeys: String, CodingKey {
    case captures, deletedCaptures, unlistedCaptures, attachments, lists, latestCreationDate
    case latestEditDate, databaseModified, appRunning
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(captures, forKey: .captures)
    try c.encode(deletedCaptures, forKey: .deletedCaptures)
    try c.encode(unlistedCaptures, forKey: .unlistedCaptures)
    try c.encode(attachments, forKey: .attachments)
    try c.encode(lists, forKey: .lists)
    try c.encodeIfPresent(latestCreationDate.map(timestamp), forKey: .latestCreationDate)
    try c.encodeIfPresent(latestEditDate.map(timestamp), forKey: .latestEditDate)
    try c.encode(timestamp(databaseModified), forKey: .databaseModified)
    try c.encode(appRunning, forKey: .appRunning)
  }
}
