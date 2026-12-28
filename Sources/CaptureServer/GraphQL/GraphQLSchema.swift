import Foundation
import GraphQL

// Resolvers receive the Swift record their parent field returned.
func record<Source>(_ source: any Sendable, as _: Source.Type) throws -> Source {
  guard let value = source as? Source else {
    throw ServerError.internalError("Unexpected GraphQL source; expected \(Source.self)")
  }
  return value
}
func field<Source, Value: Sendable>(
  _ type: GraphQLOutputType, _ value: @escaping @Sendable (Source) throws -> Value,
  description: String? = nil
) -> GraphQLField {
  GraphQLField(
    type: type, description: description,
    resolve: { source, _, _, _ in try value(record(source, as: Source.self)) })
}
func requestContext(_ context: (any Sendable)?) throws -> GraphQLContext {
  guard let context = context as? GraphQLContext else {
    throw ServerError.internalError("Missing GraphQL request context")
  }
  return context
}
private func captures(_ context: (any Sendable)?) async throws -> CaptureData {
  try await requestContext(context).captures()
}
struct PageInfo: Sendable {
  let offset, limit: Int
  let hasNextPage, hasPreviousPage: Bool
}
struct GraphQLPage<Item: Sendable>: Sendable {
  let items: [Item]
  let totalCount: Int
  let pageInfo: PageInfo
}
func page<Item: Sendable>(_ values: [Item], limit: Int, offset: Int) throws -> GraphQLPage<Item> {
  guard (1...100).contains(limit), offset >= 0 else {
    throw ServerError.invalidArgument("limit must be 1...100 and offset must be nonnegative")
  }
  let start = min(offset, values.count)
  let end = min(start + limit, values.count)
  return GraphQLPage(
    items: Array(values[start..<end]), totalCount: values.count,
    pageInfo: PageInfo(
      offset: offset, limit: limit, hasNextPage: end < values.count,
      hasPreviousPage: offset > 0 && !values.isEmpty))
}

// One read per HTTP execution, shared by every field and root alias, so a query sees one
// copy even if Capture writes while it runs. A Task caches failures as well as successes and
// coalesces concurrent resolver calls.
actor GraphQLContext {
  private var data: Task<CaptureData, Error>?
  func captures() async throws -> CaptureData {
    if data == nil { data = Task { try await currentCaptures() } }
    return try await data!.value
  }
}

