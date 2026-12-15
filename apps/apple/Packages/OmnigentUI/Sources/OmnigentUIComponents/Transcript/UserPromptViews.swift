import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A user message as the web shows it: the `[Attached: path]` markers an @-mention adds become
/// chips, and a prompt over 12,000 characters starts collapsed.
nonisolated enum UserPrompt {
  /// The length past which a prompt starts collapsed.
  static let collapseThreshold = 12_000

  /// One @-mentioned workspace file or folder.
  struct Mention: Hashable, Sendable {
    let path: String
    let isFolder: Bool

    var symbol: String { isFolder ? "folder" : "doc" }
  }

  static func attachedPathLabel(_ mentions: [Mention]) -> LocalizedStringResource {
    "Attached \(mentions.map(\.path).joined(separator: ", "))"
  }

  /// `text` without its attachment markers, and the workspace paths they name. Absolute paths
  /// are uploads, already shown as attachments, so they are dropped without a chip.
  static func parse(_ text: String) -> (text: String, mentions: [Mention]) {
    guard text.contains("[Attached") else { return (text, []) }
    // Both wordings the native executors emit: "[Attached: …]" and "[Attached file: …]".
    let marker = /\[Attached(?: file)?:\s*([^\]]*)\][ \t]*(?:\r?\n)*/
    let matches = text.matches(of: marker)
    guard !matches.isEmpty else { return (text, []) }
    var mentions: [Mention] = []
    var stripped = ""
    var previousEnd = text.startIndex
    for match in matches {
      stripped.append(contentsOf: text[previousEnd..<match.range.lowerBound])
      previousEnd = match.range.upperBound
      let raw = match.1.trimmingCharacters(in: .whitespaces)
      guard !raw.isEmpty, !isAbsolute(raw) else { continue }
      let isFolder = raw.hasSuffix("/")
      mentions.append(Mention(path: isFolder ? String(raw.dropLast()) : raw, isFolder: isFolder))
    }
    stripped.append(contentsOf: text[previousEnd...])
    let trimmed = String(stripped.reversed().drop(while: \.isWhitespace).reversed())
    return (trimmed, mentions)
  }

  /// The first `collapseThreshold` characters of `text`, or `nil` when it is short enough.
  static func collapsed(_ text: String) -> String? {
    guard text.count > collapseThreshold else { return nil }
    return String(text.prefix(collapseThreshold))
  }

  /// The web's expand button: "Show full prompt (12,345 chars)".
  static func expandTitle(_ text: String) -> String {
    "Show full prompt (\(text.count.formatted()) chars)"
  }

  private static func isAbsolute(_ path: String) -> Bool {
    path.hasPrefix("/") || path.hasPrefix("\\\\")
      || path.wholeMatch(of: /[A-Za-z]:[\\\/].*/) != nil
  }
}

/// The text of a user bubble: mention chips above Markdown, collapsed with "Show full prompt" when long, as the web.
/// A design-tool message shows its words and what it was about (``DesignRequestSubject``).
struct UserPromptBody {
  let text: String
  var references: ChatPullRequestReferences?
  /// Reads a design-tool message as its card; a message from another session stays words.
  var showsDesignRequest = true
  /// Tints a leading command the session knows (``PromptCommand``); not for a message from
  /// another session or with attachments, which aren't commands.
  var tintsCommand = false

  func makeView(in context: NativeViewContext) -> NativeView {
    let prompt = UserPrompt.parse(text)
    let shortened = UserPrompt.collapsed(prompt.text)
    let design = showsDesignRequest ? DesignRequest.parse(prompt.text) : nil
    let slot = NativeSlot(frame: .zero)

    @MainActor func show(_ expanded: Bool, in container: NativeSlot) {
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
      if !prompt.mentions.isEmpty {
        stack.append(AttachedPathChips(mentions: prompt.mentions).makeView(in: context))
      }
      let collapsed = expanded ? nil : shortened
      let subject = collapsed == nil ? design : design?.clipped(to: UserPrompt.collapseThreshold)
      let shown = collapsed.map { $0 + "\u{2026}" } ?? prompt.text
      let words =
        subject?.request
        ?? (tintsCommand ? PromptCommand.marked(shown, commands: context.promptCommands) : shown)
      if !words.isEmpty {
        stack.append(
          MessageMarkdown(text: words, fillsWidth: false, linkedText: references?.resolve(words))
            .makeView(in: context))
      }
      if let subject { stack.append(DesignRequestSubject(request: subject).makeView(in: context)) }
      if shortened != nil {
        stack.append(
          UserPromptToggle(
            title: expanded ? UserPrompt.collapseTitle : UserPrompt.expandTitle(prompt.text),
            collapses: expanded
          ) { [weak container] in
            if let container { show(!expanded, in: container) }
          }.makeView(in: context))
      }
      container.content = stack
    }

    show(false, in: slot)
    return slot
  }
}

extension UserPrompt {
  /// The button that folds an expanded long prompt again.
  static let collapseTitle = "Collapse prompt"
}

/// A long prompt's "Show full prompt" button, or, once it shows whole, "Collapse prompt".
struct UserPromptToggle {
  let title: String
  /// It folds the prompt again.
  let collapses: Bool
  let toggle: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      if let view = MacMessageAccessory(
        .promptToggle(title: title, collapses: collapses), in: context, onToggle: toggle
      ) {
        return view
      }
    #endif
    let button = ContentAction(title, in: context, action: toggle)
    if !collapses { button.identify("user-prompt-show-more") }
    return button
  }
}

struct AttachedPathChips {
  let mentions: [UserPrompt.Mention]

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      if let view = MacMessageAccessory(.mentions(mentions), in: context) { return view }
    #endif
    let flow = FlowLayout(spacing: Theme.Spacing.extraSmall)
    for mention in mentions {
      let label = contentLabel(mention.path, font: context.font(.caption1), lines: 1)
      label.lineBreakMode = .byTruncatingMiddle
      let chip = NativeStack(
        .horizontal, spacing: Theme.Spacing.tiny,
        insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.tiny),
        alignment: .center, views: [contentIcon(mention.symbol, size: 14), label])
      chip.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: 14)
      chip.explain(mention.path)
      flow.addSubview(chip)
    }
    flow.describeContent(String(localized: UserPrompt.attachedPathLabel(mentions)))
    return flow
  }
}
