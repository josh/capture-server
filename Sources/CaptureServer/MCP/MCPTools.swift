import Foundation
import MCP
import NIOHTTP1

private struct PageOutput<Item: Encodable>: Encodable {
  let items: [Item]
  let totalCount: Int
  let nextCursor: String?
  enum CodingKeys: String, CodingKey { case items, totalCount, nextCursor }
}
private struct CaptureOutput: Encodable {
  let capture: CaptureRecord?
  enum CodingKeys: CodingKey { case capture }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(capture, forKey: .capture)
  }
}
private struct ListsOutput: Encodable {
  let items: [ListRecord]
  enum CodingKeys: CodingKey { case items }
}
private struct ListOutput: Encodable {
  let list: ListRecord
  enum CodingKeys: CodingKey { case list }
}
private func describe(_ value: Value, _ text: String) -> Value {
  guard case .object(var object) = value else { return value }
  object["description"] = .string(text)
  return .object(object)
}
private func object(_ properties: [String: Value], required: [String] = []) -> Value {
  .object([
    "type": .string(JSONType.object.rawValue), "properties": .object(properties),
    "required": .array(required.map(Value.string)), "additionalProperties": false,
  ])
}
// An object schema whose property names are the coding keys of the type it describes,
// so the schema cannot name a field the encoder or decoder does not use.
private func schema<Key: CodingKey>(
  _: Key.Type, _ properties: KeyValuePairs<Key, Value>, required: [Key] = []
) -> Value {
  object(
    Dictionary(uniqueKeysWithValues: properties.map { ($0.key.stringValue, $0.value) }),
    required: required.map(\.stringValue))
}
// JSON Schema type names.
private enum JSONType: String { case object, array, string, integer, number, boolean, null }
// A value of one JSON type, with optional keywords such as minimum or default.
private func primitive(_ type: JSONType, _ keywords: [String: Value] = [:]) -> Value {
  .object(keywords.merging(["type": .string(type.rawValue)]) { _, type in type })
}
private func array(_ item: Value) -> Value {
  .object(["type": .string(JSONType.array.rawValue), "items": item])
}
private func enumeration(_ values: [String]) -> Value {
  primitive(.string, ["enum": .array(values.map(Value.string))])
}
private func nullable(_ value: Value) -> Value {
  .object(["anyOf": .array([value, primitive(.null)])])
}
private func toolsCatalog() -> [Tool] {
  let integer = primitive(.integer)
  let string = primitive(.string)
  let boolean = primitive(.boolean)
  let strings = array(string)
  let limit = describe(
    primitive(.integer, ["minimum": 1, "maximum": 100, "default": 50]),
    "Maximum items in the page, from 1 through 100; defaults to 50.")
  let cursor = describe(
    string, "nextCursor from the previous page; omit for the first page.")

  let attachment = schema(
    AttachmentRecord.CodingKeys.self,
    [
      .index: describe(integer, FieldDocs.Attachment.index),
      .name: describe(string, FieldDocs.Attachment.name),
      .contentType: describe(string, FieldDocs.Attachment.contentType),
      .byteSize: describe(integer, FieldDocs.Attachment.byteSize),
      .extractedText: describe(string, FieldDocs.Attachment.extractedText),
      .creationDate: describe(string, FieldDocs.Attachment.creationDate),
    ], required: [.index])
  // A capture's schema, with or without its attachment list.
  func capture(attachments: Bool) -> Value {
    typealias Key = CaptureRecord.CodingKeys
    var properties: [(Key, Value)] = [
      (.id, describe(string, FieldDocs.Capture.id)),
      (.content, describe(string, FieldDocs.Capture.content)),
      (.creationDate, describe(string, FieldDocs.Capture.creationDate)),
      (.editDate, describe(string, FieldDocs.Capture.editDate)),
      (.startDate, describe(string, FieldDocs.Capture.startDate)),
      (.isArchived, describe(boolean, FieldDocs.Capture.isArchived)),
      (.listName, describe(string, FieldDocs.Capture.listName)),
      (.urls, describe(strings, FieldDocs.Capture.urls)),
      (.phoneNumbers, describe(strings, FieldDocs.Capture.phoneNumbers)),
      (.attachmentCount, describe(integer, FieldDocs.Capture.attachmentCount)),
      (.deepLinkURL, describe(string, FieldDocs.Capture.deepLinkURL)),
    ]
    var required: [Key] = [
      .id, .content, .creationDate, .isArchived, .urls, .phoneNumbers, .attachmentCount,
      .deepLinkURL,
    ]
    if attachments {
      properties.append((.attachments, describe(array(attachment), FieldDocs.Capture.attachments)))
      required.append(.attachments)
    }
    return object(
      Dictionary(uniqueKeysWithValues: properties.map { ($0.0.stringValue, $0.1) }),
      required: required.map(\.stringValue))
  }
  let fullCapture = capture(attachments: true)
  let list = schema(
    ListRecord.CodingKeys.self,
    [
      .id: describe(string, FieldDocs.List.id),
      .name: describe(string, FieldDocs.List.name),
      .creationDate: describe(string, FieldDocs.List.creationDate),
      .orderIndex: describe(integer, FieldDocs.List.orderIndex),
    ], required: [.id, .name])

  let captureSearch = schema(
    CaptureSearchArguments.CodingKeys.self,
    [
      .filter: describe(
        schema(
          CaptureSearchArguments.Filter.CodingKeys.self,
          [
            .query: describe(string, FieldDocs.CaptureFilter.query),
            .listName: describe(string, FieldDocs.CaptureFilter.listName),
            .listed: describe(boolean, FieldDocs.CaptureFilter.listed),
            .isArchived: describe(boolean, FieldDocs.CaptureFilter.isArchived),
            .hasAttachments: describe(boolean, FieldDocs.CaptureFilter.hasAttachments),
            .createdFrom: describe(string, FieldDocs.CaptureFilter.createdFrom),
            .createdBefore: describe(string, FieldDocs.CaptureFilter.createdBefore),
            .startFrom: describe(string, FieldDocs.CaptureFilter.startFrom),
            .startBefore: describe(string, FieldDocs.CaptureFilter.startBefore),
          ]), "Criteria to match; they intersect."),
      .orderBy: schema(
        CaptureSearchArguments.Order.CodingKeys.self,
        [
          .field: describe(
            enumeration(CaptureSortField.allCases.map(\.rawValue)), FieldDocs.CaptureOrder.field),
          .direction: describe(
            enumeration(SortDirection.allCases.map(\.rawValue)), FieldDocs.CaptureOrder.direction),
        ], required: [.field]),
      .limit: limit, .cursor: cursor,
    ])
  let idInput = schema(
    CaptureIDInput.CodingKeys.self, [.id: describe(string, FieldDocs.Capture.id)],
    required: [.id])
  let writtenCapture = schema(
    CaptureOutput.CodingKeys.self,
    [.capture: describe(fullCapture, "The capture as stored after the change.")],
    required: [.capture])
  // Reads and writes stay on this Mac: capture-cli and the store are local.
  let readOnly = Tool.Annotations(
    readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
  func write(destructive: Bool, idempotent: Bool) -> Tool.Annotations {
    Tool.Annotations(
      readOnlyHint: false, destructiveHint: destructive, idempotentHint: idempotent,
      openWorldHint: false)
  }
  let syncNote =
    "Other devices see the change once the Capture app on this Mac syncs it with iCloud."
  return [
    Tool(
      name: ToolName.capturesSearch.rawValue,
      description:
        "Read captures, newest first unless orderBy says otherwise. Archived captures are included unless filter.isArchived is false. Filters intersect. Items leave out the attachment list; captures_get has it. Cursor is the next page offset; keep the criteria and limit unchanged across pages.",
      inputSchema: captureSearch, annotations: readOnly,
      outputSchema: schema(
        PageOutput<CaptureListing>.CodingKeys.self,
        [
          .items: describe(array(capture(attachments: false)), FieldDocs.Page.captures),
          .totalCount: describe(integer, FieldDocs.Page.totalCount),
          .nextCursor: describe(string, "Cursor for the next page; omitted on the last page."),
        ], required: [.items, .totalCount])),
    Tool(
      name: ToolName.capturesGet.rawValue,
      description:
        "Read one capture by its id, with its attachments' details; returns null when absent.",
      inputSchema: idInput, annotations: readOnly,
      outputSchema: schema(
        CaptureOutput.CodingKeys.self,
        [.capture: describe(nullable(fullCapture), "The capture, or null when absent.")],
        required: [.capture])),
    Tool(
      name: ToolName.capturesSummary.rawValue,
      description:
        "Count captures, archived and unfiled ones, attachments, and lists, and say how current the store is and whether the Capture app is running to sync it.",
      inputSchema: object([:]), annotations: readOnly,
      outputSchema: schema(
        CaptureSummary.CodingKeys.self,
        [
          .captures: describe(integer, FieldDocs.Summary.captures),
          .archivedCaptures: describe(integer, FieldDocs.Summary.archivedCaptures),
          .unlistedCaptures: describe(integer, FieldDocs.Summary.unlistedCaptures),
          .attachments: describe(integer, FieldDocs.Summary.attachments),
          .lists: describe(integer, FieldDocs.Summary.lists),
          .latestCreationDate: describe(string, FieldDocs.Summary.latestCreationDate),
          .latestEditDate: describe(string, FieldDocs.Summary.latestEditDate),
          .databaseModified: describe(string, FieldDocs.Summary.databaseModified),
          .appRunning: describe(boolean, FieldDocs.Summary.appRunning),
        ],
        required: [
          .captures, .archivedCaptures, .unlistedCaptures, .attachments, .lists,
          .databaseModified, .appRunning,
        ])),
    Tool(
      name: ToolName.listsList.rawValue,
      description: "Read the lists captures can be filed in, in Capture's order.",
      inputSchema: schema(
        ListSearchArguments.CodingKeys.self,
        [.query: describe(string, "Case-insensitive text found in the name.")]),
      annotations: readOnly,
      outputSchema: schema(
        ListsOutput.CodingKeys.self, [.items: describe(array(list), "Matching lists.")],
        required: [.items])),
    Tool(
      name: ToolName.capturesAdd.rawValue,
      description:
        "Add a capture to the inbox, or to an existing list named by listName. Returns the capture as stored. \(syncNote)",
      inputSchema: schema(
        AddCaptureInput.CodingKeys.self,
        [
          .content: describe(string, FieldDocs.AddCapture.content),
          .listName: describe(string, FieldDocs.AddCapture.listName),
        ], required: [.content]),
      annotations: write(destructive: false, idempotent: false), outputSchema: writtenCapture),
    Tool(
      name: ToolName.capturesUpdate.rawValue,
      description:
        "Change a capture's content, list, or start date. New content replaces the old entirely and cannot be recovered: read the capture with captures_get and send all of it, edited. \(syncNote)",
      inputSchema: schema(
        UpdateCaptureInput.CodingKeys.self,
        [
          .id: describe(string, FieldDocs.UpdateCapture.id),
          .content: describe(string, FieldDocs.UpdateCapture.content),
          .listName: describe(string, FieldDocs.UpdateCapture.listName),
          .clearList: describe(boolean, FieldDocs.UpdateCapture.clearList),
          .startDate: describe(string, FieldDocs.UpdateCapture.startDate),
          .clearStartDate: describe(boolean, FieldDocs.UpdateCapture.clearStartDate),
        ], required: [.id]),
      annotations: write(destructive: true, idempotent: true), outputSchema: writtenCapture),
    Tool(
      name: ToolName.capturesArchive.rawValue,
      description:
        "Archive a capture, taking it out of the inbox or its list; captures_unarchive reverses it. \(syncNote)",
      inputSchema: idInput, annotations: write(destructive: false, idempotent: true),
      outputSchema: writtenCapture),
    Tool(
      name: ToolName.capturesUnarchive.rawValue,
      description: "Return an archived capture to the inbox or its list. \(syncNote)",
      inputSchema: idInput, annotations: write(destructive: false, idempotent: true),
      outputSchema: writtenCapture),
    Tool(
      name: ToolName.capturesDelete.rawValue,
      description:
        "Delete a capture permanently. Capture keeps no trash, so prefer captures_archive. Returns the capture as it was, the only copy left. \(syncNote)",
      inputSchema: idInput, annotations: write(destructive: true, idempotent: true),
      outputSchema: schema(
        CaptureOutput.CodingKeys.self,
        [.capture: describe(fullCapture, "The capture as it was before the delete.")],
        required: [.capture])),
    Tool(
      name: ToolName.listsAdd.rawValue,
      description:
        "Add a list captures can be filed in. Only the Capture app can rename or remove a list. \(syncNote)",
      inputSchema: schema(
        AddListInput.CodingKeys.self, [.name: describe(string, FieldDocs.AddList.name)],
        required: [.name]),
      annotations: write(destructive: false, idempotent: true),
      outputSchema: schema(
        ListOutput.CodingKeys.self, [.list: describe(list, "The list as stored.")],
        required: [.list])),
  ]
}
// MCP inputs omit optional values; an explicit null anywhere is invalid.
private func rejectNulls(_ value: Value) throws {
  switch value {
  case .null: throw ServerError.invalidArgument("Omit optional MCP inputs instead of sending null")
  case .object(let object): for value in object.values { try rejectNulls(value) }
  case .array(let array): for value in array { try rejectNulls(value) }
  default: break
  }
}
private func result<T: Encodable>(_ value: T) throws -> CallTool.Result {
  let bytes = try JSONEncoder().encode(value)
  return try .init(
    content: [.text(text: String(decoding: bytes, as: UTF8.self), annotations: nil, _meta: nil)],
    structuredContent: try JSONDecoder().decode(Value.self, from: bytes), isError: false)
}
// Tool names are the MCP contract; the catalog and dispatch both use these cases.
enum ToolName: String {
  case capturesAdd = "captures_add"
  case capturesArchive = "captures_archive"
  case capturesDelete = "captures_delete"
  case capturesGet = "captures_get"
  case capturesSearch = "captures_search"
  case capturesSummary = "captures_summary"
  case capturesUnarchive = "captures_unarchive"
  case capturesUpdate = "captures_update"
  case listsAdd = "lists_add"
  case listsList = "lists_list"
}
private func callTool(_ tool: ToolName, _ params: CallTool.Parameters) async throws
  -> CallTool.Result
{
  let args = params.arguments ?? [:]
  try rejectNulls(.object(args))
  func arguments<T: Decodable>(_ type: T.Type) throws -> T { try decodeInput(type, from: args) }
  func noArguments() throws {
    guard args.isEmpty else { throw ServerError.invalidArgument("Unknown input field") }
  }
  // The page at the cursor offset; nextCursor is the following page's offset, and the
  // client keeps the criteria unchanged.
  func page<Item: Encodable>(
    _ items: [Item], limit: Int?, cursor: String?
  ) throws -> PageOutput<Item> {
    let limit = limit ?? 50
    guard (1...100).contains(limit) else {
      throw ServerError.invalidArgument("limit must be 1...100")
    }
    let offset =
      try cursor.map { token in
        guard let value = Int(token), value >= 0 else {
          throw ServerError.invalidArgument(
            "cursor must be a nextCursor string from the previous response. Omit cursor for the first page."
          )
        }
        return value
      } ?? 0
    let pageItems = Array(items.dropFirst(offset).prefix(limit))
    let end = offset + pageItems.count
    return PageOutput(
      items: pageItems, totalCount: items.count, nextCursor: end < items.count ? String(end) : nil)
  }
  switch tool {
  case .capturesSearch:
    let request = try arguments(CaptureSearchArguments.self)
    // Check paging before the read, so a bad limit or cursor fails fast.
    _ = try page([Int](), limit: request.limit, cursor: request.cursor)
    let matches = try request.search.captures(await currentCaptures())
    return try result(
      page(matches.map(CaptureListing.init), limit: request.limit, cursor: request.cursor))
  case .capturesGet:
    let id = try arguments(IDArguments.self).id
    return try result(CaptureOutput(capture: await currentCaptures().capture(id: id)))
  case .capturesSummary:
    try noArguments()
    return try result(CaptureSummary(await currentCaptures(), appRunning: captureAppRunning()))
  case .listsList:
    let query = try arguments(ListSearchArguments.self).query
    return try result(ListsOutput(items: searchLists(await currentCaptures().lists, query: query)))
  case .capturesAdd:
    return try result(CaptureOutput(capture: await addCapture(arguments(AddCaptureInput.self))))
  case .capturesUpdate:
    return try result(
      CaptureOutput(capture: await updateCapture(arguments(UpdateCaptureInput.self))))
  case .capturesArchive, .capturesUnarchive:
    let id = try arguments(CaptureIDInput.self).id
    return try result(
      CaptureOutput(capture: await setArchived(id: id, archived: tool == .capturesArchive)))
  case .capturesDelete:
    let id = try arguments(CaptureIDInput.self).id
    return try result(CaptureOutput(capture: await deleteCapture(id: id)))
  case .listsAdd:
    return try result(ListOutput(list: await addList(arguments(AddListInput.self))))
  }
}
private let tools = toolsCatalog()
// A tool without readOnlyHint requires write access.
private let readOnlyTools = Set(tools.filter { $0.annotations.readOnlyHint == true }.map(\.name))

func mcpToolsJSON() throws -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  return String(decoding: try encoder.encode(ListTools.Result(tools: tools)), as: UTF8.self)
}