func makeSchema() throws -> GraphQLSchema {
  func enumeration(_ name: String, _ values: [String], descriptions: [String: String] = [:])
    throws -> GraphQLEnumType
  {
    try GraphQLEnumType(
      name: name,
      values: GraphQLEnumValueMap(
        uniqueKeysWithValues: values.map {
          ($0, GraphQLEnumValue(value: .string($0), description: descriptions[$0]))
        }))
  }
  let dateTime = try GraphQLScalarType(
    name: "DateTime", description: "RFC 3339 timestamp with an explicit offset, serialized in UTC.",
    // Every output date comes from timestamp() and is already canonical UTC.
    serialize: { value in
      guard let text = value as? String else {
        throw ServerError.internalError("DateTime output is not a string")
      }
      return .string(text)
    },
    parseValue: { value in
      _ = try parseTimestamp(value.stringValue())
      return value
    },
    parseLiteral: { node in
      let value = try valueFromASTUntyped(valueAST: node)
      _ = try parseTimestamp(value.stringValue())
      return value
    })
  let direction = try enumeration(
    "SortDirection", SortDirection.allCases.map(\.rawValue),
    descriptions: ["ASC": "Earliest first.", "DESC": "Latest first."])
  let sortField = try enumeration(
    "CaptureSortField", CaptureSortField.allCases.map(\.rawValue),
    descriptions: [
      "CREATION_DATE": "When the capture was made.",
      "EDIT_DATE": "When the capture was last changed.",
      "START_DATE": "The start date the user set; captures without one sort last.",
    ])
  let nonNullInt = GraphQLNonNull(GraphQLInt)
  let nonNullString = GraphQLNonNull(GraphQLString)
  let nonNullBoolean = GraphQLNonNull(GraphQLBoolean)
  let nonNullStrings = GraphQLNonNull(GraphQLList(nonNullString))
  func date<Source>(_ value: KeyPath<Source, Date?> & Sendable, _ description: String)
    -> GraphQLField
  {
    field(
      dateTime, { (item: Source) in item[keyPath: value].map(timestamp) },
      description: description)
  }

  let attachment = try GraphQLObjectType(
    name: "Attachment", description: "A file attached to a capture. Its contents are not served.",
    fields: [
      "index": field(nonNullInt, \AttachmentRecord.index, description: FieldDocs.Attachment.index),
      "name": field(GraphQLString, \AttachmentRecord.name, description: FieldDocs.Attachment.name),
      "contentType": field(
        GraphQLString, \AttachmentRecord.contentType,
        description: FieldDocs.Attachment.contentType),
      "byteSize": field(
        GraphQLInt, \AttachmentRecord.byteSize, description: FieldDocs.Attachment.byteSize),
      "extractedText": field(
        GraphQLString, \AttachmentRecord.extractedText,
        description: FieldDocs.Attachment.extractedText),
      "creationDate": date(\AttachmentRecord.creationDate, FieldDocs.Attachment.creationDate),
    ])
  let capture = try GraphQLObjectType(
    name: "Capture", description: "A note in Capture.",
    fields: [
      "id": field(GraphQLNonNull(GraphQLID), \CaptureRecord.id, description: FieldDocs.Capture.id),
      "content": field(
        nonNullString, \CaptureRecord.content, description: FieldDocs.Capture.content),
      "creationDate": field(
        GraphQLNonNull(dateTime), { (capture: CaptureRecord) in timestamp(capture.creationDate) },
        description: FieldDocs.Capture.creationDate),
      "editDate": date(\CaptureRecord.editDate, FieldDocs.Capture.editDate),
      "startDate": date(\CaptureRecord.startDate, FieldDocs.Capture.startDate),
      "isDeleted": field(
        nonNullBoolean, \CaptureRecord.isDeleted, description: FieldDocs.Capture.isDeleted),
      "listName": field(
        GraphQLString, \CaptureRecord.listName, description: FieldDocs.Capture.listName),
      "urls": field(nonNullStrings, \CaptureRecord.urls, description: FieldDocs.Capture.urls),
      "phoneNumbers": field(
        nonNullStrings, \CaptureRecord.phoneNumbers, description: FieldDocs.Capture.phoneNumbers),
      "attachmentCount": field(
        nonNullInt, \CaptureRecord.attachmentCount,
        description: FieldDocs.Capture.attachmentCount),
      "deepLinkURL": field(
        nonNullString, \CaptureRecord.deepLinkURL, description: FieldDocs.Capture.deepLinkURL),
      "attachments": field(
        GraphQLNonNull(GraphQLList(GraphQLNonNull(attachment))), \CaptureRecord.attachments,
        description: FieldDocs.Capture.attachments),
    ])
  let list = try GraphQLObjectType(
    name: "CaptureList", description: "A list captures can be filed in.",
    fields: [
      "id": field(GraphQLNonNull(GraphQLID), \ListRecord.id, description: FieldDocs.List.id),
      "name": field(nonNullString, \ListRecord.name, description: FieldDocs.List.name),
      "creationDate": date(\ListRecord.creationDate, FieldDocs.List.creationDate),
      "orderIndex": field(
        GraphQLInt, \ListRecord.orderIndex, description: FieldDocs.List.orderIndex),
    ])

  let pageInfo = try GraphQLObjectType(
    name: "PageInfo",
    fields: [
      "offset": field(nonNullInt, \PageInfo.offset, description: "Requested zero-based offset."),
      "limit": field(nonNullInt, \PageInfo.limit, description: "Requested maximum page size."),
      "hasNextPage": field(
        nonNullBoolean, \PageInfo.hasNextPage,
        description: "Whether results exist after this page."),
      "hasPreviousPage": field(
        nonNullBoolean, \PageInfo.hasPreviousPage,
        description: "Whether matching results exist before the requested offset."),
    ])
  let capturePage = try GraphQLObjectType(
    name: "CapturePage",
    fields: [
      "items": field(
        GraphQLNonNull(GraphQLList(GraphQLNonNull(capture))), \GraphQLPage<CaptureRecord>.items,
        description: FieldDocs.Page.captures),
      "totalCount": field(
        nonNullInt, \GraphQLPage<CaptureRecord>.totalCount,
        description: FieldDocs.Page.totalCount),
      "pageInfo": field(
        GraphQLNonNull(pageInfo), \GraphQLPage<CaptureRecord>.pageInfo,
        description: "Position and availability of neighboring pages."),
    ])
  let summary = try GraphQLObjectType(
    name: "Summary",
    description: "Counts of captures, attachments, and lists, and how current the store is.",
    fields: [
      "captures": field(
        nonNullInt, \CaptureSummary.captures, description: FieldDocs.Summary.captures),
      "deletedCaptures": field(
        nonNullInt, \CaptureSummary.deletedCaptures,
        description: FieldDocs.Summary.deletedCaptures),
      "unlistedCaptures": field(
        nonNullInt, \CaptureSummary.unlistedCaptures,
        description: FieldDocs.Summary.unlistedCaptures),
      "attachments": field(
        nonNullInt, \CaptureSummary.attachments, description: FieldDocs.Summary.attachments),
      "lists": field(nonNullInt, \CaptureSummary.lists, description: FieldDocs.Summary.lists),
      "latestCreationDate": date(
        \CaptureSummary.latestCreationDate, FieldDocs.Summary.latestCreationDate),
      "latestEditDate": date(\CaptureSummary.latestEditDate, FieldDocs.Summary.latestEditDate),
      "databaseModified": field(
        GraphQLNonNull(dateTime),
        { (summary: CaptureSummary) in timestamp(summary.databaseModified) },
        description: FieldDocs.Summary.databaseModified),
      "appRunning": field(
        nonNullBoolean, \CaptureSummary.appRunning, description: FieldDocs.Summary.appRunning),
    ])

  let filter = try GraphQLInputObjectType(
    name: "CaptureFilter",
    fields: [
      "query": InputObjectField(type: GraphQLString, description: FieldDocs.CaptureFilter.query),
      "listName": InputObjectField(
        type: GraphQLString, description: FieldDocs.CaptureFilter.listName),
      "listed": InputObjectField(type: GraphQLBoolean, description: FieldDocs.CaptureFilter.listed),
      "isDeleted": InputObjectField(
        type: GraphQLBoolean, description: FieldDocs.CaptureFilter.isDeleted),
      "hasAttachments": InputObjectField(
        type: GraphQLBoolean, description: FieldDocs.CaptureFilter.hasAttachments),
      "createdFrom": InputObjectField(
        type: GraphQLString, description: FieldDocs.CaptureFilter.createdFrom),
      "createdBefore": InputObjectField(
        type: GraphQLString, description: FieldDocs.CaptureFilter.createdBefore),
      "startFrom": InputObjectField(
        type: GraphQLString, description: FieldDocs.CaptureFilter.startFrom),
      "startBefore": InputObjectField(
        type: GraphQLString, description: FieldDocs.CaptureFilter.startBefore),
    ])
  let order = try GraphQLInputObjectType(
    name: "CaptureOrder",
    fields: [
      "field": InputObjectField(
        type: GraphQLNonNull(sortField), description: FieldDocs.CaptureOrder.field),
      "direction": InputObjectField(
        type: direction, defaultValue: "DESC", description: FieldDocs.CaptureOrder.direction),
    ])

  return try GraphQLSchema(
    query: GraphQLObjectType(
      name: "Query",
      fields: [
        "captures": GraphQLField(
          type: GraphQLNonNull(capturePage),
          description:
            "Captures, newest first unless ordered otherwise. Captures in Recently Deleted are included unless the filter's isDeleted is false.",
          args: [
            "filter": GraphQLArgument(type: filter),
            "orderBy": GraphQLArgument(type: order),
            "limit": GraphQLArgument(type: nonNullInt, defaultValue: 50),
            "offset": GraphQLArgument(type: nonNullInt, defaultValue: 0),
          ],
          resolve: { _, args, context, _ in
            let arguments = try decodeInput(GraphQLCaptureSearch.self, from: args)
            return try page(
              arguments.search.captures(try await captures(context)), limit: arguments.limit,
              offset: arguments.offset)
          }),
        "capture": GraphQLField(
          type: capture, description: "Find a capture by its id; null when missing.",
          args: ["id": GraphQLArgument(type: GraphQLNonNull(GraphQLID))],
          resolve: { _, args, context, _ in
            let id = try decodeInput(GraphQLIDArguments.self, from: args).id
            return try await captures(context).capture(id: id)
          }),
        "lists": GraphQLField(
          type: GraphQLNonNull(GraphQLList(GraphQLNonNull(list))),
          description: "Lists, in Capture's order.",
          args: [
            "query": GraphQLArgument(
              type: GraphQLString, description: "Case-insensitive text found in the name.")
          ],
          resolve: { _, args, context, _ in
            let arguments = try decodeInput(GraphQLListSearch.self, from: args)
            return searchLists(try await captures(context).lists, query: arguments.query)
          }),
        "summary": GraphQLField(
          type: GraphQLNonNull(summary),
          description: "Counts of captures, attachments, and lists, and how current the store is.",
          resolve: { _, _, context, _ in
            CaptureSummary(try await captures(context), appRunning: captureAppRunning())
          }),
      ]),
    mutation: makeMutationType(capture: capture, list: list))
}
