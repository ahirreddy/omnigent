import CoreGraphics
public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  private enum ConversationActionsOption: NativeContextKey {
    static let defaultValue = ConversationActions()
  }
  private enum LayoutWidthOption: NativeContextKey { static let defaultValue = LayoutWidth.regular }
  private enum PromptCommandsOption: NativeContextKey {
    static let defaultValue: [SlashCommand] = []
  }
  private enum AttachmentPreviewsOption: NativeContextKey {
    static let defaultValue: AttachmentPreviews? = nil
  }
  var conversationActions: ConversationActions {
    get { self[ConversationActionsOption.self] }
    set { self[ConversationActionsOption.self] = newValue }
  }
  /// The width class the components lay out for.
  public var layoutWidth: LayoutWidth {
    get { self[LayoutWidthOption.self] }
    set { self[LayoutWidthOption.self] = newValue }
  }
  var promptCommands: [SlashCommand] {
    get { self[PromptCommandsOption.self] }
    set { self[PromptCommandsOption.self] = newValue }
  }
  /// Reads uploaded message images; `nil` shows every attachment as a chip.
  public var attachmentPreviews: AttachmentPreviews? {
    get { self[AttachmentPreviewsOption.self] }
    set { self[AttachmentPreviewsOption.self] = newValue }
  }
}

nonisolated struct MessageDecoration: Hashable, Sendable {
  var timestamp: Date?
  var showsActions = false
  var showsAvatar = false
  var workedFor: TimeInterval?
  var linkedText: LinkedChatText?
  var promptReferences: ChatPullRequestReferences?
  var promptState: PromptRunState?
}

struct MessageRowView: Equatable {
  let row: Row
  let decoration: MessageDecoration
  var rowSpacing: CGFloat = 0
  func makeView(in context: NativeViewContext) -> NativeView {
    let host = MessageActionsHost(
      row: row, pinned: decoration.showsActions,
      showsOnTouch: decoration.showsActions || row.awaitingAgentSince != nil, in: context
    ) { values, focus in
      switch row.role {
      case .user:
        let disclosure = RowDisclosure(values)
        return ObservedContent { userMessage(in: values, focus: focus, disclosure: disclosure) }
      case .assistant, .tool: return assistantMessage(in: values, focus: focus)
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
    let promptStroke = decoration.promptState.map {
      $0.color.opacity(context.colorScheme == .dark ? 0.6 : 0.5)
    }
    bubble.backdrop = ThemeBackdrop(
      .card(tint: .userBubble, stroke: promptStroke), in: context, radius: Theme.Radius.bubble)
    bubble.fade(row.awaitingAgentSince == nil ? 1 : 0.9)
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
    if row.awaitingAgentSince == nil, row.startupDelivery == nil, !row.interrupted,
      let state = decoration.promptState
    {
      stack.append(PromptRunStateLabel(state: state, rowID: row.id).makeView(in: context))
    }
    guard !collapsed else { return stack }
    let footer = MessageActionRow(
      row: row, actions: context.conversationActions, timestamp: decoration.timestamp,
      promptState: decoration.promptState, focus: focus
    ).makeView(in: context)
    return adding(footer, below: stack, spacing: Theme.Spacing.extraSmall)
  }
  private func fill(_ bubble: NativeStack, in context: NativeViewContext, disclosure: RowDisclosure)
  {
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
      bubble.append(
        MessageMarkdown(text: reply, fillsWidth: false).makeView(in: context).named(
          "question-reply"))
    } else if !row.text.isEmpty {
      bubble.append(
        UserPromptBody(
          text: row.text, references: decoration.promptReferences,
          showsDesignRequest: row.originSessionId == nil,
          tintsCommand: row.originSessionId == nil && row.attachments.isEmpty
        ).makeView(in: context))
    }
    if let activity = row.activity {
      bubble.append(UnsupportedContentView(activity: activity, rowID: row.id).makeView(in: context))
    }
  }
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
      let footer: NativeView
      if row.isStreaming {
        footer = RespondingLabel().makeView(in: context)
      } else {
        let line = NativeStack(.horizontal, alignment: .center)
        if let workedFor = decoration.workedFor {
          let label = contentLabel(
            TurnElapsed.worked(workedFor), font: context.font(.caption1), color: .secondaryText)
          label.explain(
            decoration.timestamp.map { "Finished \(MessageTimestamp.format($0, now: Date()))" })
          line.append(label.named("worked-for"))
        }
        line.appendSpace()
        line.append(
          MessageActionRow(
            row: row, actions: context.conversationActions, timestamp: decoration.timestamp,
            focus: focus
          ).makeView(in: context))
        footer = line
      }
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

struct AuthorAvatar {
  let name: String
  var initials: String?
  var size: CGFloat = 24
  var isIdle = false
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
    let letters = text.split(whereSeparator: { " ._@".contains($0) }).prefix(2).compactMap(\.first)
      .map(String.init).joined().uppercased()
    return letters.isEmpty ? "?" : letters
  }
  static func color(for name: String) -> UInt32 {
    let hash = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    return palette[hash % palette.count]
  }
}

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
        String(localized: Self.title), font: context.font(.callout), color: .secondaryText)
    ).named(identifier)
  }
}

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
      ) { disclosure.choose(!expanded, for: key) }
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
  static func title(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.caseInsensitiveCompare("Message content") == .orderedSame {
      return "Content this app can\u{2019}t show"
    }
    return "\(trimmed) \u{00B7} not shown in this app"
  }
}

