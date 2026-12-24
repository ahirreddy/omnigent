import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A session the account can tag in a question's typed answer.
nonisolated public struct AnswerSession: Identifiable, Hashable, Sendable {
  /// The server session id.
  public let id: String
  /// The title safe to display in a session marker.
  public let title: String
  /// Whether the session was spawned by the answering agent.
  public let isSubagent: Bool

  /// Creates a session choice from the server's id and title.
  public init(id: String, title: String, isSubagent: Bool = false) {
    self.id = id
    let words = title.split { $0.isWhitespace || "\"[]".contains($0) }
    self.title = words.isEmpty ? "Untitled session" : words.joined(separator: " ")
    self.isSubagent = isSubagent
  }

  var marker: String {
    "[Session: \"\(title)\" id=\(id) subagent=\(isSubagent ? "yes" : "no")]"
  }

  var hasValidID: Bool {
    !id.isEmpty
      && id.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
          || [45, 58, 95].contains($0)
      }
  }
}

/// Loaded sidebar rows and title search for the current conversation's server.
public struct AnswerSessionDirectory: Sendable {
  let loaded: @MainActor @Sendable () -> [AnswerSession]
  let search: @MainActor @Sendable (String) async -> [AnswerSession]

  /// Supplies the local session list and the server's title search.
  public init(
    loaded: @escaping @MainActor @Sendable () -> [AnswerSession],
    search: @escaping @MainActor @Sendable (String) async -> [AnswerSession]
  ) {
    self.loaded = loaded
    self.search = search
  }
}

extension NativeViewContext {
  /// The current conversation's session picker for question answers.
  public var answerSessionDirectory: AnswerSessionDirectory? {
    get { self[AnswerSessionDirectoryOption.self] }
    set { self[AnswerSessionDirectoryOption.self] = newValue }
  }

  private enum AnswerSessionDirectoryOption: NativeContextKey {
    static let defaultValue: AnswerSessionDirectory? = nil
  }
}

nonisolated struct AnswerSessionTag: Hashable {
  let session: AnswerSession
  /// Visible label including a disambiguating suffix when two tagged sessions share a title.
  let label: String

  init(session: AnswerSession, existing: [Self]) {
    self.session = session
    if let same = existing.first(where: { $0.session.id == session.id }) {
      label = same.label
      return
    }
    let taken = Set(existing.map(\.label))
    let title = session.title
    guard taken.contains(title) else {
      label = title
      return
    }
    let suffixes = [String(session.id.prefix(6)), String(session.id.prefix(12)), session.id]
    if let available = suffixes.map({ "\(title) (\($0))" }).first(where: { !taken.contains($0) }) {
      label = available
      return
    }
    var suffix = 2
    while taken.contains("\(title) (\(suffix))") { suffix += 1 }
    label = "\(title) (\(suffix))"
  }

  private static let hint =
    "[Tagged sessions: read with sys_session_get_history; if asked to message one, use "
    + "sys_session_send if it is your own subagent and that tool is available, otherwise sys_session_message]"

  enum Part: Equatable {
    case text(String)
    case session(id: String, title: String, subagent: Bool)
  }

  /// Only an actual tagged answer carries the tool hint at the very end.
  static func splitSubmitted(_ text: String) -> [Part] {
    let end = text.trimmingSuffix(while: \.isWhitespace)
    guard let hint = end.range(of: "[Tagged sessions:", options: .backwards),
      end.last == "]", !end[hint.upperBound...].dropLast().contains("]")
    else { return [.text(text)] }
    let body = String(end[..<hint.lowerBound]).trimmingSuffix(while: \.isWhitespace)
    let marker = #/\[Session: "([^"\]]*)" id=([A-Za-z0-9_:-]+) subagent=(yes|no)\]/#
    var parts: [Part] = []
    var start = body.startIndex
    for match in body.matches(of: marker) {
      if start < match.range.lowerBound {
        parts.append(.text(String(body[start..<match.range.lowerBound])))
      }
      let (_, title, id, subagent) = match.output
      parts.append(.session(id: String(id), title: String(title), subagent: subagent == "yes"))
      start = match.range.upperBound
    }
    guard !parts.isEmpty else { return [.text(text)] }
    if start < body.endIndex { parts.append(.text(String(body[start...]))) }
    return parts
  }

  static func expand(_ text: String, tags: [Self]) -> String {
    let tags = tags.filter(\.session.hasValidID)
    let ranges = ComposerTokens.mentions(in: text, paths: tags.map(\.label))
    guard !ranges.isEmpty else { return text }
    let markers = Dictionary(
      tags.map { ("@" + $0.label, $0.session.marker) }, uniquingKeysWith: { first, _ in first })
    var result = text
    for offsets in ranges.reversed() {
      let lower = result.index(result.startIndex, offsetBy: offsets.lowerBound)
      let upper = result.index(lower, offsetBy: offsets.count)
      if let marker = markers[String(result[lower..<upper])] {
        result.replaceSubrange(lower..<upper, with: marker)
      }
    }
    result = result.trimmingCharacters(in: .whitespacesAndNewlines)
    if result.hasSuffix(hint) { return result }
    return result + "\n\n" + hint
  }
}

final class AnswerSessionField: NativeSlot {
  @NativeValue private var text: String
  @NativeValue private var tags: [AnswerSessionTag]
  private let directory: AnswerSessionDirectory
  private let editor: ContentField
  private let results = AnswerSuggestions(frame: .zero)
  private var dismissed: String?
  private var query: NSRange?
  private var needle: String?
  private var search: Task<Void, Never>?

