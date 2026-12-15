import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A choice from the pull request host's Markdown completion search.
public struct PullRequestMarkdownChoice: Hashable, Sendable {
  /// The entire token to insert, including its prefix.
  public let insert: String
  /// The provider display name or title.
  public let title: String

  /// Creates a host-backed choice.
  public init(insert: String, title: String) {
    self.insert = insert
    self.title = title
  }
}

/// A completion source bound to one authenticated pull request.
public struct PullRequestMarkdownSearch: Sendable {
  /// Stable identity for server, account and PR.
  public let scope: String
  /// Search for references after # and people after @.
  public let search: @MainActor @Sendable (Bool, String) async -> [PullRequestMarkdownChoice]

  /// Creates a search for text entered in this pull request.
  public init(
    scope: String,
    search: @escaping @MainActor @Sendable (Bool, String) async -> [PullRequestMarkdownChoice]
  ) {
    self.scope = scope
    self.search = search
  }
}

extension NativeViewContext {
  /// Provides mention and reference suggestions for the current pull request.
  public var pullRequestMarkdownSearch: PullRequestMarkdownSearch? {
    get { self[PullRequestMarkdownSearchOption.self] }
    set { self[PullRequestMarkdownSearchOption.self] = newValue }
  }

  private enum PullRequestMarkdownSearchOption: NativeContextKey {
    static let defaultValue: PullRequestMarkdownSearch? = nil
  }
}

struct PullRequestCompletionToken: Hashable {
  let references: Bool
  let query: String
  let range: Range<String.Index>

  static func read(_ text: String, caret: String.Index) -> Self? {
    guard let caret = caret.samePosition(in: text) else { return nil }
    func tokenCharacter(_ character: Character) -> Bool {
      character.isASCII && (character.isLetter || character.isNumber || "_./-".contains(character))
    }
    guard caret == text.endIndex || !tokenCharacter(text[caret]) else { return nil }
    var start = caret
    while start > text.startIndex, tokenCharacter(text[text.index(before: start)]) {
      start = text.index(before: start)
    }
    guard start > text.startIndex else { return nil }
    let sign = text.index(before: start)
    guard text[sign] == "#" || text[sign] == "@" else { return nil }
    if sign > text.startIndex {
      let preceding = text[text.index(before: sign)]
      guard preceding.isWhitespace || "([{\"'>*_~".contains(preceding) else { return nil }
    }
    let lineStart =
      text[..<sign].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
    let line = text[lineStart..<sign]
    guard !line.hasPrefix("    "), !line.drop(while: { $0 == " " }).hasPrefix("```"),
      !line.drop(while: { $0 == " " }).hasPrefix("~~~"),
      line.filter({ $0 == "`" }).count.isMultiple(of: 2)
    else { return nil }
    if let link = line.range(of: "](", options: .backwards), !line[link.upperBound...].contains(")")
    {
      return nil
    }
    let query = String(text[start..<caret])
    let references = text[sign] == "#"
    guard
      references
        ? !query.contains("/")
        : (query.isEmpty
          || query.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*(?:\/[A-Za-z0-9_.-]*)?/) != nil)
    else { return nil }
    return Self(references: references, query: query, range: sign..<caret)
  }

  func inserting(_ pick: String, in text: String) -> (text: String, caret: String.Index) {
    let suffix = text[range.upperBound...]
    let space = suffix.first?.isWhitespace == true ? "" : " "
    let prefix = text[..<range.lowerBound]
    let updated = prefix + pick + space + suffix
    return (
      String(updated), updated.index(updated.startIndex, offsetBy: prefix.count + pick.count + 1)
    )
  }
}

/// Retains the text view and selection while remote Markdown completion choices change.
public final class PullRequestMarkdownField: NativeLayoutView {
  /// The text field that owns the selection while suggestions change.
  public let editor: ContentField
  private var text: NativeValue<String>
  private var context: NativeViewContext
  private let column = NativeStack(spacing: 3)
  private let suggestions = NativeStack(spacing: 3)
  private var selection: NSRange?
  private(set) var lastSelection: NSRange?
  private var pending: Task<Void, Never>?
  private var request: Request?

  private struct Request: Equatable {
    let scope: String
    let token: PullRequestCompletionToken
    let original: String
  }

  /// Creates a Markdown editor bound to the draft with a range of visible line counts.
  public init(
    _ prompt: String, text: NativeValue<String>, lines: ClosedRange<Int> = 3...8,
    in context: NativeViewContext
  ) {
    self.text = text
    self.context = context
    editor = ContentField(prompt, text: text, lines: lines, in: context)
    super.init(frame: .zero)
    addSubview(column)
    column.append(editor)
    column.append(suggestions)
    suggestions.isHidden = true
    editor.onSelection = { [weak self] range in
      self?.selection = range
      if let range { self?.lastSelection = range }
      self?.search()
    }
    attachmentDidChange = { [weak self] attached in
      if !attached { self?.selection = nil }
      self?.search()
    }
  }

  /// The field requires a draft binding and cannot be loaded from an archive.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  isolated deinit { pending?.cancel() }

  /// Rebinds the draft and refreshes completions for the current pull request.
  public func update(text: NativeValue<String>, in context: NativeViewContext) {
    self.text = text
    self.context = context
    editor.bind(text)
    search()
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    column.preferredSize(in: limit)
  }

  private func current() -> Request? {
    let value = text.value
    guard let source = context.pullRequestMarkdownSearch,
      let selection, selection.length == 0, let range = Range(selection, in: value),
      let token = PullRequestCompletionToken.read(value, caret: range.lowerBound)
    else { return nil }
    return Request(scope: source.scope, token: token, original: value)
  }

  private func search() {
    let next = current()
    guard request != next else { return }
    request = next
    pending?.cancel()
    suggestions.reset()
    suggestions.isHidden = true
    invalidateMeasurement()
    guard let next, let source = context.pullRequestMarkdownSearch else { return }
    pending = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(180))) } catch { return }
      let rows = await source.search(next.token.references, next.token.query)
      guard !Task.isCancelled, let self, self.current() == next else { return }
      self.show(rows, for: next)
    }
  }

  private func show(_ rows: [PullRequestMarkdownChoice], for request: Request) {
    for choice in rows.prefix(8) {
      let label = "\(choice.insert)  \(choice.title)"
      let button = ContentAction(label, in: context) { [weak self] in
        guard let self, self.current() == request else { return }
        let edit = request.token.inserting(choice.insert, in: request.original)
        self.text.value = edit.text
        self.selection = NSRange(edit.caret..<edit.caret, in: edit.text)
        self.search()
        self.editor.focus(selection: self.selection)
      }
      #if os(macOS)
        button.alignment = context.isRightToLeft ? .right : .left
        button.controlSize = .small
      #else
        button.contentHorizontalAlignment = .leading
      #endif
      suggestions.append(button)
    }
    suggestions.isHidden = rows.isEmpty
    invalidateMeasurement()
  }
}
