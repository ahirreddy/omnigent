public import Foundation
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
  private let fileURL: URL
  private let saveDelay: Duration
  typealias Drafts = [String: [String: SavedDraft]]
  typealias Write = @Sendable (Drafts, URL) -> String?
  private let writer = DispatchQueue(label: "ai.omnigent.drafts.writer", qos: .utility)
  private let write: Write
  private var drafts: Drafts
  private var needsSave = false
  private var pendingSave: Task<Void, Never>?
  private var reportFailure: (@MainActor (String) -> Void)?
  /// An archive stored at `fileURL`, read now.
  public convenience init(fileURL: URL, saveDelay: Duration = .milliseconds(500)) {
    self.init(fileURL: fileURL, saveDelay: saveDelay) { Self.writeFile($0, to: $1) }
  }
  init(fileURL: URL, saveDelay: Duration, write: @escaping Write) {
    (self.write, self.fileURL, self.saveDelay, drafts) = (write, fileURL, saveDelay, [:])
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
    pendingSave = nil
    needsSave = false
    // A lifecycle flush must finish after any older snapshot already on the writer.
    didWrite(writer.sync { [drafts, fileURL, write] in write(drafts, fileURL) })
  }
  private func scheduleSave() {
    guard pendingSave == nil else { return }
    pendingSave = Task { [weak self, saveDelay] in
      guard await sleepIfNotCancelled(for: saveDelay), let self else { return }
      needsSave = false
      let error = await withCheckedContinuation { continuation in
        writer.async { [drafts, fileURL, write] in
          continuation.resume(returning: write(drafts, fileURL))
        }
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
  /// The quotes as the core's reply-draft records.
  public var replyQuotes: [ReplyQuote] {
    quotes.map { ReplyQuote(before: $0.before, text: $0.text) }
  }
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
    let joined = Quote(before: Self.joinParagraphs(text, head.before), text: head.text)
    return Self(
      text: later.text, quotes: quotes + [joined] + later.quotes.dropFirst(), mentions: paths)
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
