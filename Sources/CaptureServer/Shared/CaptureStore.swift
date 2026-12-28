import Foundation

import struct os.OSAllocatedUnfairLock

// Reads Capture's store without the app's help. Only Sendable records leave this file.
//
// The store has its own queue instead of the main actor, so a slow disk cannot stall the
// main-actor watchdog. The in-scope tables are small and read in milliseconds, so one
// snapshot of all of them serves requests until the files change or the snapshot grows old.
private let snapshotMaxAge: Duration = .seconds(300)
private let storeQueue = DispatchQueue(label: "capture-server.store")

let defaultDatabasePath =
  NSHomeDirectory()
  + "/Library/Group Containers/group.capture.defaults/Library/Application Support/default.store"

// A file's size and modification time; Capture changes one or both on every write.
private struct FileStamp: Equatable {
  let seconds, nanoseconds: Int
  let size: Int64
  var modified: Date {
    Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanoseconds) / 1e9)
  }
}
// The store and its write-ahead log, where recent writes live until a checkpoint, and the
// same for Capture's search index, which the app updates a moment after the store.
private struct Signature: Equatable {
  let database: FileStamp
  let wal: FileStamp?
  let searchIndex: FileStamp?
  let searchIndexWAL: FileStamp?
}

// Touched only on storeQueue.
private final class StoreState: @unchecked Sendable {
  var snapshot: (data: CaptureData, signature: Signature, loaded: ContinuousClock.Instant)?
}
private let state = StoreState()
private let databasePath = OSAllocatedUnfairLock(initialState: defaultDatabasePath)
private let lastReadSucceeded = OSAllocatedUnfairLock(initialState: false)

// Sets the store to read; called once at startup, before any read.
func configureStore(path: String) { databasePath.withLock { $0 = path } }
// Whether the last read of the store succeeded, for capture_database_up.
func storeUp() -> Bool { lastReadSucceeded.withLock { $0 } }

// Everything in scope, from the snapshot when the files have not changed since it. A write
// through capture-cli passes fresh, since its own change may share the second of an
// earlier read and leave the stamps looking unchanged.
func currentCaptures(fresh: Bool = false) async throws -> CaptureData {
  try await withCheckedThrowingContinuation { continuation in
    storeQueue.async {
      let result = Result { try autoreleasepool { try readStore(fresh: fresh) } }
      lastReadSucceeded.withLock { $0 = (try? result.get()) != nil }
      continuation.resume(with: result)
    }
  }
}

private func stamp(_ path: String) throws -> FileStamp? {
  var info = stat()
  guard stat(path, &info) == 0 else {
    let code = errno
    if code == ENOENT { return nil }
    if code == EPERM || code == EACCES { throw ServerError.notAuthorized(databaseAccessMessage) }
    throw ServerError.internalError(
      "The Capture store could not be examined (\(String(cString: strerror(code))))")
  }
  return FileStamp(
    seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec,
    size: Int64(info.st_size))
}

private func readStore(fresh: Bool) throws -> CaptureData {
  let path = databasePath.withLock { $0 }
  guard let database = try stamp(path) else {
    throw ServerError.notFound(
      "No Capture store at \(path); open Capture once on this Mac to create it")
  }
  let index = searchIndexPath(path)
  let signature = Signature(
    database: database, wal: try stamp(path + "-wal"),
    searchIndex: try? stamp(index), searchIndexWAL: try? stamp(index + "-wal"))
  if !fresh, let snapshot = state.snapshot, snapshot.signature == signature,
    snapshot.loaded.duration(to: .now) < snapshotMaxAge
  {
    return snapshot.data
  }
  let started = ContinuousClock.now
  let data = try loadStore(
    path: path, modified: max(database.modified, signature.wal?.modified ?? .distantPast),
    searchText: signature.searchIndex == nil ? [:] : readSearchIndex(index))
  state.snapshot = (data, signature, .now)
  serverLogger.debug(
    "Read store",
    metadata: [
      "captures": "\(data.captures.count)", "lists": "\(data.lists.count)",
      "duration_ms": "\(started.duration(to: .now) / .milliseconds(1))",
    ])
  if !data.ambiguousIDs.isEmpty {
    serverLogger.warning(
      "Captures share an id; writes to them are refused",
      metadata: ["ids": "\(data.ambiguousIDs.count)"])
  }
  return data
}

// Core Data's table and column names. Entity numbers are reassigned whenever Capture's
// model gains an entity, and columns come and go between versions, so names are read from
// the store on every load and a column this version lacks reads as nil. Only the three
// entities below can be named: CaptureExportItem holds export integrations' API keys and is
// never read.
private enum Entity: String, CaseIterable {
  case capture = "Capture"
  case attachment = "CaptureAttachment"
  case list = "CaptureList"
}
private struct Schema {
  let database: Database
  private let tables: [Entity: String]

