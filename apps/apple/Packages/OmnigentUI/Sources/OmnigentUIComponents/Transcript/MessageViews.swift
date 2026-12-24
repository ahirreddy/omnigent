public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  /// Conversation actions for the rows below.
  var conversationActions: ConversationActions {
    get { self[ConversationActionsOption.self] }
    set { self[ConversationActionsOption.self] = newValue }
  }
  /// The width class the components lay out for.
  public var layoutWidth: LayoutWidth {
    get { self[LayoutWidthOption.self] }
    set { self[LayoutWidthOption.self] = newValue }
  }

  private enum ConversationActionsOption: NativeContextKey {
    static let defaultValue = ConversationActions()
  }
  private enum LayoutWidthOption: NativeContextKey { static let defaultValue: LayoutWidth = .regular }
}

/// How a message row is decorated: its timestamp, whether its actions stay visible, and the
/// shared-session author avatar.
nonisolated struct MessageDecoration: Hashable, Sendable {
  var timestamp: Date?
  var showsActions = false
  var showsAvatar = false
  /// How long the turn this answer settles worked ("Worked for 3s"), as the CLI's footer.
  var workedFor: TimeInterval?
  var linkedText: LinkedChatText?
  var promptReferences: ChatPullRequestReferences?
}

/// A user or assistant message, as on the web: user messages in a neutral bubble on the right,
/// assistant prose without a bubble or name. Copy, Fork from here (assistant), Copy link and
/// the timestamp appear on hover or keyboard focus on Mac (always on the last answer while idle),
/// under the last answer on touch, and always in the context menu and as VoiceOver actions.
struct MessageRowView: Equatable {
  let row: Row
  let decoration: MessageDecoration
  var rowSpacing: CGFloat = 0

  func makeView(in context: NativeViewContext) -> NativeView {
    let host = MessageActionsHost(
      row: row, pinned: decoration.showsActions,
      showsOnTouch: decoration.showsActions || row.awaitingAgentSince != nil,
      in: context
    ) { values, focus in
      switch row.role {
      case .user:
        let disclosure = RowDisclosure(values)
        return ObservedContent { userMessage(in: values, focus: focus, disclosure: disclosure) }
      case .assistant, .tool:
        return assistantMessage(in: values, focus: focus)
      }
    }
    if row.role == .user { host.describeContent(speaker) }
    return host.named("message-\(row.id)")
  }