// Tool errors are JSON like successful results, with the code clients act on.
private struct ToolError: Encodable {
  struct Body: Encodable {
    let code: ErrorCode
    let message: String
  }
  let error: Body
}
private func errorText(_ error: Error) -> String {
  let server = error as? ServerError
  let payload = ToolError(
    error: .init(
      code: server?.code ?? .internalError, message: server?.message ?? String(describing: error)))
  // Sorted keys put code before message; JSONEncoder does not keep declaration order.
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  // A code and a message are plain strings, which always encode.
  return String(decoding: try! encoder.encode(payload), as: UTF8.self)
}

// The JSON-RPC method of a request body, for logging.
private func jsonRPCMethod(_ body: Data) -> String {
  switch try? JSONDecoder().decode(RPCEnvelope.self, from: body) {
  case .message(let method?, _): method
  case .batch: "batch"
  default: "unknown"
  }
}
// The JSON-RPC envelope fields the server logs; params and results stay undecoded.
private enum RPCEnvelope: Decodable {
  case message(method: String?, hasError: Bool)
  case batch
  enum CodingKeys: String, CodingKey { case method, error }
  init(from decoder: Decoder) throws {
    guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
      _ = try decoder.unkeyedContainer()
      self = .batch
      return
    }
    self = .message(
      method: try? c.decode(String.self, forKey: .method), hasError: c.contains(.error))
  }
}