class FlowLayout: NativeLayoutView {
  let spacing: CGFloat
  init(spacing: CGFloat = 6, views: [NativeView] = []) {
    self.spacing = spacing
    super.init(frame: .zero)
    addSubviews(views)
  }
  required init?(coder: NSCoder) { nil }
  struct Cursor {
    let width: CGFloat
    let spacing: CGFloat
    private var cursorX: CGFloat = 0
    private var cursorY: CGFloat = 0
    private var lineHeight: CGFloat = 0
    private var usedWidth: CGFloat = 0
    var size: CGSize { CGSize(width: usedWidth, height: cursorY + lineHeight) }
    init(width: CGFloat, spacing: CGFloat) { (self.width, self.spacing) = (width, spacing) }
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
  override func arrange(in rect: CGRect) { _ = compute(width: rect.width, placing: rect) }
  private func compute(width: CGFloat?, placing rect: CGRect?) -> CGSize {
    let limit = width ?? .infinity
    var rows: [(top: CGFloat, height: CGFloat, items: [(view: NativeView, x: CGFloat, size: CGSize)])] = []
    var (cursorX, cursorY, lineHeight, usedWidth) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
    var current: [(view: NativeView, x: CGFloat, size: CGSize)] = []
    for view in subviews where !view.isHidden {
      let size = view.contentSizeThatFits(width: width)
      if cursorX > 0, cursorX + size.width > limit {
        rows.append((cursorY, lineHeight, current))
        cursorY += lineHeight + spacing
        (cursorX, lineHeight) = (0, 0)
        current.removeAll(keepingCapacity: true)
      }
      current.append((view, cursorX, size))
      usedWidth = max(usedWidth, cursorX + size.width)
      cursorX += size.width + spacing
      lineHeight = max(lineHeight, size.height)
    }
    if !current.isEmpty { rows.append((cursorY, lineHeight, current)) }
    if let rect {
      for row in rows {
        for item in row.items {
          let leading =
            isLayoutRightToLeft ? rect.maxX - item.x - item.size.width : rect.minX + item.x
          let y = rect.minY + row.top + floor((row.height - item.size.height) / 2)
          item.view.place(
            in: CGRect(x: leading, y: y, width: item.size.width, height: item.size.height))
        }
      }
    }
    return CGSize(width: usedWidth, height: cursorY + lineHeight)
  }
}

struct PromptRunStateLabel {
  let state: PromptRunState
  let rowID: String
  func makeView(in context: NativeViewContext) -> NativeView {
    let tint = state.color.resolve(in: context)
    let title = state.title(locale: context.locale)
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    line.append(contentIcon(state.symbol, size: 11, color: tint))
    line.append(
      contentLabel(title, font: context.font(.caption1, weight: .medium), color: tint, lines: 1))
    line.configureAccessibility(id: "prompt-state-\(rowID)", label: title, role: .staticText, isElement: true)
    return line
  }
}

nonisolated enum UserPrompt {
  static let collapseThreshold = 12_000
  struct Mention: Hashable, Sendable {
    let path: String
    let isFolder: Bool
    var symbol: String { isFolder ? "folder" : "doc" }
  }
  static func attachedPathLabel(_ mentions: [Mention]) -> LocalizedStringResource {
    "Attached \(mentions.map(\.path).joined(separator: ", "))"
  }
  static func parse(_ text: String) -> (text: String, mentions: [Mention]) {
    guard text.contains("[Attached") else { return (text, []) }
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
  static func collapsed(_ text: String) -> String? {
    guard text.count > collapseThreshold else { return nil }
    return String(text.prefix(collapseThreshold))
  }
  static func expandTitle(_ text: String) -> String {
    "Show full prompt (\(text.count.formatted()) chars)"
  }
  private static func isAbsolute(_ path: String) -> Bool {
    path.hasPrefix("/") || path.hasPrefix("\\\\") || path.wholeMatch(of: /[A-Za-z]:[\\\/].*/) != nil
  }
}

struct UserPromptBody {
  let text: String
  var references: ChatPullRequestReferences?
  var showsDesignRequest = true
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
          ) { [weak container] in if let container { show(!expanded, in: container) } }.makeView(
            in: context))
      }
      container.content = stack
    }
    show(false, in: slot)
    return slot
  }
}

