// Field descriptions shared by the GraphQL schema and the MCP catalog.
enum FieldDocs {
  enum Capture {
    static let id =
      "capture-cli's id: the capture's creation time in Unix seconds, such as 1762539826.940767. Capture has no other identity; copy it from a read, never build one."
    static let content =
      "The capture's text, as stored; empty for a capture that holds only an attachment."
    static let creationDate = "When the capture was made."
    static let editDate = "When the capture was last changed."
    static let startDate =
      "The date the user set for the capture, which Capture uses as a reminder; absent when none is set."
    static let isDeleted =
      "Whether the capture is in Recently Deleted; deleted captures leave the inbox and are removed after 30 days."
    static let listName = "The name of the list the capture is filed in; absent when unfiled."
    static let urls =
      "Links in the content, as Capture stored them, or as found in the content until Capture has."
    static let phoneNumbers =
      "Phone numbers in the content, as Capture stored them, or as found in the content until Capture has."
    static let attachmentCount = "How many files are attached."
    static let deepLinkURL = "A capture:// link that opens the capture in the Capture app."
    static let attachments = "Attached files, in Capture's order. Their contents are not served."
  }
  enum Attachment {
    static let index = "Position among the capture's attachments, from 0; capture-cli's --index."
    static let name = "The file name."
    static let contentType = "The uniform type identifier, such as public.jpeg."
    static let byteSize =
      "The file's size in bytes; absent when the server cannot find the file beside the store."
    static let extractedText = "Text Capture recognized in the file, such as an image's words."
    static let creationDate = "When the file was attached."
  }
  enum List {
    static let id = "The list's name, which is also its id, as in capture-cli."
    static let name = "The list's name, unique among lists."
    static let creationDate = "When the list was made."
    static let orderIndex =
      "The list's position in Capture's sidebar; absent until the user reorders lists."
  }
  enum CaptureFilter {
    static let query =
      "Case-insensitive text in the content, a link, the list name, an attachment's name, or text Capture recognized, such as words in an image."
    static let listName = "Only captures filed in the list with exactly this name."
    static let listed = "true for captures filed in a list, false for unfiled ones."
    static let isDeleted =
      "true for captures in Recently Deleted only, false for the inbox and lists only; omit for both. capture-cli's list leaves deleted captures out by default; this does not."
    static let hasAttachments = "true for captures with attached files, false for those without."
    static let createdFrom =
      "Captures made at or after this RFC 3339 timestamp, or YYYY-MM-DD for that day's start in the server's zone."
    static let createdBefore = "Captures made before this timestamp or day."
    static let startFrom =
      "Captures whose start date is at or after this timestamp or day; captures without one are left out."
    static let startBefore = "Captures whose start date is before this timestamp or day."
  }
  enum CaptureOrder {
    static let field = "The date to sort by. Captures without it sort last."
    static let direction = "DESC, the default, puts the latest first."
  }
  enum Page {
    static let captures = "Matching captures on this page."
    static let lists = "Matching lists on this page."
    static let totalCount = "Matches across all pages."
  }
  enum Summary {
    static let captures = "Active captures in the inbox and lists, excluding Recently Deleted."
    static let deletedCaptures = "Captures in Recently Deleted."
    static let unlistedCaptures = "Active captures not filed in a list (the inbox)."
    static let attachments = "Files attached across all captures."
    static let lists = "Lists."
    static let latestCreationDate =
      "When the newest capture was made; it stops advancing while no new captures reach this Mac."
    static let latestEditDate = "When a capture was last changed."
    static let databaseModified =
      "When Capture's store was last written on this Mac, by the app, capture-cli, or iCloud sync bookkeeping."
    static let appRunning =
      "Whether the Capture app is running on this Mac. Only the app syncs with iCloud: while it is not running, changes from other devices do not arrive and writes made here do not leave."
  }
  enum AddCapture {
    static let content =
      "The capture's text. Kept exactly as given, newlines included; at most 262144 bytes of UTF-8."
    static let listName = "The name of an existing list to file the capture in; lists names them."
    static let startDate =
      "A start date (reminder), as an RFC 3339 timestamp with an offset; stored to the whole second."
  }
  enum UpdateCapture {
    static let id = Capture.id
    static let content =
      "New text that replaces the whole content. Read the capture first and send all of it, edited."
    static let listName = "The name of an existing list to move the capture to."
    static let clearList = "true to take the capture out of its list. Not with listName."
    static let startDate =
      "A new start date, as an RFC 3339 timestamp with an offset; stored to the whole second."
    static let clearStartDate = "true to remove the start date. Not with startDate."
  }
  enum AddList {
    static let name = "The new list's name; it must differ from every existing list's."
  }
}
