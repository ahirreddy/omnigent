public import Foundation
public import Observation
public import OmnigentCoreFFI

/// Unsent composer drafts (text, quote blocks and `@` paths) per account and session.
@MainActor public final class ComposerDraftArchive {
  /// The archive under `Application Support/<bundle id>/composer-drafts.json`.
  public static let shared: ComposerDraftArchive? = {
    do {
      return ComposerDraftArchive(fileURL: try URL.appSupportItem("composer-drafts.json"))
    } catch {
      NSLog("Composer drafts are not kept across launches: %@", error.localizedDescription)
      return nil
    }
  }()
  /// The last failure to read or write the file, until the next success.
  public private(set) var lastError: String?
  typealias Drafts = [String: [String: SavedDraft]]
  typealias Write = @Sendable (Drafts, URL) -> String?
  private let (fileURL, saveDelay, write): (URL, Duration, Write)
  private let writer = DispatchQueue(label: "ai.omnigent.drafts.writer", qos: .utility)
  private var drafts: Drafts = [:]
  private var needsSave = false
  private var pendingSave: Task<Void, Never>?
  private var reportFailure: (@MainActor (String) -> Void)?
  /// An archive stored at `fileURL`, read now.
  public convenience init(fileURL: URL, saveDelay: Duration = .milliseconds(500)) {
    self.init(fileURL: fileURL, saveDelay: saveDelay) { Self.writeFile($0, to: $1) }
  }
  init(fileURL: URL, saveDelay: Duration, write: @escaping Write) {
    (self.write, self.fileURL, self.saveDelay) = (write, fileURL, saveDelay)
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
    do { drafts = try JSONDecoder().decode(Drafts.self, from: Data(contentsOf: fileURL)) } catch {
      lastError = "Saved drafts could not be read: \(error.localizedDescription)"
    }
  }
  /// The saved draft of `sessionID` on `account`.
  public func draft(account: String, session sessionID: String) -> SavedDraft? {
    drafts[account]?[sessionID]
  }
  /// The sessions on `account` with a saved draft.
  public func sessions(account: String) -> Set<String> { Set(drafts[account]?.keys ?? [:].keys) }
  /// Keeps `draft` as `sessionID`'s draft; an empty draft forgets it.
  public func record(
    _ draft: SavedDraft, account: String, session sessionID: String,
    report: (@MainActor (String) -> Void)? = nil
  ) {
    let kept = draft.isEmpty ? nil : draft
    guard drafts[account]?[sessionID] != kept else { return }
    if let kept {
      drafts[account, default: [:]][sessionID] = kept
    } else {
      drafts[account]?[sessionID] = nil
      if drafts[account]?.isEmpty == true { drafts[account] = nil }
    }
    if let report { reportFailure = report }
    needsSave = true
    scheduleSave()
  }
  /// Writes pending changes now.
  public func flush() {
    pendingSave?.cancel()
    (pendingSave, needsSave) = (nil, false)
    didWrite(writer.sync { [drafts, fileURL, write] in write(drafts, fileURL) })
  }
  private func scheduleSave() {
    guard pendingSave == nil else { return }
    pendingSave = Task { [weak self, saveDelay] in
      guard await sleepIfNotCancelled(for: saveDelay), let self else { return }
      needsSave = false
      let error = await withCheckedContinuation { cont in
        writer.async { [drafts, fileURL, write] in cont.resume(returning: write(drafts, fileURL)) }
      }
      guard !Task.isCancelled else { return }
      pendingSave = nil
      didWrite(error)
      if needsSave { scheduleSave() }
    }
  }
  private func didWrite(_ error: String?) {
    lastError = error
    if let error { reportFailure?(error) }
  }
  nonisolated static func writeFile(_ drafts: Drafts, to fileURL: URL) -> String? {
    do {
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(drafts).write(to: fileURL, options: .atomic)
      return nil
    } catch { return "Drafts could not be saved: \(error.localizedDescription)" }
  }
}
/// A composer draft as ``ComposerDraftArchive`` keeps it.
nonisolated public struct SavedDraft: Codable, Equatable, Sendable {
  /// A quote block and the text typed before it.
  public struct Quote: Codable, Equatable, Sendable {
    /// The text typed before the quote.
    public var before: String
    /// The quoted text.
    public var text: String
    /// A quote of `text` after `before`.
    public init(before: String, text: String) { (self.before, self.text) = (before, text) }
  }
  /// The text after the last quote.
  public var text: String
  /// The quote blocks, in order.
  public var quotes: [Quote]
  /// The tagged workspace paths.
  public var mentions: [String]
  /// A draft of `text` after `quotes`, with `mentions`.
  public init(text: String, quotes: [Quote] = [], mentions: [String] = []) {
    (self.text, self.quotes, self.mentions) = (text, quotes, mentions)
  }
  /// Nothing to keep: blank text, no quotes and no paths.
  public var isEmpty: Bool { quotes.isEmpty && mentions.isEmpty && text.trimmed.isEmpty }
  var replyQuotes: [ReplyQuote] { quotes.map { ReplyQuote(before: $0.before, text: $0.text) } }
  /// What sending it sends, without the `@` paths.
  public var message: String {
    quotes.isEmpty ? text : replyDraftMessage(draft: ReplyDraft(quotes: replyQuotes, text: text))
  }
  /// This draft followed by `later` as a new paragraph, keeping both drafts' quotes and paths.
  public func appending(_ later: Self) -> Self {
    let paths = mentions + later.mentions.filter { !mentions.contains($0) }
    guard let head = later.quotes.first else {
      return Self(text: Self.joinParagraphs(text, later.text), quotes: quotes, mentions: paths)
    }
    return Self(
      text: later.text,
      quotes: quotes + [Quote(before: Self.joinParagraphs(text, head.before), text: head.text)]
        + later.quotes.dropFirst(), mentions: paths)
  }
  private static func joinParagraphs(_ first: String, _ second: String) -> String {
    guard !first.isEmpty, !second.isEmpty else { return first + second }
    let trailing = first.reversed().prefix(2).prefix { $0.isNewline }.count
    let leading = second.prefix(2).prefix { $0.isNewline }.count
    return first + String(repeating: "\n", count: max(0, 2 - trailing - leading)) + second
  }
  private enum CodingKeys: String, CodingKey { case text, quotes, mentions }
  /// Reads a draft object, or the plain text earlier versions saved.
  public init(from decoder: any Decoder) throws {
    let container: KeyedDecodingContainer<CodingKeys>
    do { container = try decoder.container(keyedBy: CodingKeys.self) } catch DecodingError
      .typeMismatch
    {
      self.init(text: try decoder.singleValueContainer().decode(String.self))
      return
    }
    self.init(
      text: try container.decode(String.self, forKey: .text),
      quotes: try container.decodeIfPresent([Quote].self, forKey: .quotes) ?? [],
      mentions: try container.decodeIfPresent([String].self, forKey: .mentions) ?? [])
  }
}
/// Messages this client sent that the server has not echoed yet, shown as rows until it does.
public struct PendingMessages: Equatable, Sendable {
  struct Entry: Equatable, Sendable {
    let rowID, text: String
    let attachments: [Attachment]
    let awaitingAgentSince: Date?
    let precedingUserRowID: String?
    var itemID, pendingID: String?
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
      project(
        Row(
          id: entry.rowID, role: .user, text: entry.text, isStreaming: false, activity: nil,
          attachments: entry.attachments, callId: nil, responseId: nil, interrupted: false,
          author: nil, agent: nil, createdAt: nil, isEphemeral: true, isActivityOnly: false),
        entry.awaitingAgentSince)
    }
  }
  mutating func add(
    text: String, attachments: [Attachment], transcript: [Row], awaitingAgentSince: Date? = nil
  ) -> String? {
    let trimmed = text.trimmed
    guard !trimmed.isEmpty || !attachments.isEmpty else { return nil }
    nextNumber += 1
    let rowID = "live:pending-message:\(nextNumber)"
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
  /// Pending transcript row IDs explicitly submitted to the queue.
  public var queuedRowIDs: Set<String> {
    Set(entries.compactMap { $0.submittedToQueue ? $0.rowID : nil })
  }
  /// Whether `item` already has a matching pending row in the transcript.
  public func tracks(_ item: HarnessQueueItem, in queue: HarnessQueue) -> Bool {
    entries.contains { match($0, in: queue)?.id == item.id }
  }
  /// When the pending row `rowID` was sent into a running turn, and whether it was explicitly queued.
  public func awaitingInfo(for rowID: String) -> (since: Date, explicitlyQueued: Bool)? {
    guard let entry = entries.first(where: { $0.rowID == rowID }),
      let since = entry.awaitingAgentSince
    else { return nil }
    return (since, entry.submittedToQueue)
  }
  /// Pending row IDs sent into a running turn without explicit queuing that have waited at least `grace`.
  public func armedAwaitingRowIDs(grace: TimeInterval, now: Date = Date()) -> Set<String> {
    Set(entries.compactMap {
      guard !$0.submittedToQueue, let since = $0.awaitingAgentSince,
        now.timeIntervalSince(since) >= grace
      else { return nil }
      return $0.rowID
    })
  }
  /// Relates a local prompt to its receipt. Native journals can assign independent IDs.
  public func input(for rowID: String, in queue: HarnessQueue) -> HarnessQueueItem? {
    guard let entry = entries.first(where: { $0.rowID == rowID }), entry.isAcknowledged,
      entry.awaitingAgentSince != nil
    else { return nil }
    return match(entry, in: queue)
  }
  private func match(_ entry: Entry, in queue: HarnessQueue) -> HarnessQueueItem? {
    if let receipt = entry.pendingID {
      if let found = queue.items.first(where: { $0.id == receipt }) { return found }
      if queue.scope == "pending" { return nil }
    }
    guard !entry.text.isEmpty, entry.attachments.isEmpty,
      !entries.contains(where: { $0.rowID != entry.rowID && $0.text == entry.text })
    else { return nil }
    let matches = queue.items.filter { $0.text.trimmed == entry.text }
    guard matches.count == 1, let input = matches.first,
      !entries.contains(where: { $0.rowID != entry.rowID && $0.pendingID == input.id })
    else { return nil }
    return input
  }
  static func matchedQueueInfo(for retired: [Entry], in queue: HarnessQueue?) -> (
    ids: Set<String>, texts: Set<String>
  ) {
    var ids: Set<String> = []
    var texts: Set<String> = []
    for entry in retired {
      if let pendingID = entry.pendingID { ids.insert(pendingID) }
      if !entry.text.isEmpty { texts.insert(entry.text) }
      guard let queue else { continue }
      if let pendingID = entry.pendingID,
        let found = queue.items.first(where: { $0.id == pendingID })
      {
        ids.insert(found.id)
      } else if !entry.text.isEmpty, entry.attachments.isEmpty {
        let matches = queue.items.filter { $0.text.trimmed == entry.text }
        if matches.count == 1, let found = matches.first { ids.insert(found.id) }
      }
    }
    return (ids, texts)
  }
  mutating func acknowledge(
    _ rowID: String, itemID: String?, pendingID: String? = nil, queued: Bool = false
  ) {
    guard let idx = entries.firstIndex(where: { $0.rowID == rowID }) else { return }
    let changed = entries[idx].submittedToQueue != queued
    entries[idx].isAcknowledged = true
    entries[idx].submittedToQueue = queued
    entries[idx].itemID = itemID
    entries[idx].pendingID = pendingID
    if changed { generation += 1 }
  }
  mutating func withdraw(_ rowID: String) {
    let before = entries.count
    entries.removeAll { $0.rowID == rowID }
    if entries.count != before { generation += 1 }
  }
  @discardableResult mutating func retireEchoes(in transcript: [Row]) -> [Entry] {
    guard !entries.isEmpty else { return [] }
    var retired: [Entry] = []
    let users = transcript.filter {
      $0.role == .user && !$0.isEphemeral && $0.startupDelivery == nil
    }
    for row in transcript
    where !row.isEphemeral && (row.role == .user || row.activity?.kind == .systemNotice)
      && !claimedRowIDs.contains(row.id)
    {
      if let idx = entries.firstIndex(where: {
        (row.startupDelivery == nil ? $0.itemID : $0.pendingID) == row.id
      }) {
        claimedRowIDs.insert(row.id)
        retired.append(entries.remove(at: idx))
      }
    }
    for (pos, row) in users.enumerated() where !claimedRowIDs.contains(row.id) {
      let text = row.text.trimmed
      if let echoed = entries.firstIndex(where: { entry in
        guard entry.itemID == nil,
          entry.precedingUserRowID.flatMap({ id in users.firstIndex { $0.id == id } }).map({
            pos > $0
          }) ?? true
        else { return false }
        if !entry.text.isEmpty { return text == entry.text || text.hasSuffix("\n\n" + entry.text) }
        if row.attachments.isEmpty { return text.isEmpty }
        return row.attachments.elementsEqual(entry.attachments) { $0.title == $1.title }
      }) {
        claimedRowIDs.insert(row.id)
        retired.append(entries.remove(at: echoed))
      }
    }
    if !retired.isEmpty { generation += 1 }
    return retired
  }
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
/// Messages the user queued to send after the running turn, in send order.
public struct MessageQueue: Equatable, Sendable {
  /// Where a queued message stands.
  public enum State: Equatable, Sendable {
    case queued, sending, waitingForHost
    case failed(String)
  }
  /// A file that goes with a queued message.
  public struct File: Equatable, Sendable {
    /// The file name.
    public let name: String
    /// An image rather than a document.
    public let isImage: Bool
    /// Creates a file.
    public init(name: String, isImage: Bool) { (self.name, self.isImage) = (name, isImage) }
  }
  /// What a message carries besides its text.
  public struct Extras: Equatable, Sendable {
    /// The core's hold of its files, or `nil` without files.
    public var holdID: UInt64?
    /// Its files, in order.
    public var files: [File] = []
    /// Workspace paths tagged with `@`, sent as marker lines ahead of the text.
    public var mentions: [String] = []
    /// Creates extras.
    public init(holdID: UInt64? = nil, files: [File] = [], mentions: [String] = []) {
      (self.holdID, self.files, self.mentions) = (holdID, files, mentions)
    }
    /// Nothing besides the text.
    public var isEmpty: Bool { holdID == nil && files.isEmpty && mentions.isEmpty }
  }
  /// One queued message.
  public struct Item: Equatable, Sendable, Identifiable {
    /// Stable id.
    public let id: Int
    /// The text; empty when the files or paths are the message.
    public internal(set) var text: String
    /// Where it stands.
    public internal(set) var state: State
    /// Its files and tagged paths.
    public internal(set) var extras: Extras
  }
  /// Why a queue operation was refused.
  public enum Refusal: Error, Equatable, Sendable { case empty, missing, sending }
  /// The messages, oldest first.
  public private(set) var items: [Item] = []
  private var lastID = 0
  /// Creates an empty queue.
  public init() {}
  /// Whether nothing is queued.
  public var isEmpty: Bool { items.isEmpty }
  /// A message is being sent.
  public var isSending: Bool { items.contains { $0.state == .sending } }
  /// Appends `text` with `extras`.
  @discardableResult public mutating func enqueue(_ text: String, extras: Extras = Extras())
    throws(Refusal) -> Item
  {
    let trimmed = text.trimmed
    guard !trimmed.isEmpty || !extras.isEmpty else { throw .empty }
    let item = make(trimmed, extras: extras, state: .queued)
    items.append(item)
    return item
  }
  private mutating func make(_ text: String, extras: Extras, state: State) -> Item {
    lastID += 1
    return Item(id: lastID, text: text, state: state, extras: extras)
  }
  /// Replaces a message's text. A failed message becomes queued again.
  public mutating func edit(_ id: Int, text: String) throws(Refusal) {
    let (trimmed, idx) = (text.trimmed, try index(of: id))
    guard !trimmed.isEmpty || !items[idx].extras.isEmpty else { throw .empty }
    guard items[idx].state != .sending else { throw .sending }
    items[idx].text = trimmed
    if items[idx].state != .waitingForHost { items[idx].state = .queued }
  }
  /// Removes a message.
  public mutating func remove(_ id: Int) throws(Refusal) {
    items.remove(at: try mutableIndex(of: id))
  }
  mutating func removeNewest() { _ = items.popLast() }
  /// Moves messages, as `List.onMove` reports it.
  public mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
    let moving = offsets.sorted().filter { items.indices.contains($0) }.map { items[$0] }
    let before = offsets.filter { $0 < destination }.count
    items.removeAll { item in moving.contains { $0.id == item.id } }
    items.insert(contentsOf: moving, at: min(max(destination - before, 0), items.count))
  }
  /// The message to send next, or `nil`.
  public func next(isRunning: Bool, isBlocked: Bool) -> Item? {
    guard !isRunning, !isBlocked, !isSending, let first = items.first, first.state == .queued
    else { return nil }
    return first
  }
  var isHoldingForHost: Bool { items.contains { $0.state == .waitingForHost } }
  /// Holds `text`, refused while the host was offline, ahead of the messages queued after it.
  public mutating func hold(_ text: String, extras: Extras = Extras()) {
    let item = make(text.trimmed, extras: extras, state: .waitingForHost)
    items.insert(item, at: items.firstIndex { $0.state != .waitingForHost } ?? items.endIndex)
  }
  /// Ends a send the server refused because the host is offline: the message waits for it.
  public mutating func waitForHost(_ id: Int) {
    if let idx = items.firstIndex(where: { $0.id == id }) { items[idx].state = .waitingForHost }
  }
  mutating func releaseHeld() {
    for idx in items.indices where items[idx].state == .waitingForHost {
      items[idx].state = .queued
    }
  }
  /// Marks a message as sending (drain, Send now, or Retry).
  public mutating func begin(_ id: Int) throws(Refusal) -> Item {
    let idx = try mutableIndex(of: id)
    items[idx].state = .sending
    return items[idx]
  }
  /// Ends a send: a delivered message leaves the queue, a failed one keeps its place.
  public mutating func finish(_ id: Int, failure: String?) {
    guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
    if let failure { items[idx].state = .failed(failure) } else { items.remove(at: idx) }
  }
  private func mutableIndex(of id: Int) throws(Refusal) -> Int {
    let idx = try index(of: id)
    guard items[idx].state != .sending else { throw .sending }
    return idx
  }
  private func index(of id: Int) throws(Refusal) -> Int {
    guard let idx = items.firstIndex(where: { $0.id == id }) else { throw .missing }
    return idx
  }
}
/// The `/rewind` picker of a Claude session (the web's `RewindPicker`).
@Observable public final class RewindPicker: Identifiable {
  /// Where reading the prompts stands.
  public enum Phase: Equatable, Sendable {
    case loading, loaded
    case failed(String)
  }
  /// Where reading older prompts stands.
  public enum OlderPhase: Equatable, Sendable {
    case idle, loading
    case failed(String)
  }
  /// This opening of the picker, so a sheet shows it once.
  public let id = UUID()
  /// The first batch.
  public private(set) var phase = Phase.loading
  /// The prompts read so far, newest first.
  public private(set) var prompts: [RewindPrompt] = []
  /// Where older prompts continue; `nil` once none remain.
  public private(set) var olderCursor: String?
  /// The older batch.
  public private(set) var older = OlderPhase.idle
  let sessionID: String
  private let core: ClientCore
  init(sessionID: String, core: ClientCore) { (self.sessionID, self.core) = (sessionID, core) }
  /// Reads the newest prompts.
  public func load() async {
    phase = .loading
    phase = (await fetchPage(after: nil)).map(Phase.failed) ?? .loaded
  }
  /// Reads the next older batch, once the first is listed; one at a time.
  public func loadOlder() async {
    guard phase == .loaded, let cursor = olderCursor, older != .loading else { return }
    older = .loading
    if let msg = await fetchPage(after: cursor) { older = .failed(msg) }
  }
  private func fetchPage(after cursor: String?) async -> String? {
    do {
      let page = try await core.rewindPrompts(sessionId: sessionID, after: cursor)
      prompts = cursor == nil ? page.prompts : prompts + page.prompts
      (olderCursor, older) = (page.olderCursor, .idle)
      return nil
    } catch { return coreError(error).message }
  }
}
/// What a rewind left for the caller.
public struct RewindOutcome: Equatable, Sendable {
  /// The new session, holding the history before the prompt, with the prompt in its composer.
  public var sessionID: String
  /// What did not come back with the prompt; `nil` when everything did.
  public var warning: String?
}
extension ComposerStore {
  /// Closes the `/rewind` picker without rewinding.
  public func dismissRewindPicker() { rewindPicker = nil }
  /// Continues the conversation from just before `prompt` in a new session.
  public func rewind(to prompt: RewindPrompt) async -> RewindOutcome? {
    rewindPicker = nil
    let rewound: Rewound
    do { rewound = try await core.rewindSession(sessionId: sessionID, itemId: prompt.itemId) } catch
    {
      commandNotice = "Rewind failed: \(coreError(error).message)"
      return nil
    }
    do {
      let restored = try await core.restoreRewoundPrompt(rewound: rewound)
      let missing = restored.unrestored.map(\.filename)
      let warning =
        rewound.attachmentsIncomplete || !missing.isEmpty
        ? "Some attachments couldn't be restored. Attach them again before sending."
          + (missing.isEmpty ? "" : " Missing: \(missing.joined(separator: ", ")).") : nil
      return RewindOutcome(sessionID: rewound.sessionId, warning: warning)
    } catch {
      if case .Session(.notConnected, _, _, _, _) = coreError(error) { return nil }
      return RewindOutcome(
        sessionID: rewound.sessionId,
        warning: "The prompt could not be put back in the composer: \(coreError(error).message)")
    }
  }
}
