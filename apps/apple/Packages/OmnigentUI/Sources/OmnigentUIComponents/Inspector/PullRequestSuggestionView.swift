import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A review comment's body in parts: Markdown, and the ```` ```suggestion ```` blocks that
/// replace the lines the conversation is on.
nonisolated enum PullRequestReviewBodyPart: Hashable, Sendable {
  /// Markdown between suggestions.
  case markdown(String)
  /// A suggested replacement, without its fence.
  case suggestion(String)

  /// An open code fence: its character, its length, and whether it holds a suggestion.
  private struct Fence {
    let fence: Character
    let length: Int
    let suggestion: Bool
  }

  /// `body` split at its top-level suggestion fences (backticks or tildes, up to three spaces
  /// in); other fenced code, suggestions inside it included, stays Markdown.
  static func split(_ body: String) -> [Self] {
    var parts: [Self] = []
    var markdown: [Substring] = []
    var open: Fence?
    var replacement: [Substring] = []
    func flushMarkdown() {
      let text = markdown.joined(separator: "\n")
      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        parts.append(.markdown(text))
      }
      markdown = []
    }
    for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
      if let fence = open {
        if closes(line, fence: fence.fence, length: fence.length) {
          open = nil
          if fence.suggestion {
            parts.append(.suggestion(replacement.joined(separator: "\n")))
            replacement = []
          } else {
            markdown.append(raw)
          }
        } else if fence.suggestion {
          replacement.append(line)
        } else {
          markdown.append(raw)
        }
        continue
      }
      guard let opening = opens(line) else {
        markdown.append(raw)
        continue
      }
      open = opening
      if opening.suggestion { flushMarkdown() } else { markdown.append(raw) }
    }
    // An unclosed fence runs to the end, as Markdown has it.
    if open?.suggestion == true { parts.append(.suggestion(replacement.joined(separator: "\n"))) }
    flushMarkdown()
    return parts
  }

  private static func opens(_ line: Substring) -> Fence? {
    let indent = line.prefix { $0 == " " }.count
    guard indent <= 3 else { return nil }
    let rest = line.dropFirst(indent)
    guard let fence = rest.first, fence == "`" || fence == "~" else { return nil }
    let length = rest.prefix { $0 == fence }.count
    guard length >= 3 else { return nil }
    let info = rest.dropFirst(length).trimmingCharacters(in: .whitespaces)
    if fence == "`", info.contains("`") { return nil }
    let language = info.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
    return Fence(fence: fence, length: length, suggestion: language == "suggestion")
  }

  private static func closes(_ line: Substring, fence: Character, length: Int) -> Bool {
    let indent = line.prefix { $0 == " " }.count
    guard indent <= 3 else { return false }
    let rest = line.dropFirst(indent)
    let run = rest.prefix { $0 == fence }.count
    return run >= length && rest.dropFirst(run).allSatisfy { $0 == " " || $0 == "\t" }
  }
}

/// The lines a suggestion replaces: the range shown in the diff, or the comment's own snippet
/// once the code moved on.
nonisolated public struct PullRequestSuggestionSource: Hashable, Sendable {
  /// The first line's number.
  public var line: UInt64
  /// The lines, without newlines.
  public var lines: [String]
  /// From the snippet the comment was written on, not the revision shown.
  public var original: Bool

  /// Creates a source.
  /// - Parameters:
  ///   - line: First line number.
  ///   - lines: The lines.
  ///   - original: From the comment's snippet.
  public init(line: UInt64, lines: [String], original: Bool) {
    self.line = line
    self.lines = lines
    self.original = original
  }
}

/// A suggested change drawn as the lines it removes over the ones it adds, as the web's
/// `ReviewSuggestion`; without the original lines, the replacement alone.
struct PullRequestSuggestionView {
  let source: PullRequestSuggestionSource?
  let replacement: String

  private var added: [String] {
    replacement.isEmpty ? [] : replacement.components(separatedBy: "\n")
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let card = NativeStack()
    card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.small)
    card.describeContent("Suggested change")
    let title = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
      alignment: .center)
    title.append(
      contentLabel("Suggested change", font: context.font(.caption1), color: .secondaryText))
    if source?.original == true {
      title.append(
        contentLabel("Original context", font: context.font(.caption2), color: .secondaryText))
    }
    card.append(title)
    card.append(contentDivider())
    let font = NativeFont.monospacedSystemFont(
      ofSize: context.font(.caption1).pointSize, weight: .regular)
    if let source {
      card.append(comparison(source, font: font, in: context))
    } else {
      let lines = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small))
      lines.append(
        contentLabel(
          "Original lines are unavailable for comparison.",
          font: context.font(.caption1), color: .secondaryText))
      lines.append(
        reviewText(replacement.isEmpty ? "(Empty replacement)" : replacement, font: font))
      card.append(lines)
    }
    return card
  }

  private func comparison(
    _ source: PullRequestSuggestionSource, font: NativeFont,
    in context: NativeViewContext
  ) -> NativeView {
    let lines = NativeStack(insets: .init(horizontal: 0, vertical: Theme.Spacing.tiny))
    func append(_ text: [String], sign: String, color: ThemeColor) {
      for (index, line) in text.enumerated() {
        let row = NativeStack(
          .horizontal, spacing: Theme.Spacing.small,
          insets: .init(horizontal: Theme.Spacing.small, vertical: 0), alignment: .start)
        row.backdrop = ThemeBackdrop(.card(tint: color.opacity(0.1)), in: context, radius: 0)
        let number = contentLabel(
          String(source.line + UInt64(index)), font: font, color: .secondaryText)
        #if os(macOS)
          number.alignment = .right
        #else
          number.textAlignment = .right
        #endif
        row.append(number, fixed: max(28, number.contentSizeThatFits().width))
        row.append(contentLabel(sign, font: font, color: color.resolve(in: context)))
        row.append(reviewText(line.isEmpty ? " " : line, font: font), share: 1)
        lines.append(row)
      }
    }
    append(source.lines, sign: "-", color: .prRed)
    append(added, sign: "+", color: .prGreen)
    return lines
  }
}

/// Creates selectable, read-only text for a review comment or suggested change.
public func reviewText(_ text: String, font: NativeFont, color: NativeColor = .primaryText)
  -> NativeView
{
  #if os(macOS)
    return contentLabel(text, font: font, color: color, selectable: true)
  #else
    let view = RequestSelectableText(frame: .zero, textContainer: nil)
    view.isEditable = false
    view.isSelectable = true
    view.isScrollEnabled = false
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.backgroundColor = .clear
    view.textColor = color
    view.text = text
    view.font = font
    return view
  #endif
}

#if os(iOS)
  private final class RequestSelectableText: UITextView, NativeMeasuring {
    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      sizeThatFits(
        CGSize(width: limit.width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
    }
  }
#endif