extension UserPrompt { static let collapseTitle = "Collapse prompt" }
struct UserPromptToggle {
  let title: String
  let collapses: Bool
  let toggle: @MainActor () -> Void
  func makeView(in context: NativeViewContext) -> NativeView {
    if let view = MessageAccessoryHost.view(
      .promptToggle(title: title, collapses: collapses), in: context, onToggle: toggle)
    {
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

nonisolated enum PromptCommand {
  static let destination = "omnigent-command:"
  static func range(in text: String, commands: [SlashCommand]) -> Range<Int>? {
    guard !commands.isEmpty, let range = ComposerTokens.command(in: text, commands: commands) else {
      return nil
    }
    return text.prefix(range.lowerBound).allSatisfy(\.isNewline) ? range : nil
  }
  static func marked(_ markdown: String, commands: [SlashCommand]) -> String {
    guard let range = range(in: markdown, commands: commands) else { return markdown }
    let start = markdown.index(markdown.startIndex, offsetBy: range.lowerBound)
    let end = markdown.index(start, offsetBy: range.count)
    return "\(markdown[..<start])[\(markdown[start..<end])](\(destination))\(markdown[end...])"
  }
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

nonisolated enum PromptCommandAttribute: AttributedStringKey {
  typealias Value = Bool
  static let name = "omnigent.promptCommand"
}

/// Reads session images on demand without carrying their bytes in transcript rows.
@MainActor public final class AttachmentPreviews {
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

  func data(for reference: String) async throws -> Data {
    try await cache.image(reference, on: page) { [read] in try await read(reference) }
  }
}

nonisolated extension Attachment {
  var previewableImage: String? { kind == .image ? reference : nil }
}

struct AttachmentStrip {
  let attachments: [Attachment]
  func makeView(in context: NativeViewContext) -> NativeView {
    if let view = MessageAccessoryHost.view(.attachments(attachments), in: context) { return view }
    let flow = FlowLayout(spacing: Theme.Spacing.small)
    let open = context.conversationActions.openAttachment
    for attachment in attachments {
      func chip() -> NativeView {
        let canOpen = open != nil && attachment.copyableReference != nil
        let button = ContentAction(attachment.title, symbol: attachment.cardSymbol, in: context) {
          open?(attachment)
        }
        button.isEnabled = canOpen
        button.describeContent(attachment.cardLabel)
        button.explain(canOpen ? "Opens a preview" : attachment.reference ?? attachment.title)
        button.identify("attachment-\(attachment.id)")
        let stack = NativeStack(
          .vertical, insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
          alignment: .start,
          views: [
            button,
            contentLabel(
              attachment.cardSubtitle, font: context.font(.caption2), color: .secondaryText,
              lines: 1),
          ])
        stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
        guard let reference = attachment.copyableReference else { return stack }
        return ContentMenuHost(stack) { _ in
          [
            .action(
              .init(title: "Copy Reference", symbol: "doc.on.doc") { Pasteboard.copy(reference) })
          ]
        }
      }
      if let previews = context.attachmentPreviews, let reference = attachment.previewableImage {
        flow.addSubview(
          LoadedImageView(id: reference, alt: attachment.title, suggestedName: attachment.title) {
            try await previews.data(for: reference)
          } unavailable: { reason in
            let view = chip()
            view.explain(reason)
            return view
          }.makeView(in: context))
      } else {
        flow.addSubview(chip())
      }
    }
    return flow
  }
}

nonisolated extension Attachment {
  var cardLabel: String { "\(kind.rawValue.capitalized) attachment, \(title)" }
  var copyableReference: String? { isEmbedded ? nil : reference }
  var cardSubtitle: String {
    isEmbedded ? "Embedded preview unavailable" : (mimeType ?? kind.rawValue.capitalized)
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

nonisolated enum ReasoningText {
  static func text(_ activity: Activity) -> String? {
    guard let text = activity.detail("summary"),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return text
  }
  static func preview(_ activity: Activity, isStreaming: Bool) -> String? {
    guard !isStreaming, text(activity) != nil, !activity.summary.isEmpty else { return nil }
    return activity.summary
  }
}

struct ReasoningRowView {
  let row: Row
  let activity: Activity
  static func title(isStreaming: Bool, duration: TimeInterval?) -> String {
    if isStreaming { return "Thinking\u{2026}" }
    guard let duration else { return "Thought for a few seconds" }
    return "Thought for \(duration.formatted(.number.precision(.fractionLength(1)))) seconds"
  }
  func makeView(in context: NativeViewContext) -> NativeView {
    TranscriptInlineStep(.thought(row), in: context)
  }
}

@MainActor enum MessageAccessoryHost {
  static func view(
    _ accessory: TranscriptTableAccessory, rowID: String = "", in context: NativeViewContext,
    onToggle: (@MainActor () -> Void)? = nil
  ) -> NativeView? {
    #if os(macOS)
      MacMessageAccessory(accessory, rowID: rowID, in: context, onToggle: onToggle)
    #else
      nil
    #endif
  }
}

nonisolated struct DesignRequest: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case element
    case drawing
  }
  var kind: Kind
  var request: String
  var element: String?
  var component: String?
  var elementText: String?
  var ariaLabel: String?
  var role: String?
  var page: String?
  var noScreenshot = false
  static let noScreenshotNote = "Sent without a screenshot (it couldn't be taken)."
  private static let opening = "\n\n---\n[Design Mode \u{2014} "
  private static let closing = "\n---"
  private static let elementHeader = "modify this element in the browser preview"
  private static let drawingHeader = "marked-up screenshot of the browser preview"
  static func parse(_ text: String) -> Self? {
    let message = text.trimmingSuffix(while: \.isWhitespace)
    guard message.hasSuffix(closing), let start = message.range(of: opening, options: .backwards)
    else { return nil }
    let blockEnd = message.index(message.endIndex, offsetBy: -closing.count)
    guard start.upperBound <= blockEnd else { return nil }
    let block = message[start.upperBound..<blockEnd]
    guard let headerEnd = block.range(of: "]\n") else { return nil }
    let header = block[..<headerEnd.lowerBound]
    let lines = block[headerEnd.upperBound...].split(
      separator: "\n", omittingEmptySubsequences: false)
    let request = message[..<start.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    switch header {
    case elementHeader: return elementRequest(request, Fields(lines: lines))
    case drawingHeader: return drawingRequest(request, Fields(lines: lines))
    default: return nil
    }
  }
  var subject: String {
    guard kind == .element else { return page.map { "Drawing on \($0)" } ?? "Drawing" }
    var parts = [component.map { "<\($0)>" }, element ?? "element"].compactMap(\.self)
    if let elementText { parts.append("\"\(elementText)\"") }
    if let ariaLabel, ariaLabel != elementText { parts.append("aria-label \"\(ariaLabel)\"") }
    if let role { parts.append("role \(role)") }
    if let page { parts.append("on \(page)") }
    return parts.joined(separator: " ")
  }
  func clipped(to limit: Int) -> Self {
    var clipped = self
    clipped.request = String(request.prefix(limit))
    let left = max(limit - clipped.request.count, 0)
    guard let elementText, elementText.count > left else { return clipped }
    clipped.elementText = String(elementText.prefix(max(left - 1, 0))) + "\u{2026}"
    if ariaLabel == elementText { clipped.ariaLabel = nil }
    return clipped
  }

  private struct Fields {
    let lines: [Substring]
    subscript(_ name: String) -> String? {
      let prefix = "\(name): "
      return lines.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }
  }
  private static func elementRequest(_ request: String, _ fields: Fields) -> Self? {
    guard let selector = fields["CSS selector"], let name = fields["Element"] else { return nil }
    let bare = name == "<element>" ? "" : name.replacing(/^<|>$/, with: "")
    let tag = bare.wholeMatch(of: /[a-z][a-z0-9-]*/) != nil ? bare : ""
    let element = !selector.isEmpty && !selector.hasPrefix(tag) ? tag + selector : selector
    var parsed = Self(kind: .element, request: request)
    parsed.element = (element.isEmpty ? tag : element).nonEmpty
    parsed.component = tag.isEmpty ? bare.nonEmpty : nil
    parsed.elementText = unquoted(fields["Text"])
    parsed.ariaLabel = unquoted(fields["Aria-label"])
    parsed.role = fields["Role"]?.nonEmpty
    parsed.page = shownPage(fields["Page"])
    parsed.noScreenshot = fields["Screenshot"]?.hasPrefix("none") ?? false
    return parsed
  }
  private static func drawingRequest(_ request: String, _ fields: Fields) -> Self? {
    guard let page = fields["Page"] else { return nil }
    var parsed = Self(kind: .drawing, request: request)
    parsed.page = shownPage(page)
    return parsed
  }
  private static func unquoted(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    guard value.count > 1, value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
    return String(value.dropFirst().dropLast())
  }
  private static func shownPage(_ page: String?) -> String? {
    guard let page, let url = URL(string: page), let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty
    else { return nil }
    return url.port.map { "\(host):\($0)" } ?? host
  }
}

nonisolated extension String {
  fileprivate var nonEmpty: String? { isEmpty ? nil : self }
  func trimmingSuffix(while drops: (Character) -> Bool) -> String {
    var end = endIndex
    while end > startIndex, drops(self[index(before: end)]) { end = index(before: end) }
    return String(self[..<end])
  }
}

struct DesignRequestSubject {
  let request: DesignRequest
  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.tiny)
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
    row.append(
      contentIcon(request.kind == .element ? "cursorarrow.click.2" : "pencil.and.scribble"))
    row.append(
      contentLabel(request.subject, font: context.font(.callout), color: .secondaryText), share: 1)
    stack.append(row)
    if request.noScreenshot {
      stack.append(
        contentLabel(
          DesignRequest.noScreenshotNote, font: context.font(.caption1), color: .secondaryText))
    }
    return stack.named("design-request-subject")
  }
}

/// DOM element metadata captured for a design annotation prompt.
nonisolated public struct DesignPromptElement: Hashable, Sendable {
  /// The tag, lowercase (`p`).
  public var tag: String?
  /// The id with its `#` (`#blurb`).
  public var id: String?
  /// Up to four classes, each with its `.` (`.card.large`).
  public var classes: String?
  /// The element's text.
  public var text: String?
  /// Its `data-testid`.
  public var testID: String?
  /// Its `aria-label`.
  public var ariaLabel: String?
  /// Its `role`.
  public var role: String?
  /// A component name the picker found (`CheckoutButton`).
  public var component: String?

  /// Creates a sanitized design prompt element description.
  public init(
    tag: String? = nil, id: String? = nil, classes: String? = nil, text: String? = nil,
    testID: String? = nil, ariaLabel: String? = nil, role: String? = nil, component: String? = nil
  ) {
    (self.tag, self.id, self.classes, self.text) = (tag, id, classes, text)
    (self.testID, self.ariaLabel, self.role, self.component) = (testID, ariaLabel, role, component)
  }
}

/// Formatting helpers for structured design-tool prompts.
nonisolated public enum DesignToolPrompt {
  static let fieldLimit = 200
  /// Annotate's line when its request goes without the element's screenshot.
  public static let noScreenshotLine = "Screenshot: none attached (it couldn't be taken)"
  /// Draw's words when the note is empty.
  public static let defaultDrawRequest = "Make the changes I marked on the attached screenshot."

  /// Builds an Annotate message containing the user's request and the picked element block.
  public static func annotate(
    element: DesignPromptElement, request: String, screenshotAttached: Bool = true
  ) -> String {
    let text = sanitized(element.text)
    let ariaLabel = sanitized(element.ariaLabel)
    let role = sanitized(element.role)
    let lines = [
      "[Design Mode \u{2014} modify this element in the browser preview]",
      "Element: \(displayName(element))", "CSS selector: \(selector(element))",
      text.isEmpty ? "" : "Text: \"\(text)\"",
      ariaLabel.isEmpty ? "" : "Aria-label: \"\(ariaLabel)\"", role.isEmpty ? "" : "Role: \(role)",
      screenshotAttached ? "" : noScreenshotLine,
    ].filter { !$0.isEmpty }
    return "\(request)\n\n---\n\(lines.joined(separator: "\n"))\n---"
  }

  /// Builds a Draw message containing the note (or default request) and page origin.
  public static func draw(note: String, url: URL?) -> String {
    let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
    let request = trimmed.isEmpty ? defaultDrawRequest : trimmed
    return "\(request)\n\n---\n[Design Mode \u{2014} marked-up screenshot of the browser preview]\n"
      + "Page: \(pageAddress(url))\n"
      + "The attached screenshot shows the page with my marks drawn on it.\n---"
  }

  /// Formats the page's origin only (`https://example.test`, `file: page`, or `(unknown page)`).
  public static func pageAddress(_ url: URL?) -> String {
    guard let url, let scheme = url.scheme?.lowercased() else { return "(unknown page)" }
    guard scheme == "http" || scheme == "https" else { return "\(scheme): page" }
    guard let host = url.host(percentEncoded: true)?.lowercased(), !host.isEmpty else {
      return "(unknown page)"
    }
    let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let defaultPort = scheme == "http" ? 80 : 443
    guard let port = url.port, port != defaultPort else { return "\(scheme)://\(shownHost)" }
    return "\(scheme)://\(shownHost):\(port)"
  }
  static func sanitized(_ value: String?) -> String {
    guard let value else { return "" }
    var scalars = String.UnicodeScalarView()
    var pendingSpace = false
    for scalar in value.unicodeScalars {
      if isSpace(scalar) {
        pendingSpace = !scalars.isEmpty
        continue
      }
      if pendingSpace { scalars.append(" ") }
      pendingSpace = false
      scalars.append(scalar)
    }
    var clamped = String.UnicodeScalarView()
    var units = 0
    for scalar in scalars {
      units += scalar.utf16.count
      guard units <= fieldLimit else { break }
      clamped.append(scalar)
    }
    return String(clamped)
  }
  private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
    let value = scalar.value
    if value <= 0x1F || (0x7F...0x9F).contains(value) || value == 0x2028 || value == 0x2029 {
      return true
    }
    return scalar.properties.isWhitespace || value == 0xFEFF
  }
  private static func displayName(_ element: DesignPromptElement) -> String {
    let component = sanitized(element.component)
    if !component.isEmpty { return "<\(component)>" }
    let tag = sanitized(element.tag)
    return "<\(tag.isEmpty ? "element" : tag)>"
  }
  private static func selector(_ element: DesignPromptElement) -> String {
    let testID = sanitized(element.testID)
    if !testID.isEmpty { return "[data-testid=\"\(testID)\"]" }
    let id = sanitized(element.id)
    if !id.isEmpty { return id }
    return sanitized(element.tag) + sanitized(element.classes)
  }
}