  private func userMessage(
    in context: NativeViewContext, focus: NativeValue<Bool>, disclosure: RowDisclosure
  ) -> NativeView {
    let hasHinge = context.hasDeviceHinge
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall, alignment: .end)
    let rowView = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
    let collapsed =
      row.originSessionId != nil && !disclosure.isExpanded(SessionOrigin.disclosureKey(row.id))
    let bubble = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: .init(
        horizontal: Theme.Spacing.bubbleHorizontal(hasHinge: hasHinge),
        vertical: Theme.Spacing.bubbleVertical))
    bubble.backdrop = ThemeBackdrop(
      .card(tint: .userBubble), in: context, radius: Theme.Radius.bubble)
    bubble.fade(row.awaitingAgentSince == nil ? 1 : 0.7)
    if let origin = row.originSessionId, collapsed {
      bubble.append(
        CollapsedSessionMessage(sessionID: origin, preview: SessionOrigin.preview(row.text)) {
          disclosure.choose(true, for: SessionOrigin.disclosureKey(row.id))
        }.makeView(in: context))
    } else {
      fill(bubble, in: context, disclosure: disclosure)
    }
    let aligned = AlignedMessageBubble(content: bubble)
    aligned.minimumLeading =
      hasHinge ? 0 : TranscriptTableTextMetrics.bubbleLead(context.layoutWidth)
    aligned.maximumWidth = hasHinge ? .infinity : Theme.userMessageWidth
    rowView.append(aligned, share: 1)
    if decoration.showsAvatar, let author = row.author {
      rowView.append(AuthorAvatar(name: author).makeView(in: context), fixed: 24)
    }
    stack.append(rowView)
    if let outcome = row.startupDelivery {
      stack.append(StartupDeliveryLabel(outcome: outcome, rowID: row.id).makeView(in: context))
    }
    if row.interrupted { stack.append(InterruptedLabel(rowID: row.id).makeView(in: context)) }
    guard !collapsed else { return stack }
    let footer = MessageActionRow(
      row: row, actions: context.conversationActions, timestamp: decoration.timestamp, focus: focus
    ).makeView(in: context)
    return adding(footer, below: stack, spacing: Theme.Spacing.extraSmall)
  }

  private func fill(
    _ bubble: NativeStack, in context: NativeViewContext, disclosure: RowDisclosure
  ) {
    if let origin = row.originSessionId {
      bubble.append(
        SessionOriginHeader(sessionID: origin) {
          disclosure.choose(false, for: SessionOrigin.disclosureKey(row.id))
        }.makeView(in: context))
    }
    if !row.attachments.isEmpty {
      bubble.append(AttachmentStrip(attachments: row.attachments).makeView(in: context))
    }
    if let reply = QuestionReplyMarkdown.text(row.questionReplies) {
      bubble.append(QuestionReplyBody(source: reply).makeView(in: context))
    } else if !row.text.isEmpty {
      bubble.append(
        UserPromptBody(
          text: row.text, references: decoration.promptReferences,
          showsDesignRequest: row.originSessionId == nil,
          tintsCommand: row.originSessionId == nil && row.attachments.isEmpty
        ).makeView(in: context))
    }
    if let activity = row.activity {
      bubble.append(
        UnsupportedContentView(activity: activity, rowID: row.id).makeView(in: context))
    }
  }

  // The Mac table reserves a gap for hover actions. Keep the entire hit target inside the row.
  private func adding(_ footer: NativeView, below body: NativeStack, spacing: CGFloat) -> NativeView
  {
    guard rowSpacing > 0 else {
      body.append(footer)
      return body
    }
    let column = NativeStack(.vertical, views: [body])
    column.append(footer, fixed: max(Theme.Control.target, spacing + rowSpacing))
    return column
  }

  private func assistantMessage(in context: NativeViewContext, focus: NativeValue<Bool>)
    -> NativeView
  {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
    if row.text.isEmpty && row.isStreaming {
      stack.append(RespondingLabel(preparing: true).makeView(in: context))
    } else {
      let output = context.setting(
        \.markdownOutputRendering, context.transcriptAppearance.outputRendering)
      stack.append(
        MessageMarkdown(
          text: row.text, isStreaming: row.isStreaming, linkedText: decoration.linkedText
        ).makeView(in: output).named("message-text-\(row.id)"))
    }
    if !row.attachments.isEmpty {
      stack.append(AttachmentStrip(attachments: row.attachments).makeView(in: context))
    }
    if let activity = row.activity {
      stack.append(UnsupportedContentView(activity: activity, rowID: row.id).makeView(in: context))
    }
    if row.interrupted { stack.append(InterruptedLabel(rowID: row.id).makeView(in: context)) }
    if !row.isStreaming || !row.text.isEmpty {
      let footer = AssistantMessageFooter(
        row: row, decoration: decoration, actions: context.conversationActions, focus: focus
      ).makeView(in: context)
      return adding(footer, below: stack, spacing: Theme.Spacing.small)
    }
    return stack
  }
}

private final class AlignedMessageBubble: NativeSlot {
  var minimumLeading: CGFloat = 0
  var maximumWidth: CGFloat = .infinity

  private func fit(_ width: CGFloat) -> CGSize {
    content?.contentSizeThatFits(width: max(0, min(maximumWidth, width - minimumLeading))) ?? .zero
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = fit(limit.width ?? .infinity)
    return CGSize(width: limit.width ?? size.width, height: size.height)
  }

  override func arrange(in rect: CGRect) {
    let size = fit(rect.width)
    content?.place(
      in: CGRect(
        x: isLayoutRightToLeft ? rect.minX : rect.maxX - size.width, y: rect.minY,
        width: size.width, height: size.height))
  }
}