  init(
    editor: ContentField, text: NativeValue<String>, tags: NativeValue<[AnswerSessionTag]>,
    directory: AnswerSessionDirectory
  ) {
    _text = text
    _tags = tags
    self.directory = directory
    self.editor = editor
    super.init(frame: .zero)
    content = NativeStack(spacing: Theme.Spacing.tiny, views: [editor, results])
    results.isHidden = true
    editor.onSelection = { [weak self] selection in self?.refresh(selection) }
    editor.keyPressed = { [weak self] key in self?.handle(key) == true }
    results.pick = { [weak self] row in self?.pick(row) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  deinit { search?.cancel() }

  static func mention(in text: String, at caret: String.Index, titles: [String]) -> Range<
    String.Index
  >? {
    guard let sign = text[..<caret].lastIndex(of: "@"),
      sign == text.startIndex || text[text.index(before: sign)].isWhitespace
    else { return nil }
    let query = text[text.index(after: sign)..<caret]
    guard !query.contains("/"), !query.contains(where: { $0.isWhitespace && $0 != " " }) else {
      return nil
    }
    if query.contains(" ") {
      guard query.first != " ", !query.contains("  "), query.utf16.count <= 80,
        titles.contains(where: { $0.localizedCaseInsensitiveContains(String(query)) })
      else { return nil }
    }
    return sign..<caret
  }

  private func handle(_ key: ContentField.Key) -> Bool {
    guard query != nil else { return false }
    if key == .cancel {
      dismissed = text
      refresh(nil)
      return true
    }
    guard !results.rows.isEmpty else { return false }
    switch key {
    case .moveUp: results.move(-1)
    case .moveDown: results.move(1)
    case .accept: pick(results.rows[results.index])
    case .cancel: break
    }
    return true
  }

  private func refresh(_ selection: NSRange?) {
    guard let selection, selection.length == 0, dismissed != text,
      let caret = Range(selection, in: text)?.lowerBound,
      let range = Self.mention(in: text, at: caret, titles: results.rows.map(\.title))
    else {
      search?.cancel()
      query = nil
      needle = nil
      results.show([])
      return
    }
    query = NSRange(range, in: text)
    let next = String(text[range].dropFirst())
    guard next != needle else { return }
    needle = next
    search?.cancel()
    let local = directory.loaded()
    results.show(rows(local, matching: next), reset: true)
    guard !next.isEmpty else { return }
    search = Task { [weak self, directory] in
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      let remote = await directory.search(next)
      guard !Task.isCancelled, let self, self.needle == next else { return }
      results.show(rows(local + remote, matching: next))
    }
  }

  private func rows(_ sessions: [AnswerSession], matching needle: String) -> [AnswerSession] {
    var seen = Set<String>()
    return sessions.filter {
      $0.hasValidID && (needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle))
        && seen.insert($0.id).inserted
    }
  }

  private func pick(_ session: AnswerSession) {
    guard let query, let range = Range(query, in: text),
      String(text[range]) == "@" + (needle ?? "")
    else { return }
    let tag = AnswerSessionTag(session: session, existing: tags)
    let insertion = "@" + tag.label + " "
    let updated = text.replacingCharacters(in: range, with: insertion)
    text = updated
    if !tags.contains(tag) { tags.append(tag) }
    dismissed = updated
    refresh(nil)
    editor.focus(selection: NSRange(location: query.location + insertion.utf16.count, length: 0))
  }
}

/// Reuses visible rows even when an empty query matches the entire sidebar.
private final class AnswerSuggestions: NativeLayoutView {
  private(set) var rows: [AnswerSession] = []
  private var rowsByID: [String: AnswerSession] = [:]
  private(set) var index = 0
  var pick: ((AnswerSession) -> Void)?
  private let list: NativeListView<Int, String>

  override init(frame: CGRect) {
    #if os(macOS)
      let height: CGFloat = 26
    #else
      let height: CGFloat = 44
    #endif
    list = NativeListView(style: .plain, scrolls: true, rowHeight: .fixed(height))
    super.init(frame: frame)
    list.acceptsFirstResponder = false
    list.selectionMode = .single(allowsEmpty: true)
    list.activationPolicy = .singleClick
    list.showsSeparators = false
    list.maximumHeight = 160
    list.tableView.describeContent("Sessions")
    list.onActivate = { [weak self] id, _ in
      if let session = self?.rowsByID[id] { self?.pick?(session) }
    }
    #if os(macOS)
      list.makeRow = { _ in
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        return label
      }
      list.configureRow = { [weak self] view, id, _ in
        guard let label = view as? NSTextField, let session = self?.rowsByID[id] else { return }
        label.stringValue = session.title
      }
    #else
      list.makeUIKitCell = { _, key in UITableViewCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let session = self?.rowsByID[id] else { return }
        var config = cell.defaultContentConfiguration()
        config.text = session.title
        config.textProperties.numberOfLines = 1
        config.image = UIImage(systemName: "bubble.left")
        cell.contentConfiguration = config
      }
    #endif
    addSubview(list)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ next: [AnswerSession], reset: Bool = false) {
    guard reset || rows != next else { return }
    rows = next
    rowsByID = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    isHidden = next.isEmpty
    list.apply(rows: next.map(\.id))
    if reset { index = 0 }
    move(0)
    invalidateMeasurement()
  }

  func move(_ delta: Int) {
    guard !rows.isEmpty else { return }
    index = min(max(0, index + delta), rows.count - 1)
    let target = rows[index].id
    list.setSelection([target])
    list.reveal(target, position: .nearest)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    list.preferredSize(in: ControlSizeLimit(width: limit.width ?? 240, height: limit.height))
  }

  override func arrange(in rect: CGRect) {
    list.place(in: rect)
  }
}
