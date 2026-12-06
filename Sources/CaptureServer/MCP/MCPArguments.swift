import Foundation

// Typed tool arguments. Each rejects keys its tool does not declare. MCP rejects
// explicit nulls before decoding, so optional fields are plain optionals.

struct IDArguments: Decodable {
  let id: String
  enum CodingKeys: String, CodingKey, CaseIterable { case id }
  init(from decoder: Decoder) throws {
    id = try decoder.inputContainer(keyedBy: CodingKeys.self).decode(String.self, forKey: .id)
    guard !id.isEmpty else { throw ServerError.invalidArgument("id required") }
  }
}

struct CaptureSearchArguments: Decodable {
  let filter: Filter?
  let orderBy: Order?
  let limit: Int?
  let cursor: String?

  struct Filter: Decodable {
    let query, listName: String?
    let listed, isArchived, hasAttachments: Bool?
    let createdFrom, createdBefore, startFrom, startBefore: String?
    enum CodingKeys: String, CodingKey, CaseIterable {
      case query, listName, listed, isArchived, hasAttachments, createdFrom, createdBefore
      case startFrom, startBefore
    }
    init(from decoder: Decoder) throws {
      let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
      query = try c.decodeIfPresent(String.self, forKey: .query)
      listName = try c.decodeIfPresent(String.self, forKey: .listName)
      listed = try c.decodeIfPresent(Bool.self, forKey: .listed)
      isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived)
      hasAttachments = try c.decodeIfPresent(Bool.self, forKey: .hasAttachments)
      createdFrom = try c.decodeIfPresent(String.self, forKey: .createdFrom)
      createdBefore = try c.decodeIfPresent(String.self, forKey: .createdBefore)
      startFrom = try c.decodeIfPresent(String.self, forKey: .startFrom)
      startBefore = try c.decodeIfPresent(String.self, forKey: .startBefore)
    }
  }
  struct Order: Decodable {
    let field: CaptureSortField
    let direction: SortDirection?
    enum CodingKeys: String, CodingKey, CaseIterable { case field, direction }
    init(from decoder: Decoder) throws {
      let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
      field = try c.decode(CaptureSortField.self, forKey: .field)
      direction = try c.decodeIfPresent(SortDirection.self, forKey: .direction)
    }
  }
  enum CodingKeys: String, CodingKey, CaseIterable { case filter, orderBy, limit, cursor }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    filter = try c.decodeIfPresent(Filter.self, forKey: .filter)
    orderBy = try c.decodeIfPresent(Order.self, forKey: .orderBy)
    limit = try c.decodeIfPresent(Int.self, forKey: .limit)
    cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
  }

  var search: Search {
    var search = Search()
    if let filter {
      search.query = filter.query
      search.listName = filter.listName
      search.listed = filter.listed
      search.isArchived = filter.isArchived
      search.hasAttachments = filter.hasAttachments
      search.createdFrom = filter.createdFrom
      search.createdBefore = filter.createdBefore
      search.startFrom = filter.startFrom
      search.startBefore = filter.startBefore
    }
    if let orderBy {
      search.order = orderBy.field
      search.direction = orderBy.direction ?? .descending
    }
    return search
  }
}

struct ListSearchArguments: Decodable {
  let query: String?
  enum CodingKeys: String, CodingKey, CaseIterable { case query }
  init(from decoder: Decoder) throws {
    query = try decoder.inputContainer(keyedBy: CodingKeys.self).decodeIfPresent(
      String.self, forKey: .query)
  }
}