nonisolated enum MessageTimestamp {
  static func format(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    if calendar.isDate(date, inSameDayAs: now) {
      return date.formatted(date: .omitted, time: .shortened)
    }
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    let day = date.formatted(.dateTime.month(.abbreviated).day())
    let time = date.formatted(date: .omitted, time: .shortened)
    let year = sameYear ? "" : ", \(calendar.component(.year, from: date))"
    return "\(day), \(time)\(year)"
  }
}

/// Initials in a hashed color, for shared sessions and viewers. The initials are 11 pt bold, the
/// iOS minimum; every color keeps white text above 5:1.
struct AuthorAvatar {
  let name: String
  /// Initials to show instead of ones derived from `name`.
  var initials: String?
  var size: CGFloat = 24
  /// A viewer who has gone idle: grey instead of their color.
  var isIdle = false

  /// Darker than the system colors, which hold white text at 2.2:1 to 4.1:1.
  static let palette: [UInt32] = [
    0x2563C9, 0x7C3AED, 0xB8236A, 0xA8470F, 0x0F766E, 0x4F46E5, 0x2E7D32,
  ]
  static let idle: UInt32 = 0x5F6368

  func makeView(in context: NativeViewContext) -> NativeView {
    let letters =
      initials.map { $0.isEmpty ? "?" : String($0.prefix(2)).uppercased() } ?? Self.initials(name)
    let label = contentLabel(
      letters, font: .systemFont(ofSize: 11, weight: .bold), color: .white, lines: 1)
    let circle = NativeStack(.vertical, alignment: .center)
    circle.appendSpace()
    circle.append(label)
    circle.appendSpace()
    let color = NativeColor(hex: isIdle ? Self.idle : Self.color(for: name))
    circle.setSurface(background: color, cornerRadius: size / 2, continuous: false)
    circle.explain(name)
    label.describeContent(isIdle ? "\(name), idle" : name)
    return SizedContent(circle, width: size, height: size)
  }

  static func initials(_ text: String) -> String {
    let letters = text.split(whereSeparator: { " ._@".contains($0) }).prefix(2)
      .compactMap(\.first).map(String.init).joined().uppercased()
    return letters.isEmpty ? "?" : letters
  }

  /// A stable color for a name.
  static func color(for name: String) -> UInt32 {
    let hash = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    return palette[hash % palette.count]
  }
}

/// A message's "Interrupted" line, as the turn's other status lines draw.
struct InterruptedLabel {
  let rowID: String
  static let title: LocalizedStringResource = "Interrupted"
  static let symbol = "stop.circle"
  var identifier: String { "message-interrupted-\(rowID)" }

  func makeView(in context: NativeViewContext) -> NativeView {
    if let view = MessageAccessoryHost.view(.interrupted, rowID: rowID, in: context) { return view }
    return TurnStatusRow.make(
      glyph: contentIcon(Self.symbol),
      label: contentLabel(
        String(localized: Self.title),
        font: context.font(.callout), color: .secondaryText)
    ).named(identifier)
  }
}

/// A content part this client cannot render: one quiet line in the message's flow, with its
/// safe display text behind a disclosure when there is any.
struct UnsupportedContentView {
  let activity: Activity
  let rowID: String
  func makeView(in context: NativeViewContext) -> NativeView {
    if let view = MessageAccessoryHost.view(.unsupported(activity), rowID: rowID, in: context) {
      return view
    }
    let key = "unsupported-\(rowID)-\(activity.title)"
    let disclosure = RowDisclosure(context)
    return ObservedContent {
      let expanded = disclosure.isExpanded(key)
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
      let button = ContentAction(
        Self.title(activity.title),
        symbol: hasDetails ? (expanded ? "chevron.down" : "chevron.right") : "eye.slash",
        in: context
      ) {
        disclosure.choose(!expanded, for: key)
      }
      button.isEnabled = hasDetails
      stack.append(button.named("unsupported-content-\(rowID)"))
      if expanded {
        stack.append(
          DetailSectionsView(sections: activity.details, rowID: rowID).makeView(in: context))
      }
      return stack
    }
  }

  private var hasDetails: Bool { !activity.details.isEmpty }

  /// The core's generic title ("Message content") says nothing; say what happened instead.
  static func title(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Message content") == .orderedSame {
      return "Content this app can\u{2019}t show"
    }
    return "\(trimmed) \u{00B7} not shown in this app"
  }
}

