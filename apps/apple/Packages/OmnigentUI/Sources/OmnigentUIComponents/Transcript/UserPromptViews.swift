import SwiftUI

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
struct UserPromptBody: View {
  let text: String
  var references: ChatPullRequestReferences?
  /// Reads a design-tool message as its card; a message from another session stays words.
  var showsDesignRequest = true
  /// Tints a leading command the session knows (``PromptCommand``); not for a message from
  /// another session or with attachments, which aren't commands.
  var tintsCommand = false
  @Environment(\.promptCommands) private var commands
  @State private var isExpanded = false

  var body: some View {
    let prompt = UserPrompt.parse(text)
    let collapsed = isExpanded ? nil : UserPrompt.collapsed(prompt.text)
    let design = showsDesignRequest ? DesignRequest.parse(prompt.text) : nil
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      if !prompt.mentions.isEmpty {
        AttachedPathChips(mentions: prompt.mentions)
      }
      if let design {
        let shown = collapsed == nil ? design : design.clipped(to: UserPrompt.collapseThreshold)
        words(shown.request)
        DesignRequestSubject(request: shown)
      } else {
        let shown = collapsed.map { $0 + "\u{2026}" } ?? prompt.text
        words(tintsCommand ? PromptCommand.marked(shown, commands: commands) : shown)
      }
      if collapsed != nil {
        UserPromptToggle(title: UserPrompt.expandTitle(prompt.text), collapses: false) {
          isExpanded = true
        }
      } else if UserPrompt.collapsed(prompt.text) != nil {
        UserPromptToggle(title: UserPrompt.collapseTitle, collapses: true) { isExpanded = false }
      }
    }
  }
}

extension UserPromptBody {
  @ViewBuilder fileprivate func words(_ text: String) -> some View {
    if !text.isEmpty {
      MessageMarkdown(text: text, fillsWidth: false, linkedText: references?.resolve(text))
        .environment(\.markdownFillsWidth, false)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

extension UserPrompt {
  /// The button that folds an expanded long prompt again.
  static let collapseTitle = "Collapse prompt"
}

/// A long prompt's "Show full prompt" button, or, once it shows whole, "Collapse prompt".
struct UserPromptToggle: View {
  let title: String
  /// It folds the prompt again.
  let collapses: Bool
  let toggle: @MainActor () -> Void

  var body: some View {
    if collapses {
      button
    } else {
      button.accessibilityIdentifier("user-prompt-show-more")
    }
  }

  private var button: some View {
    Button(title, action: toggle)
      .buttonStyle(.borderless)
      .font(.callout)
  }
}

/// A prompt's @-mentioned workspace paths as chips.
struct AttachedPathChips: View {
  let mentions: [UserPrompt.Mention]

  var body: some View {
    FlowLayout(spacing: Theme.Spacing.extraSmall) {
      ForEach(mentions, id: \.self) { mention in
        Label(mention.path, systemImage: mention.symbol)
          .font(.caption)
          .lineLimit(1)
          .truncationMode(.middle)
          .padding(.horizontal, Theme.Spacing.small)
          .padding(.vertical, Theme.Spacing.tiny)
          .background(.quaternary, in: Capsule())
          .help(mention.path)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(UserPrompt.attachedPathLabel(mentions)))
  }
}