  init(_ database: Database) throws {
    self.database = database
    let names = Entity.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")
    var tables: [Entity: String] = [:]
    for row in try database.rows("SELECT Z_NAME FROM Z_PRIMARYKEY WHERE Z_NAME IN (\(names))") {
      guard let name = row.text("Z_NAME"), let entity = Entity(rawValue: name) else { continue }
      // Core Data names an entity's table Z plus its name in capitals.
      tables[entity] = "Z" + name.uppercased()
    }
    guard tables[.capture] != nil else {
      throw ServerError.internalError("The Capture store has no Capture entity")
    }
    self.tables = tables
  }

  private func columns(_ table: String) throws -> Set<String> {
    Set(
      try database.rows("SELECT name FROM pragma_table_info('\(table)')").compactMap {
        $0.text("name")
      })
  }
  // The wanted columns the entity's table has, plus computed columns whose source column
  // exists; no rows when the entity or every column is missing.
  func select(
    _ entity: Entity, _ wanted: [String], computed: [(source: String, sql: String)] = []
  ) throws -> [Database.Row] {
    guard let table = tables[entity] else { return [] }
    let present = try columns(table)
    let names =
      wanted.filter(present.contains) + computed.filter { present.contains($0.source) }.map(\.sql)
    guard !names.isEmpty else { return [] }
    return try database.rows("SELECT \(names.joined(separator: ", ")) FROM \(table)")
  }
}

// Capture's search index sits beside the store: GRDB's own SQLite file, with one row of
// searchable text per capture, keyed by its creation time. It includes text the store does
// not, such as words recognized in an image, so a query matches what capture-cli's would.
private func searchIndexPath(_ storePath: String) -> String {
  URL(fileURLWithPath: storePath).deletingLastPathComponent().path + "/SearchIndex.sqlite"
}
// Each capture's indexed text by id; empty when the index cannot be read, which only
// narrows searches.
private func readSearchIndex(_ path: String) -> [String: String] {
  do {
    let index = try Database(path: path)
    let columns = Set(
      try index.rows("SELECT name FROM pragma_table_info('captureSearchEntries')").compactMap {
        $0.text("name")
      })
    guard columns.isSuperset(of: ["id", "text"]) else {
      serverLogger.warning("Capture's search index has an unknown layout; searching without it")
      return [:]
    }
    var text: [String: String] = [:]
    for row in try index.rows("SELECT id, text FROM captureSearchEntries") {
      guard let id = row.double("id"), let value = row.text("text") else { continue }
      text[captureID(creationDate: id)] = value
    }
    return text
  } catch {
    logFailure("Capture's search index could not be read; searching without it", error: error)
    return [:]
  }
}