/// A simple wrapping layout for chips.
class FlowLayout: NativeLayoutView {
  let spacing: CGFloat

  init(spacing: CGFloat = 6, views: [NativeView] = []) {
    self.spacing = spacing
    super.init(frame: .zero)
    for view in views { addSubview(view) }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  struct Cursor {
    let width: CGFloat
    let spacing: CGFloat
    private var cursorX: CGFloat = 0
    private var cursorY: CGFloat = 0
    private var lineHeight: CGFloat = 0
    private var usedWidth: CGFloat = 0
    var size: CGSize { CGSize(width: usedWidth, height: cursorY + lineHeight) }

    init(width: CGFloat, spacing: CGFloat) {
      self.width = width
      self.spacing = spacing
    }

    mutating func place(_ item: CGSize) -> CGPoint {
      if cursorX > 0, cursorX + item.width > width {
        cursorX = 0
        cursorY += lineHeight + spacing
        lineHeight = 0
      }
      let origin = CGPoint(x: cursorX, y: cursorY)
      usedWidth = max(usedWidth, cursorX + item.width)
      cursorX += item.width + spacing
      lineHeight = max(lineHeight, item.height)
      return origin
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    compute(width: limit.width, placing: nil)
  }

  override func arrange(in rect: CGRect) {
    _ = compute(width: rect.width, placing: rect)
  }

  private func compute(width: CGFloat?, placing rect: CGRect?) -> CGSize {
    var cursor = Cursor(width: width ?? .infinity, spacing: spacing)
    for view in subviews where !view.isHidden {
      let size = view.contentSizeThatFits(width: width)
      let origin = cursor.place(size)
      if let rect {
        let leading = isLayoutRightToLeft ? rect.maxX - origin.x - size.width : rect.minX + origin.x
        view.place(
          in: CGRect(x: leading, y: rect.minY + origin.y, width: size.width, height: size.height))
      }
    }
    return cursor.size
  }
}

// MARK: - UserPromptViews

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
    if let view = MessageAccessoryHost.view(
      .promptToggle(title: title, collapses: collapses), in: context, onToggle: toggle
    ) {
      return view
    }
    let button = ContentAction(title, in: context, action: toggle)
    if !collapses { button.identify("user-prompt-show-more") }
    return button
  }
}

struct AttachedPathChips {
  let mentions: [UserPrompt.Mention]

