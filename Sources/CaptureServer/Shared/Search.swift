import Foundation

// One filter for GraphQL and MCP searches.
enum SortDirection: String, CaseIterable, Decodable, Sendable {
  case ascending = "ASC"
  case descending = "DESC"
}
// What captures sort by. Every field is a date, so the default direction is newest first.
enum CaptureSortField: String, CaseIterable, Decodable, Sendable {
  case creationDate = "CREATION_DATE"
  case editDate = "EDIT_DATE"
  case startDate = "START_DATE"
}

struct Search: Sendable {
  var direction = SortDirection.descending
  var order = CaptureSortField.creationDate
  var query: String?
  var listName: String?
  var listed: Bool?
  var isDeleted: Bool?
  var hasAttachments: Bool?
  // Each date bound is a timestamp or YYYY-MM-DD.
  var createdFrom, createdBefore, startFrom, startBefore: String?

  // Matching captures, newest first unless ordered otherwise. Unlike capture-cli's list,
  // captures in Recently Deleted match unless isDeleted is false.
  func captures(_ data: CaptureData) throws -> [CaptureRecord] {
    let text = query?.lowercased()
    let created = try DateRange(from: createdFrom, before: createdBefore, name: "created")
    let start = try DateRange(from: startFrom, before: startBefore, name: "start")
    let matching = data.captures.filter { capture in
      (listName == nil || capture.listName == listName)
        && (listed == nil || listed == (capture.listName != nil))
        && (isDeleted == nil || isDeleted == capture.isDeleted)
        && (hasAttachments == nil || hasAttachments == (capture.attachmentCount > 0))
        && created.contains(capture.creationDate) && start.contains(capture.startDate)
        && (text == nil || text!.isEmpty || matches(capture, text!))
    }
    let descending = direction == .descending
    // Absent values sort last in either direction.
    func compare(_ a: Date?, _ b: Date?) -> Bool? {
      if a == b { return nil }
      guard let a else { return false }
      guard let b else { return true }
      return descending ? a > b : a < b
    }
    return matching.sorted { a, b in
      let result: Bool?
      switch order {
      case .creationDate: result = compare(a.creationDate, b.creationDate)
      case .editDate: result = compare(a.editDate, b.editDate)
      case .startDate: result = compare(a.startDate, b.startDate)
      }
      // Ties fall back to creation, newest first, then id, so pages are stable.
      return result
        ?? (a.creationDate == b.creationDate ? a.id > b.id : a.creationDate > b.creationDate)
    }
  }

  // Case-insensitive text in the content, a link, the list name, an attachment's name or
  // recognized text, or the text Capture's own search index holds for the capture.
  private func matches(_ capture: CaptureRecord, _ text: String) -> Bool {
    capture.content.lowercased().contains(text)
      || capture.searchText?.lowercased().contains(text) == true
      || capture.urls.contains { $0.lowercased().contains(text) }
      || capture.listName?.lowercased().contains(text) == true
      || capture.attachments.contains {
        $0.name?.lowercased().contains(text) == true
          || $0.extractedText?.lowercased().contains(text) == true
      }
  }
}

// Lists whose name contains the query, in Capture's order.
func searchLists(_ lists: [ListRecord], query: String?) -> [ListRecord] {
  guard let text = query?.lowercased(), !text.isEmpty else { return lists }
  return lists.filter { $0.name.lowercased().contains(text) }
}

// A half-open range of instants; a capture without the date matches only an unbounded
// range.
private struct DateRange {
  let from, before: Date?
  init(from: String?, before: String?, name: String) throws {
    self.from = try from.map(parseBound)
    self.before = try before.map(parseBound)
    if let lower = self.from, let upper = self.before, lower >= upper {
      throw ServerError.invalidArgument("\(name)From must precede \(name)Before")
    }
  }
  func contains(_ date: Date?) -> Bool {
    if from == nil && before == nil { return true }
    guard let date else { return false }
    return (from == nil || date >= from!) && (before == nil || date < before!)
  }
}