// Records the tool outcome so the logger need not reparse large result bodies.
private final class ToolOutcome: @unchecked Sendable {
  var ran = false
  var failed = false
}
@Sendable func handleMCP(
  method: HTTPMethod, headers: [String: String], body: Data,
  access: Capabilities.Access
) async throws -> ServiceResponse {
  let outcome = ToolOutcome()
  // Each HTTP request has isolated SDK protocol state, permitting independent clients.
  // The HTTP listener enforces Origin policy for all endpoints.
  let transport = StatelessHTTPServerTransport(
    validationPipeline: StandardValidationPipeline(validators: [
      AcceptHeaderValidator(mode: .jsonOnly),
      ContentTypeValidator(),
      ProtocolVersionValidator(),
    ]))
  let server = Server(
    name: "capture-server", version: "0.0.0",
    capabilities: .init(tools: .init(listChanged: false)))
  await server.withMethodHandler(ListTools.self) { params in
    guard params.cursor == nil else { throw MCPError.invalidParams("Tool catalog has no cursor") }
    outcome.ran = true
    return .init(tools: tools)
  }
  await server.withMethodHandler(CallTool.self) { params in
    guard let tool = ToolName(rawValue: params.name) else {
      throw MCPError.invalidParams("Unknown tool")
    }
    outcome.ran = true
    guard access == .write || (access == .read && readOnlyTools.contains(params.name)) else {
      outcome.failed = true
      return .init(
        content: [
          .text(text: "Forbidden: MCP write access required", annotations: nil, _meta: nil)
        ], isError: true)
    }
    do { return try await callTool(tool, params) } catch {
      outcome.failed = true
      return .init(
        content: [.text(text: errorText(error), annotations: nil, _meta: nil)], isError: true)
    }
  }
  do { try await server.start(transport: transport) } catch {
    await server.stop()
    throw error
  }
  let response = await transport.handleRequest(
    .init(method: method.rawValue, headers: headers, body: body, path: Route.mcp.rawValue))
  await server.stop()
  let responseBody = response.bodyData ?? Data()
  var failure: Failure? = outcome.failed ? .mcpTool : nil
  // Protocol replies (no tool or catalog handler ran) report errors in the JSON-RPC body.
  if !outcome.ran,
    case .message(_, hasError: true)? = try? JSONDecoder().decode(
      RPCEnvelope.self, from: responseBody)
  {
    failure = .mcpProtocol
  }
  var headers = HTTPHeaders(response.headers.map { ($0.key, $0.value) })
  if !headers.contains(name: "Content-Type") {
    headers.add(name: "Content-Type", value: "application/json")
  }
  return ServiceResponse(
    status: .init(statusCode: response.statusCode), headers: headers, body: responseBody,
    failure: failure,
    logMetadata: method == .POST ? ["rpc": jsonRPCMethod(body)] : [:])
}
