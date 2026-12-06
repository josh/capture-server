import Foundation

// Typed collection arguments. GraphQL has already checked their types and filled
// defaults; decoding gives resolvers named fields instead of map lookups.

struct GraphQLCaptureSearch: Decodable {
  let filter: Filter?
  let orderBy: Order?
  let limit, offset: Int

  struct Filter: Decodable, Sendable {
    let query, listName: String?
    let listed, isArchived, hasAttachments: Bool?
    let createdFrom, createdBefore, startFrom, startBefore: String?
  }
  struct Order: Decodable, Sendable {
    let field: CaptureSortField
    let direction: SortDirection?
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

struct GraphQLListSearch: Decodable {
  let query: String?
}

struct GraphQLIDArguments: Decodable {
  let id: String
}

struct GraphQLInput<Input: Decodable>: Decodable {
  let input: Input
}