private func loadStore(path: String, modified: Date, searchText: [String: String]) throws
  -> CaptureData
{
  let database = try Database(path: path)
  // One read transaction, so every table is seen as of the same moment.
  _ = try database.rows("BEGIN")
  defer { _ = try? database.rows("COMMIT") }
  let schema = try Schema(database)

  let listRows = try schema.select(.list, ["Z_PK", "ZNAME", "ZCREATIONDATE", "ZORDERINDEX"])
  var listNames: [Int: String] = [:]
  var lists: [ListRecord] = []
  for row in listRows {
    guard let key = row.int("Z_PK"), let name = row.text("ZNAME") else { continue }
    listNames[key] = name
    lists.append(
      ListRecord(
        name: name, creationDate: row.date("ZCREATIONDATE"), orderIndex: row.int("ZORDERINDEX")))
  }
  lists.sort {
    switch ($0.orderIndex, $1.orderIndex) {
    case (let a?, let b?) where a != b: return a < b
    case (.some, nil): return true
    case (nil, .some): return false
    default:
      return ($0.creationDate ?? .distantPast, $0.name) < ($1.creationDate ?? .distantPast, $1.name)
    }
  }

  // Attachment bytes are never selected. Core Data keeps large data in a file beside the
  // store and leaves a short reference in the column, so only the length, the marker byte,
  // and a reference short enough to be one are read.
  let attachmentRows = try schema.select(
    .attachment,
    [
      "Z_PK", "ZCAPTURE", "ZNAME", "ZCONTENTTYPEIDENTIFIER", "ZEXTRACTEDTEXT", "ZCREATIONDATE",
      "ZORDERINDEX",
    ],
    computed: [
      ("ZFILEDATA", "length(ZFILEDATA) AS FILE_LENGTH"),
      ("ZFILEDATA", "hex(substr(ZFILEDATA, 1, 1)) AS FILE_MARKER"),
      ("ZFILEDATA", "CASE WHEN length(ZFILEDATA) <= 64 THEN ZFILEDATA END AS FILE_REFERENCE"),
    ])
  let externalData =
    URL(fileURLWithPath: path).deletingLastPathComponent().path + "/."
    + URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    + "_SUPPORT/_EXTERNAL_DATA/"
  var attachmentsByCapture: [Int: [Database.Row]] = [:]
  for row in attachmentRows {
    guard let capture = row.int("ZCAPTURE") else { continue }
    attachmentsByCapture[capture, default: []].append(row)
  }
  func attachments(_ capture: Int) -> [AttachmentRecord] {
    let rows = (attachmentsByCapture[capture] ?? []).sorted {
      switch ($0.int("ZORDERINDEX"), $1.int("ZORDERINDEX")) {
      case (let a?, let b?) where a != b: return a < b
      case (.some, nil): return true
      case (nil, .some): return false
      default:
        return ($0.double("ZCREATIONDATE") ?? 0, $0.int("Z_PK") ?? 0)
          < ($1.double("ZCREATIONDATE") ?? 0, $1.int("Z_PK") ?? 0)
      }
    }
    return rows.enumerated().map { index, row in
      AttachmentRecord(
        index: index, name: row.text("ZNAME"), contentType: row.text("ZCONTENTTYPEIDENTIFIER"),
        byteSize: byteSize(row, externalData: externalData),
        extractedText: row.text("ZEXTRACTEDTEXT"), creationDate: row.date("ZCREATIONDATE"))
    }
  }

  let captureRows = try schema.select(
    .capture,
    [
      "Z_PK", "ZCONTENT", "ZCREATIONDATE", "ZEDITDATE", "ZSELECTEDSTARTDATE", "ZISARCHIVED",
      "ZDELETIONDATE", "ZLIST", "ZURLS", "ZPHONENUMBERS",
    ])
  var captures: [(created: Double, record: CaptureRecord)] = []
  var seen: [String: Int] = [:]
  for row in captureRows {
    guard let key = row.int("Z_PK"), let created = row.double("ZCREATIONDATE") else { continue }
    let id = captureID(creationDate: created)
    seen[id, default: 0] += 1
    let content = row.text("ZCONTENT") ?? ""
    captures.append(
      (
        created,
        CaptureRecord(
          id: id,
          // Core Data stores the empty string and NULL alike; capture-cli prints both as "".
          content: content,
          creationDate: Date(timeIntervalSinceReferenceDate: created),
          editDate: row.date("ZEDITDATE"), startDate: row.date("ZSELECTEDSTARTDATE"),
          // Capture 3.11 moved archived captures into Recently Deleted: newly deleted
          // captures set both ZISARCHIVED and ZDELETIONDATE, while captures archived before
          // 3.11 keep ZISARCHIVED set with a NULL ZDELETIONDATE and never expire.
          isDeleted: (row.bool("ZISARCHIVED") ?? false) || row.date("ZDELETIONDATE") != nil,
          listName: row.int("ZLIST").flatMap { listNames[$0] },
          // Capture stores the links and phone numbers it found in the content a moment after
          // saving it; until then capture-cli finds them itself, and so does the server.
          urls: row.blob("ZURLS") == nil
            ? detected(.link, in: content) : row.archivedStrings("ZURLS"),
          phoneNumbers: row.blob("ZPHONENUMBERS") == nil
            ? detected(.phoneNumber, in: content) : row.archivedStrings("ZPHONENUMBERS"),
          attachments: attachments(key), searchText: searchText[id])
      ))
  }
  captures.sort { ($0.created, $0.record.id) > ($1.created, $1.record.id) }
  return CaptureData(
    captures: captures.map(\.record), lists: lists, databaseModified: modified,
    ambiguousIDs: Set(seen.filter { $0.value > 1 }.keys))
}

// An attachment's size in bytes. Core Data's external-storage columns start with a marker:
// 01 for bytes kept inline after it, 02 for the name of a file in the store's
// _EXTERNAL_DATA folder. A column without the marker holds the bytes themselves. Nil when
// the file cannot be found, as in a copy of the store made without that folder.
private func byteSize(_ row: Database.Row, externalData: String) -> Int? {
  guard let length = row.int("FILE_LENGTH") else { return nil }
  switch row.text("FILE_MARKER") {
  case "01": return length - 1
  case "02":
    guard let reference = row.blob("FILE_REFERENCE"), reference.count > 1 else { return nil }
    let name = String(decoding: reference.dropFirst().prefix { $0 != 0 }, as: UTF8.self)
    guard name.range(of: #"^[A-Za-z0-9-]+\z"#, options: .regularExpression) != nil else {
      return nil
    }
    var info = stat()
    guard stat(externalData + name, &info) == 0 else { return nil }
    return Int(info.st_size)
  default: return length
  }
}

// Links or phone numbers in text, in order and without repeats, as NSDataDetector finds
// them.
private func detected(_ type: NSTextCheckingResult.CheckingType, in text: String) -> [String] {
  guard !text.isEmpty, let detector = try? NSDataDetector(types: type.rawValue) else { return [] }
  var seen = Set<String>()
  return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
    type == .link ? $0.url?.absoluteString : $0.phoneNumber
  }.filter { seen.insert($0).inserted }
}
