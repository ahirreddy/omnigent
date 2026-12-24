public import Foundation
public import OmnigentCoreFFI

/// Messages this client sent that the server has not echoed yet, shown as rows until it does.
public struct PendingMessages: Equatable, Sendable {
  struct Entry: Equatable, Sendable {
    let rowID: String
    let text: String
    let attachments: [Attachment]
    let awaitingAgentSince: Date?
    let precedingUserRowID: String?
    var itemID: String?
    var pendingID: String?
    var isAcknowledged = false
    var submittedToQueue = false
  }

  private(set) var entries: [Entry] = []
  /// Changes whenever the rows do, so a transcript following the revision notices.
  public private(set) var generation: UInt64 = 0
  private var nextNumber = 0
  private var claimedRowIDs: Set<String> = []

  /// Creates an empty list.
  public init() {}

  /// The rows to show after the transcript, oldest first.
  public var rows: [Row] { mapRows { row, _ in row } }

  /// Projects each pending row with the time it was sent into a running native turn.
  public func mapRows<T>(_ project: (Row, Date?) -> T) -> [T] {
    entries.map { entry in
      let row = Row(
        id: entry.rowID, role: .user, text: entry.text, isStreaming: false, activity: nil,
        attachments: entry.attachments, callId: nil, responseId: nil, interrupted: false,
        author: nil, agent: nil, createdAt: nil, isEphemeral: true, isActivityOnly: false)
      return project(row, entry.awaitingAgentSince)
    }
  }

  mutating func add(
    text: String, attachments: [Attachment], transcript: [Row], awaitingAgentSince: Date? = nil
  ) -> String? {
    let trimmed = text.trimmed
    guard !trimmed.isEmpty || !attachments.isEmpty else { return nil }
    nextNumber += 1
    let rowID = "\(LocalRowPrefix.pendingMessage)\(nextNumber)"
    entries.append(
      Entry(
        rowID: rowID, text: trimmed, attachments: attachments,
        awaitingAgentSince: awaitingAgentSince,
        precedingUserRowID: transcript.last { $0.role == .user && $0.startupDelivery == nil }?.id))
    generation += 1
    return rowID
  }

  /// Receipts for explicit queue submissions that are still awaiting consumption.
  public var queuedReceiptIDs: Set<String> {
    Set(entries.compactMap { $0.submittedToQueue ? $0.pendingID : nil })
  }

  /// Relates a local prompt to its receipt. Native journals can assign independent IDs.
  public func input(for rowID: String, in queue: HarnessQueue) -> HarnessQueueItem? {
    guard let entry = entries.first(where: { $0.rowID == rowID }),
      entry.isAcknowledged, entry.awaitingAgentSince != nil
    else { return nil }
    if let receipt = entry.pendingID {
      if let match = queue.items.first(where: { $0.id == receipt }) { return match }
      if queue.scope == "pending" { return nil }
    }
    // With no shared ID, only an unambiguous text-only prompt can identify a journal entry.
    guard !entry.text.isEmpty, entry.attachments.isEmpty,
      !entries.contains(where: { $0.rowID != rowID && $0.text == entry.text })
    else { return nil }
    let matches = queue.items.filter { $0.text.trimmed == entry.text }
    guard matches.count == 1, let input = matches.first,
      !entries.contains(where: { $0.pendingID == input.id })
    else { return nil }
    return input
  }

  mutating func acknowledge(
    _ rowID: String, itemID: String?, pendingID: String? = nil, queued: Bool = false
  ) {
    guard let index = entries.firstIndex(where: { $0.rowID == rowID }) else { return }
    entries[index].isAcknowledged = true
    entries[index].itemID = itemID
    entries[index].pendingID = pendingID
    entries[index].submittedToQueue = queued
  }

  mutating func withdraw(_ rowID: String) {
    let before = entries.count
    entries.removeAll { $0.rowID == rowID }
    if entries.count != before { generation += 1 }
  }

  mutating func retireEchoes(in transcript: [Row]) {
    guard !entries.isEmpty else { return }
    let before = entries.count
    let users = transcript.filter {
      $0.role == .user && !$0.isEphemeral && $0.startupDelivery == nil
    }
    // A message that reads as a runtime notice ("[System: …]") is echoed as one.
    let echoes = transcript.filter {
      !$0.isEphemeral && ($0.role == .user || $0.activity?.kind == .systemNotice)
    }
    for row in echoes where !claimedRowIDs.contains(row.id) {
      if let index = entries.firstIndex(where: {
        (row.startupDelivery == nil ? $0.itemID : $0.pendingID) == row.id
      }) {
        claimedRowIDs.insert(row.id)
        entries.remove(at: index)
      }
    }
    for (position, row) in users.enumerated() where !claimedRowIDs.contains(row.id) {
      let text = row.text.trimmed
      let echoed = entries.firstIndex { entry in
        guard entry.itemID == nil, Self.isNewer(position, than: entry, in: users) else {
          return false
        }
        if !entry.text.isEmpty {
          return text == entry.text || text.hasSuffix("\n\n" + entry.text)
        }
        // Some older transcripts omit file metadata and echo an empty user row.
        if row.attachments.isEmpty { return text.isEmpty }
        return row.attachments.elementsEqual(entry.attachments) { $0.title == $1.title }
      }
      if let echoed {
        claimedRowIDs.insert(row.id)
        entries.remove(at: echoed)
      }
    }
    if entries.count != before { generation += 1 }
  }

  private static func isNewer(_ position: Int, than entry: Entry, in users: [Row]) -> Bool {
    guard let preceding = entry.precedingUserRowID,
      let precedingPosition = users.firstIndex(where: { $0.id == preceding })
    else { return true }
    return position > precedingPosition
  }
}

enum LocalRowPrefix {
  static let pendingMessage = "live:pending-message:"
}

extension PendingMessages {
  static func attachment(id: String, name: String, mediaType: String?, isImage: Bool) -> Attachment
  {
    Attachment(
      id: id, kind: isImage ? .image : .file, title: name, reference: nil, mimeType: mediaType,
      isEmbedded: false)
  }

  static func attachment(_ file: DraftAttachment) -> Attachment {
    attachment(
      id: String(file.id), name: file.filename, mediaType: file.mediaType, isImage: file.isImage)
  }

  static func attachment(_ file: MessageQueue.File) -> Attachment {
    attachment(id: file.name, name: file.name, mediaType: nil, isImage: file.isImage)
  }

  static func attachment(_ file: PendingAttachment) -> Attachment {
    attachment(
      id: file.id.uuidString, name: file.filename, mediaType: file.mediaType,
      isImage: file.mediaType?.hasPrefix("image/") == true)
  }
}
