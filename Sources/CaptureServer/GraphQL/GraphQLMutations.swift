import Foundation
import GraphQL

// An input object's fields, named by the coding keys its decoder reads, in schema order.
private func inputFields<Key: CodingKey>(
  _: Key.Type, _ fields: KeyValuePairs<Key, InputObjectField>
) -> InputObjectFieldMap {
  InputObjectFieldMap(uniqueKeysWithValues: fields.map { ($0.key.stringValue, $0.value) })
}

private let syncNote =
  "Other devices see the change once the Capture app on this Mac syncs it with iCloud."

// The capture an archive, unarchive, or delete names.
@Sendable private func captureID(_ args: Map) throws -> String {
  try decodeInput(CaptureIDInput.self, from: args).id
}

// Writes run capture-cli and return the result as read back from the store.
func makeMutationType(capture: GraphQLObjectType, list: GraphQLObjectType) throws
  -> GraphQLObjectType
{
  let nonNullString = GraphQLNonNull(GraphQLString)
  let addInput = try GraphQLInputObjectType(
    name: "AddCaptureInput", description: "A capture to add.",
    fields: inputFields(
      AddCaptureInput.CodingKeys.self,
      [
        .content: InputObjectField(type: nonNullString, description: FieldDocs.AddCapture.content),
        .listName: InputObjectField(
          type: GraphQLString, description: FieldDocs.AddCapture.listName),
      ]))
  let updateInput = try GraphQLInputObjectType(
    name: "UpdateCaptureInput",
    description: "Changes to one capture. Give at least one besides id.",
    fields: inputFields(
      UpdateCaptureInput.CodingKeys.self,
      [
        .id: InputObjectField(
          type: GraphQLNonNull(GraphQLID), description: FieldDocs.UpdateCapture.id),
        .content: InputObjectField(
          type: GraphQLString, description: FieldDocs.UpdateCapture.content),
        .listName: InputObjectField(
          type: GraphQLString, description: FieldDocs.UpdateCapture.listName),
        .clearList: InputObjectField(
          type: GraphQLBoolean, description: FieldDocs.UpdateCapture.clearList),
        .startDate: InputObjectField(
          type: GraphQLString, description: FieldDocs.UpdateCapture.startDate),
        .clearStartDate: InputObjectField(
          type: GraphQLBoolean, description: FieldDocs.UpdateCapture.clearStartDate),
      ]))
  let addListInput = try GraphQLInputObjectType(
    name: "AddListInput", description: "A list to add.",
    fields: inputFields(
      AddListInput.CodingKeys.self,
      [.name: InputObjectField(type: nonNullString, description: FieldDocs.AddList.name)]))
  let idArgument: GraphQLArgumentConfigMap = [
    "id": GraphQLArgument(type: GraphQLNonNull(GraphQLID))
  ]
  return try GraphQLObjectType(
    name: "Mutation",
    fields: [
      "addCapture": GraphQLField(
        type: GraphQLNonNull(capture),
        description: "Add a capture to the inbox, or to a list. \(syncNote)",
        args: ["input": GraphQLArgument(type: GraphQLNonNull(addInput))],
        resolve: { _, args, _, _ in
          try await addCapture(decodeInput(GraphQLInput<AddCaptureInput>.self, from: args).input)
        }),
      "updateCapture": GraphQLField(
        type: GraphQLNonNull(capture),
        description:
          "Change a capture's content, list, or start date. New content replaces the old entirely. \(syncNote)",
        args: ["input": GraphQLArgument(type: GraphQLNonNull(updateInput))],
        resolve: { _, args, _, _ in
          try await updateCapture(
            decodeInput(GraphQLInput<UpdateCaptureInput>.self, from: args).input)
        }),
      "archiveCapture": GraphQLField(
        type: GraphQLNonNull(capture),
        description: "Archive a capture; unarchiveCapture reverses it. \(syncNote)",
        args: idArgument,
        resolve: { _, args, _, _ in try await setArchived(id: captureID(args), archived: true) }),
      "unarchiveCapture": GraphQLField(
        type: GraphQLNonNull(capture),
        description: "Return an archived capture to the inbox or its list. \(syncNote)",
        args: idArgument,
        resolve: { _, args, _, _ in try await setArchived(id: captureID(args), archived: false) }),
      "deleteCapture": GraphQLField(
        type: GraphQLNonNull(capture),
        description:
          "Delete a capture permanently; Capture keeps no trash, so prefer archiveCapture. Returns the capture as it was. \(syncNote)",
        args: idArgument,
        resolve: { _, args, _, _ in try await deleteCapture(id: captureID(args)) }),
      "addList": GraphQLField(
        type: GraphQLNonNull(list),
        description:
          "Add a list. Only the Capture app can rename or remove one. \(syncNote)",
        args: ["input": GraphQLArgument(type: GraphQLNonNull(addListInput))],
        resolve: { _, args, _, _ in
          try await addList(decodeInput(GraphQLInput<AddListInput>.self, from: args).input)
        }),
    ])
}