  func makeView(in context: NativeViewContext) -> NativeView {
    if let view = MessageAccessoryHost.view(.mentions(mentions), in: context) { return view }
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

// MARK: - PromptCommand

/// A sent prompt's leading command or skill, tinted as the web's bubble tints it: the
/// composer's rule (``ComposerTokens/command(in:commands:)``) over the session's commands. Not
/// for a message from another session, or one with attachments, which aren't commands.
nonisolated enum PromptCommand {
  /// The link destination that marks the command in a prompt's Markdown; the parser keeps its
  /// text, draws no link and sets ``PromptCommandAttribute``.
  static let destination = "omnigent-command:"

  /// `text`'s leading known command, in characters, where it starts the first line.
  static func range(in text: String, commands: [SlashCommand]) -> Range<Int>? {
    guard !commands.isEmpty, let range = ComposerTokens.command(in: text, commands: commands)
    else { return nil }
    // Spaces before it would make the Markdown an indented block, so only line breaks may.
    return text.prefix(range.lowerBound).allSatisfy(\.isNewline) ? range : nil
  }

  /// `markdown` with its leading command marked for the Markdown renderers; as it is without
  /// one. Each marking is a text of its own, so cached parses and layouts stay apart.
  static func marked(_ markdown: String, commands: [SlashCommand]) -> String {
    guard let range = range(in: markdown, commands: commands) else { return markdown }
    let start = markdown.index(markdown.startIndex, offsetBy: range.lowerBound)
    let end = markdown.index(start, offsetBy: range.count)
    return "\(markdown[..<start])[\(markdown[start..<end])](\(destination))\(markdown[end...])"
  }

  /// `text` with each marked run in `color`.
  static func tinted(_ text: AttributedString, color: NativeColor) -> AttributedString {
    guard text.runs[PromptCommandAttribute.self].contains(where: { $0.0 == true }) else {
      return text
    }
    var tinted = text
    for (marked, range) in text.runs[PromptCommandAttribute.self] where marked == true {
      tinted[range].foregroundColor = color
    }
    return tinted
  }
}

/// Marks a sent prompt's leading command in parsed Markdown (``PromptCommand``).
nonisolated enum PromptCommandAttribute: AttributedStringKey {
  typealias Value = Bool
  static let name = "omnigent.promptCommand"
}

extension NativeViewContext {
  /// The session's commands and skills, for tinting a sent prompt's leading command.
  var promptCommands: [SlashCommand] {
    get { self[PromptCommandsOption.self] }
    set { self[PromptCommandsOption.self] = newValue }
  }

  private enum PromptCommandsOption: NativeContextKey {
    static let defaultValue: [SlashCommand] = []
  }
}

// MARK: - AttachmentPreviews

/// Reads session images on demand without carrying their bytes in transcript rows.
@MainActor
public final class AttachmentPreviews {
  private let read: @MainActor (String) async throws -> Data
  private let cache = ScopedImageCache.shared
  private let page: ScopedImageCache.Page

  /// Previews over the owning session's authorized attachment reader.
  public init(read: @escaping @MainActor (String) async throws -> Data) {
    self.read = read
    page = cache.retain(["message-attachments", UUID().uuidString])
  }

  isolated deinit { cache.release(page) }

  /// Stop pending reads and release the session's cached bytes when its view goes away.
  public func invalidate() {
    cache.release(page)
    clearPlatformCache()
  }

  #if os(macOS)
    var geometry = BoundedCache<String, TranscriptAttachmentImage.Geometry>(limit: 256)
    private func clearPlatformCache() { geometry.removeAll { _, _ in true } }
  #else
    private func clearPlatformCache() {}
  #endif

  /// The bytes of the attachment `reference` names.
  func data(for reference: String) async throws -> Data {
    try await cache.image(reference, on: page) { [read] in try await read(reference) }
  }
}

nonisolated extension Attachment {
  /// The session file or message-image reference a preview can read.
  var previewableImage: String? {
    guard kind == .image else { return nil }
    return reference
  }
}

extension NativeViewContext {
  /// Reads uploaded message images; `nil` shows every attachment as a chip.
  public var attachmentPreviews: AttachmentPreviews? {
    get { self[AttachmentPreviewsOption.self] }
    set { self[AttachmentPreviewsOption.self] = newValue }
  }

  private enum AttachmentPreviewsOption: NativeContextKey {
    static let defaultValue: AttachmentPreviews? = nil
  }
}

struct AttachmentStrip {
  let attachments: [Attachment]

  func makeView(in context: NativeViewContext) -> NativeView {
    if let view = MessageAccessoryHost.view(.attachments(attachments), in: context) { return view }
    let flow = FlowLayout(spacing: Theme.Spacing.small)
    for attachment in attachments {
      let chip = AttachmentChip(
        attachment: attachment, open: context.conversationActions.openAttachment)
      if let previews = context.attachmentPreviews, let reference = attachment.previewableImage {
        let image = LoadedImageView(
          id: reference, alt: attachment.title, suggestedName: attachment.title
        ) {
          try await previews.data(for: reference)
        } unavailable: { reason in
          let view = chip.makeView(in: context)
          view.explain(reason)
          return view
        }
        flow.addSubview(image.makeView(in: context))
      } else {
        flow.addSubview(chip.makeView(in: context))
      }
    }
    return flow
  }
}

private struct AttachmentChip {
  let attachment: Attachment
  let open: (@MainActor (Attachment) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let button = ContentAction(attachment.title, symbol: attachment.cardSymbol, in: context) {
      open?(attachment)
    }
    button.isEnabled = canOpen
    button.describeContent(attachment.cardLabel)
    button.explain(canOpen ? "Opens a preview" : attachment.reference ?? attachment.title)
    button.identify("attachment-\(attachment.id)")
    let stack = NativeStack(
      .vertical, insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      alignment: .start)
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    stack.append(button)
    stack.append(
      contentLabel(
        attachment.cardSubtitle, font: context.font(.caption2), color: .secondaryText, lines: 1))
    guard let reference = attachment.copyableReference else { return stack }
    return ContentMenuHost(stack) { _ in
      [.action(.init(title: "Copy Reference", symbol: "doc.on.doc") { Pasteboard.copy(reference) })]
    }
  }

  private var canOpen: Bool { open != nil && attachment.copyableReference != nil }
}

nonisolated extension Attachment {
  var cardLabel: String { "\(kind.rawValue.capitalized) attachment, \(title)" }
  var copyableReference: String? { isEmbedded ? nil : reference }

  var cardSubtitle: String {
    if isEmbedded { return "Embedded preview unavailable" }
    return mimeType ?? kind.rawValue.capitalized
  }

  var cardSymbol: String {
    switch kind {
    case .image: "photo"
    case .file: "doc"
    case .audio: "waveform"
    case .video: "film"
    }
  }
}

// MARK: - QuestionReplyViews

struct QuestionReplyBody {
  let source: String
  func makeView(in context: NativeViewContext) -> NativeView {
    MessageMarkdown(text: source, fillsWidth: false).makeView(in: context).named("question-reply")
  }
}

struct QuestionReplyQuoteLine {
  let line: String
  func makeView(in context: NativeViewContext) -> NativeView {
    contentLabel(
      line, font: .systemFont(ofSize: context.typeRamp.questionQuote), color: .secondaryText,
      selectable: true
    ).named("question-reply-quote")
  }
}

// MARK: - ReasoningRowView

/// What a reasoning row shows, in both transcript styles.
nonisolated enum ReasoningText {
  /// The thought's text, when it has any to show.
  static func text(_ activity: Activity) -> String? {
    guard let text = activity.detail("summary"),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return text
  }

  /// The first prose line a settled thought previews, which the core puts in its summary;
  /// `nil` while it streams or when no line has prose.
  static func preview(_ activity: Activity, isStreaming: Bool) -> String? {
    guard !isStreaming, text(activity) != nil, !activity.summary.isEmpty else { return nil }
    return activity.summary
  }
}

/// Reasoning opens while it streams and folds when it settles, unless the reader chose. A
/// settled thought previews its first line ("Thinking: …"), else the header names how long it
/// thought when this view saw it stream; one with nothing to show does not open. As the web's.
struct ReasoningRowView {
  let row: Row
  let activity: Activity
  // No choice follows the stream: open while streaming. A new stream clears the reader's choice.
  static func title(isStreaming: Bool, duration: TimeInterval?) -> String {
    if isStreaming { return "Thinking\u{2026}" }
    guard let duration else { return "Thought for a few seconds" }
    return "Thought for \(duration.formatted(.number.precision(.fractionLength(1)))) seconds"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    TranscriptInlineStep(.thought(row), in: context)
  }
}

/// Bridges macOS table message accessories without repeating platform guards at each call site.
@MainActor
enum MessageAccessoryHost {
  enum Kind {
    case startupDelivery(StartupDelivery), interrupted, unsupported(Activity)
    case promptToggle(title: String, collapses: Bool), mentions([UserPrompt.Mention])
    case attachments([Attachment])
  }

  static func view(
    _ kind: Kind, rowID: String = "", in context: NativeViewContext,
    onToggle: (@MainActor () -> Void)? = nil
  ) -> NativeView? {
    #if os(macOS)
      switch kind {
      case .startupDelivery(let outcome):
        MacMessageAccessory(.startupDelivery(outcome), rowID: rowID, in: context)
      case .interrupted: MacMessageAccessory(.interrupted, rowID: rowID, in: context)
      case .unsupported(let activity):
        MacMessageAccessory(.unsupported(activity), rowID: rowID, in: context)
      case .promptToggle(let title, let collapses):
        MacMessageAccessory(
          .promptToggle(title: title, collapses: collapses), in: context, onToggle: onToggle)
      case .mentions(let mentions): MacMessageAccessory(.mentions(mentions), in: context)
      case .attachments(let attachments): MacMessageAccessory(.attachments(attachments), in: context)
      }
    #else
      nil
    #endif
  }
}
