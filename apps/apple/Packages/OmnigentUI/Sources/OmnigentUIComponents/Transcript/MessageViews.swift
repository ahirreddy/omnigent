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
  private enum ActionsKey: NativeContextKey { static let defaultValue = ConversationActions() }
  private enum WidthKey: NativeContextKey { static let defaultValue = LayoutWidth.regular }
  private enum CommandsKey: NativeContextKey { static let defaultValue: [SlashCommand] = [] }
  var conversationActions: ConversationActions {
    get { self[ActionsKey.self] }
    set { self[ActionsKey.self] = newValue }
  }
  /// Width class the components lay out for.
  public var layoutWidth: LayoutWidth {
    get { self[WidthKey.self] }
    set { self[WidthKey.self] = newValue }
  }
  var promptCommands: [SlashCommand] {
    get { self[CommandsKey.self] }
    set { self[CommandsKey.self] = newValue }
  }
  /// Reads uploaded message images; `nil` shows every attachment as a chip.
  public var attachmentPreviews: AttachmentPreviews? {
    get { self[TypeKey<AttachmentPreviews>.self] }
    set { self[TypeKey<AttachmentPreviews>.self] = newValue }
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
  func makeView(in ctx: TabCtx) -> NativeView {
    let host = MessageActionsHost(
      row: row, pinned: decoration.showsActions,
      showsOnTouch: decoration.showsActions || row.awaitingAgentSince != nil, in: ctx
    ) { vals, focus in
      row.role == .user
        ? ObservedContent { userMessage(in: vals, focus: focus) } as NativeView
        : assistantMessage(in: vals, focus: focus)
    }
    if row.role == .user { host.describeContent(speaker) }
    return host.named("message-\(row.id)")
  }
  private func userMessage(in ctx: TabCtx, focus: NativeValue<Bool>) -> NativeView {
    let (hinge, dec, rowID) = (ctx.hasDeviceHinge, decoration, row.id)
    let (disc, key) = (RowDisclosure(ctx), SessionOrigin.disclosureKey(rowID))
    let collapsed = row.originSessionId != nil && !disc.isExpanded(key)
    let stroke = dec.promptState.map { $0.color.opacity(ctx.colorScheme == .dark ? 0.6 : 0.5) }
    let insets = ContentInsets.edges(Gap.bubbleHorizontal(hasHinge: hinge), Gap.bubbleVertical)
    let bubble = vCol(Gap.small, insets: insets)
      .card(.card(tint: .userBubble, stroke: stroke), radius: Theme.Radius.bubble, in: ctx)
    bubble.fade(row.awaitingAgentSince == nil ? 1 : 0.9)
    if let origin = row.originSessionId, collapsed {
      bubble.append(
        CollapsedSessionMessage(sessionID: origin, preview: SessionOrigin.preview(row.text)) {
          disc.choose(true, for: key)
        }.makeView(in: ctx))
    } else {
      if let origin = row.originSessionId {
        bubble.append(
          SessionOriginHeader(sessionID: origin) { disc.choose(false, for: key) }.makeView(in: ctx))
      }
      let files = row.attachments
      if !files.isEmpty { bubble.append(AttachmentStrip(attachments: files).makeView(in: ctx)) }
      if let reply = QuestionReplyMarkdown.text(row.questionReplies) {
        bubble.append(
          MessageMarkdown(text: reply, fillsWidth: false).makeView(in: ctx).named("question-reply"))
      } else if !row.text.isEmpty {
        bubble.append(
          UserPromptBody(
            text: row.text, references: dec.promptReferences,
            showsDesignRequest: row.originSessionId == nil,
            tintsCommand: row.originSessionId == nil && files.isEmpty
          ).makeView(in: ctx))
      }
      if let act = row.activity {
        bubble.append(UnsupportedContentView(activity: act, rowID: rowID).makeView(in: ctx))
      }
    }
    let aligned = AlignedMessageBubble(content: bubble)
    (aligned.minimumLeading, aligned.maximumWidth) = (
      hinge ? 0 : TranscriptTableTextMetrics.bubbleLead(ctx.layoutWidth),
      hinge ? .infinity : Theme.userMessageWidth
    )
    let rowView = hRow(Gap.small, alignment: .start)
    rowView.append(aligned, share: 1)
    if dec.showsAvatar, let author = row.author {
      rowView.append(AuthorAvatar(name: author).makeView(in: ctx), fixed: 24)
    }
    let deliv = row.startupDelivery.map {
      StartupDeliveryLabel(outcome: $0, rowID: rowID).makeView(in: ctx)
    }
    let stop = row.interrupted ? InterruptedLabel(rowID: rowID).makeView(in: ctx) : nil
    let badge =
      row.awaitingAgentSince == nil && row.startupDelivery == nil && !row.interrupted
      ? dec.promptState.map { PromptRunStateLabel(state: $0, rowID: rowID).makeView(in: ctx) }
      : nil
    let stack = vCol(Gap.extraSmall, alignment: .end, [rowView, deliv, stop, badge])
    guard !collapsed else { return stack }
    let footer = MessageActionRow(
      row: row, actions: ctx.conversationActions, timestamp: dec.timestamp,
      promptState: dec.promptState, focus: focus
    ).makeView(in: ctx)
    return addFooter(footer, to: stack, gap: Gap.extraSmall)
  }
  private func addFooter(_ footer: NativeView, to body: NativeStack, gap: CGFloat) -> NativeView {
    if rowSpacing <= 0 {
      body.append(footer)
      return body
    }
    return vCol(0, [body]).tabWith {
      $0.append(footer, fixed: max(Theme.Control.target, gap + rowSpacing))
    }
  }
  private func assistantMessage(in ctx: TabCtx, focus: NativeValue<Bool>) -> NativeView {
    let (dec, mdCtx) = (
      decoration, ctx.setting(\.markdownOutputRendering, ctx.transcriptAppearance.outputRendering)
    )
    let primary: NativeView =
      row.text.isEmpty && row.isStreaming
      ? RespondingLabel(preparing: true).makeView(in: ctx)
      : MessageMarkdown(text: row.text, isStreaming: row.isStreaming, linkedText: dec.linkedText)
        .makeView(in: mdCtx).named("message-text-\(row.id)")
    let stack = vCol([
      primary,
      row.attachments.isEmpty
        ? nil : AttachmentStrip(attachments: row.attachments).makeView(in: ctx),
      row.activity.map { UnsupportedContentView(activity: $0, rowID: row.id).makeView(in: ctx) },
      row.interrupted ? InterruptedLabel(rowID: row.id).makeView(in: ctx) : nil,
    ])
    guard !row.isStreaming || !row.text.isEmpty else { return stack }
    let footer: NativeView =
      row.isStreaming
      ? RespondingLabel().makeView(in: ctx)
      : hRow(0).tabWith { line in
        if let worked = decoration.workedFor {
          let lbl = ctx.muted(TurnElapsed.worked(worked), style: .caption1)
          lbl.explain(
            decoration.timestamp.map { "Finished \(MessageTimestamp.format($0, now: Date()))" })
          line.append(lbl.named("worked-for"))
        }
        line.appendSpace()
        line.append(
          MessageActionRow(
            row: row, actions: ctx.conversationActions, timestamp: decoration.timestamp,
            focus: focus
          ).makeView(in: ctx))
      }
    return addFooter(footer, to: stack, gap: Gap.small)
  }
}
private final class AlignedMessageBubble: NativeSlot {
  var (minimumLeading, maximumWidth): (CGFloat, CGFloat) = (0, .infinity)
  private func fit(_ width: CGFloat) -> CGSize {
    content?.contentSizeThatFits(width: max(0, min(maximumWidth, width - minimumLeading))) ?? .zero
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = fit(limit.width ?? .infinity)
    return cgSize(limit.width ?? size.width, size.height)
  }
  override func arrange(in rect: CGRect) {
    let size = fit(rect.width)
    content?.place(
      x: isLayoutRightToLeft ? rect.minX : rect.maxX - size.width, y: rect.minY,
      width: size.width, height: size.height)
  }
}
nonisolated enum MessageTimestamp {
  static func format(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: now) { return time }
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    let day = date.formatted(.dateTime.month(.abbreviated).day())
    return "\(day), \(time)\(sameYear ? "" : ", \(calendar.component(.year, from: date))")"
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
  func makeView(in ctx: TabCtx) -> NativeView {
    let letters =
      initials.map { $0.isEmpty ? "?" : String($0.prefix(2)).uppercased() } ?? Self.initials(name)
    let lbl = contentLabel(
      letters, font: .systemFont(ofSize: 11, weight: .bold), color: .white, lines: 1)
    let circle = vCol(0, alignment: .center)
    circle.appendSpace()
    circle.append(lbl)
    circle.appendSpace()
    circle.setSurface(
      background: NativeColor(hex: isIdle ? Self.idle : Self.color(for: name)),
      cornerRadius: size / 2, continuous: false)
    circle.explain(name)
    lbl.describeContent(isIdle ? "\(name), idle" : name)
    return SizedContent(circle, width: size, height: size)
  }
  static func initials(_ text: String) -> String {
    let chars = text.split { " ._@".contains($0) }.prefix(2).compactMap(\.first).map(String.init)
      .joined().uppercased()
    return chars.isEmpty ? "?" : chars
  }
  static func color(for name: String) -> UInt32 {
    palette[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % palette.count]
  }
}
struct InterruptedLabel {
  let rowID: String
  static let (title, symbol): (LocalizedStringResource, String) = ("Interrupted", "stop.circle")
  var identifier: String { "message-interrupted-\(rowID)" }
  func makeView(in ctx: TabCtx) -> NativeView {
    macAccessory(.interrupted, rowID: rowID, in: ctx)
      ?? TurnStatusRow.make(
        glyph: contentIcon(Self.symbol), label: ctx.muted(String(localized: Self.title))
      )
      .named(identifier)
  }
}
struct UnsupportedContentView {
  let activity: Activity
  let rowID: String
  func makeView(in ctx: TabCtx) -> NativeView {
    if let view = macAccessory(.unsupported(activity), rowID: rowID, in: ctx) { return view }
    let (key, disc) = ("unsupported-\(rowID)-\(activity.title)", RowDisclosure(ctx))
    let (secs, has) = (activity.details, !activity.details.isEmpty)
    return ObservedContent {
      let open = disc.isExpanded(key)
      let btn = ctx.button(
        Self.title(activity.title),
        symbol: has ? (open ? "chevron.down" : "chevron.right") : "eye.slash",
        id: "unsupported-content-\(rowID)", enabled: has
      ) { disc.choose(!open, for: key) }
      let details = open ? DetailSectionsView(sections: secs, rowID: rowID).makeView(in: ctx) : nil
      return vCol([btn, details])
    }
  }
  static func title(_ raw: String) -> String {
    let trimmed = raw.trimmed
    return trimmed.isEmpty || trimmed.caseInsensitiveCompare("Message content") == .orderedSame
      ? "Content this app can\u{2019}t show" : "\(trimmed) \u{00B7} not shown in this app"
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
    let width, spacing: CGFloat
    private var (curX, curY, lineH, usedW) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
    var size: CGSize { cgSize(usedW, curY + lineH) }
    init(width: CGFloat, spacing: CGFloat) { (self.width, self.spacing) = (width, spacing) }
    mutating func place(_ item: CGSize) -> CGPoint {
      if curX > 0, curX + item.width > width {
        (curX, curY, lineH) = (0, curY + lineH + spacing, 0)
      }
      let (origin, endX) = (cgPoint(curX, curY), curX + item.width)
      (usedW, curX, lineH) = (max(usedW, endX), endX + spacing, max(lineH, item.height))
      return origin
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { compute(limit.width) }
  override func arrange(in rect: CGRect) { _ = compute(rect.width, placing: rect) }
  private func compute(_ width: CGFloat?, placing rect: CGRect? = nil) -> CGSize {
    var cursor = Cursor(width: width ?? .infinity, spacing: spacing)
    var rows: [(top: CGFloat, height: CGFloat, items: [(NativeView, CGFloat, CGSize)])] = []
    for view in subviews where !view.isHidden {
      let size = view.contentSizeThatFits(width: width)
      let pos = cursor.place(size)
      if let last = rows.indices.last, rows[last].top == pos.y {
        rows[last].height = max(rows[last].height, size.height)
        rows[last].items.append((view, pos.x, size))
      } else {
        rows.append((pos.y, size.height, [(view, pos.x, size)]))
      }
    }
    if let rect {
      for row in rows {
        for (view, lead, size) in row.items {
          view.place(
            x: isLayoutRightToLeft ? rect.maxX - lead - size.width : rect.minX + lead,
            y: rect.minY + row.top + floor((row.height - size.height) / 2),
            width: size.width, height: size.height)
        }
      }
    }
    return cursor.size
  }
}
struct PromptRunStateLabel {
  let state: PromptRunState
  let rowID: String
  func makeView(in ctx: TabCtx) -> NativeView {
    let (tint, title) = (ctx.tint(state.color), state.title(locale: ctx.locale))
    let icon = contentIcon(state.symbol, size: 11, color: tint)
    let lbl = ctx.text(title, style: .caption1, weight: .medium, color: tint, lines: 1)
    let line = hRow(Gap.extraSmall, [icon, lbl])
    line.configureAccessibility(
      id: "prompt-state-\(rowID)", label: title, role: .staticText, isElement: true)
    return line
  }
}
nonisolated enum UserPrompt {
  static let (collapseThreshold, collapseTitle) = (12_000, "Collapse prompt")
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
    let matches = text.matches(of: /\[Attached(?: file)?:\s*([^\]]*)\][ \t]*(?:\r?\n)*/)
    guard !matches.isEmpty else { return (text, []) }
    var (mentions, stripped, prevEnd) = ([] as [Mention], "", text.startIndex)
    for match in matches {
      stripped.append(contentsOf: text[prevEnd..<match.range.lowerBound])
      prevEnd = match.range.upperBound
      let raw = match.1.trimmedSpaces
      guard !raw.isEmpty, !raw.hasPrefix("/"), !raw.hasPrefix("\\\\"),
        raw.wholeMatch(of: /[A-Za-z]:[\\\/].*/) == nil
      else { continue }
      let folder = raw.hasSuffix("/")
      mentions.append(Mention(path: folder ? String(raw.dropLast()) : raw, isFolder: folder))
    }
    stripped.append(contentsOf: text[prevEnd...])
    return (stripped.trimmingSuffix(while: \.isWhitespace), mentions)
  }
  static func collapsed(_ text: String) -> String? {
    text.count > collapseThreshold ? String(text.prefix(collapseThreshold)) : nil
  }
  static func expandTitle(_ text: String) -> String {
    "Show full prompt (\(text.count.formatted()) chars)"
  }
}
struct UserPromptBody {
  let text: String
  var references: ChatPullRequestReferences?
  var showsDesignRequest = true
  var tintsCommand = false
  func makeView(in ctx: TabCtx) -> NativeView {
    let (prompt, slot) = (UserPrompt.parse(text), NativeSlot())
    let shortened = UserPrompt.collapsed(prompt.text)
    let design = showsDesignRequest ? DesignRequest.parse(prompt.text) : nil
    @MainActor func show(_ expanded: Bool, in box: NativeSlot) {
      let collapsed = expanded ? nil : shortened
      let subject = collapsed == nil ? design : design?.clipped(to: UserPrompt.collapseThreshold)
      let shown = collapsed.map { $0 + "\u{2026}" } ?? prompt.text
      let words =
        subject?.request
        ?? (tintsCommand ? PromptCommand.marked(shown, commands: ctx.promptCommands) : shown)
      box.content = vCol([
        prompt.mentions.isEmpty
          ? nil : AttachedPathChips(mentions: prompt.mentions).makeView(in: ctx),
        words.isEmpty
          ? nil
          : MessageMarkdown(text: words, fillsWidth: false, linkedText: references?.resolve(words))
            .makeView(in: ctx),
        subject.map { DesignRequestSubject(request: $0).makeView(in: ctx) },
        shortened.map { _ in
          UserPromptToggle(
            title: expanded ? UserPrompt.collapseTitle : UserPrompt.expandTitle(prompt.text),
            collapses: expanded
          ) { [weak box] in if let box { show(!expanded, in: box) } }.makeView(in: ctx)
        },
      ])
    }
    show(false, in: slot)
    return slot
  }
}
struct UserPromptToggle {
  let title: String
  let collapses: Bool
  let toggle: @MainActor () -> Void
  func makeView(in ctx: TabCtx) -> NativeView {
    macAccessory(.promptToggle(title: title, collapses: collapses), in: ctx, onToggle: toggle)
      ?? ContentAction(title, in: ctx, action: toggle).tabWith {
        if !collapses { $0.identify("user-prompt-show-more") }
      }
  }
}
struct AttachedPathChips {
  let mentions: [UserPrompt.Mention]
  func makeView(in ctx: TabCtx) -> NativeView {
    if let view = macAccessory(.mentions(mentions), in: ctx) { return view }
    let chips: [NativeView] = mentions.map { mention in
      let lbl = ctx.text(mention.path, style: .caption1, lines: 1).tabWith {
        $0.lineBreakMode = .byTruncatingMiddle
      }
      return hRow(
        Gap.tiny, insets: .edges(Gap.small, Gap.tiny), [contentIcon(mention.symbol, size: 14), lbl]
      )
      .card(.card(tint: .hover), radius: 14, in: ctx).tabWith { $0.explain(mention.path) }
    }
    return FlowLayout(spacing: Gap.extraSmall, views: chips)
      .tabWith { $0.describeContent(String(localized: UserPrompt.attachedPathLabel(mentions))) }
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
  /// Creates previews over the owning session's authorized attachment reader.
  public init(read: @escaping @MainActor (String) async throws -> Data) {
    (self.read, page) = (read, cache.retain(["message-attachments", UUID().uuidString]))
  }
  isolated deinit { cache.release(page) }
  /// Stops pending reads and releases cached bytes when the view goes away.
  public func invalidate() {
    cache.release(page)
    #if os(macOS)
      geometry.removeAll { _, _ in true }
    #endif
  }
  #if os(macOS)
    var geometry = BoundedCache<String, TranscriptAttachmentImage.Geometry>(limit: 256)
  #endif
  func data(for reference: String) async throws -> Data {
    try await cache.image(reference, on: page) { [read] in try await read(reference) }
  }
}
nonisolated extension Attachment {
  var previewableImage: String? { kind == .image ? reference : nil }
  var cardLabel: String { "\(kind.rawValue.capitalized) attachment, \(title)" }
  var copyableReference: String? { isEmbedded ? nil : reference }
  var cardSubtitle: String {
    isEmbedded ? "Embedded preview unavailable" : (mimeType ?? kind.rawValue.capitalized)
  }
  var cardSymbol: String {
    [AttachmentKind.image: "photo", .file: "doc", .audio: "waveform", .video: "film"][kind] ?? "doc"
  }
}
struct AttachmentStrip {
  let attachments: [Attachment]
  func makeView(in ctx: TabCtx) -> NativeView {
    if let view = macAccessory(.attachments(attachments), in: ctx) { return view }
    let open = ctx.conversationActions.openAttachment
    return FlowLayout(
      spacing: Gap.small,
      views: attachments.map { file in
        @MainActor func chip() -> NativeView {
          let canOpen = open != nil && file.copyableReference != nil
          let btn = ContentAction(file.title, symbol: file.cardSymbol, in: ctx) { open?(file) }
          btn.isEnabled = canOpen
          btn.describeContent(file.cardLabel)
          btn.explain(canOpen ? "Opens a preview" : file.reference ?? file.title)
          btn.identify("attachment-\(file.id)")
          let sub = ctx.muted(file.cardSubtitle, style: .caption2, lines: 1)
          let stack = vCol(0, insets: .toolbar, alignment: .start, [btn, sub]).card(in: ctx)
          guard let ref = file.copyableReference else { return stack }
          return ContentMenuHost(stack) { _ in
            [.item("Copy Reference", symbol: "doc.on.doc") { Pasteboard.copy(ref) }]
          }
        }
        guard let previews = ctx.attachmentPreviews, let ref = file.previewableImage else {
          return chip()
        }
        return LoadedImageView(id: ref, alt: file.title, suggestedName: file.title) {
          try await previews.data(for: ref)
        } unavailable: { reason in
          chip().tabWith { $0.explain(reason) }
        }.makeView(in: ctx)
      })
  }
}
nonisolated enum ReasoningText {
  static func text(_ act: Activity) -> String? {
    act.detail("summary").flatMap { $0.trimmed.isEmpty ? nil : $0 }
  }
  static func preview(_ act: Activity, isStreaming: Bool) -> String? {
    !isStreaming && text(act) != nil && !act.summary.isEmpty ? act.summary : nil
  }
}
struct ReasoningRowView {
  let row: Row
  let activity: Activity
  static func title(isStreaming: Bool, duration: TimeInterval?) -> String {
    if isStreaming { return "Thinking\u{2026}" }
    return duration.map {
      "Thought for \($0.formatted(.number.precision(.fractionLength(1)))) seconds"
    }
      ?? "Thought for a few seconds"
  }
  func makeView(in ctx: TabCtx) -> NativeView { TranscriptInlineStep(.thought(row), in: ctx) }
}
@MainActor func macAccessory(
  _ accessory: TranscriptTableAccessory, rowID: String = "", in ctx: TabCtx,
  onToggle: (@MainActor () -> Void)? = nil
) -> NativeView? {
  #if os(macOS)
    MacMessageAccessory(accessory, rowID: rowID, in: ctx, onToggle: onToggle)
  #else
    nil
  #endif
}
nonisolated struct DesignRequest: Hashable, Sendable {
  enum Kind: Hashable, Sendable { case element, drawing }
  var kind: Kind
  var request: String
  var element, component, elementText, ariaLabel, role, page: String?
  var noScreenshot = false
  static let noScreenshotNote = "Sent without a screenshot (it couldn't be taken)."
  private static let (opening, closing) = ("\n\n---\n[Design Mode \u{2014} ", "\n---")
  static func parse(_ text: String) -> Self? {
    let msg = text.trimmingSuffix(while: \.isWhitespace)
    guard msg.hasSuffix(closing), let start = msg.range(of: opening, options: .backwards) else {
      return nil
    }
    let blockEnd = msg.index(msg.endIndex, offsetBy: -closing.count)
    guard start.upperBound <= blockEnd else { return nil }
    let block = msg[start.upperBound..<blockEnd]
    guard let headerEnd = block.range(of: "]\n") else { return nil }
    let (lines, req) = (block[headerEnd.upperBound...].rawLines, msg[..<start.lowerBound].trimmed)
    func field(_ name: String) -> String? {
      lines.first { $0.hasPrefix("\(name): ") }.map { String($0.dropFirst(name.count + 2)) }
    }
    switch block[..<headerEnd.lowerBound] {
    case "modify this element in the browser preview":
      guard let sel = field("CSS selector"), let name = field("Element") else { return nil }
      let bare = name == "<element>" ? "" : name.replacing(/^<|>$/, with: "")
      let tag = bare.wholeMatch(of: /[a-z][a-z0-9-]*/) != nil ? bare : ""
      let elem = !sel.isEmpty && !sel.hasPrefix(tag) ? tag + sel : sel
      return Self(
        kind: .element, request: req, element: (elem.isEmpty ? tag : elem).nonEmpty,
        component: tag.isEmpty ? bare.nonEmpty : nil, elementText: unquoted(field("Text")),
        ariaLabel: unquoted(field("Aria-label")), role: field("Role")?.nonEmpty,
        page: shownPage(field("Page")),
        noScreenshot: field("Screenshot")?.hasPrefix("none") ?? false)
    case "marked-up screenshot of the browser preview":
      return field("Page").map { Self(kind: .drawing, request: req, page: shownPage($0)) }
    default: return nil
    }
  }
  var subject: String {
    guard kind == .element else { return page.map { "Drawing on \($0)" } ?? "Drawing" }
    return [
      component.map { "<\($0)>" }, element ?? "element", elementText.map { "\"\($0)\"" },
      ariaLabel != elementText ? ariaLabel.map { "aria-label \"\($0)\"" } : nil,
      role.map { "role \($0)" }, page.map { "on \($0)" },
    ].compactMap(\.self).joined(separator: " ")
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
  private static func unquoted(_ val: String?) -> String? {
    val.flatMap {
      $0.isEmpty
        ? nil
        : ($0.count > 1 && $0.hasPrefix("\"") && $0.hasSuffix("\"")
          ? String($0.dropFirst().dropLast()) : $0)
    }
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
  func makeView(in ctx: TabCtx) -> NativeView {
    let icon = contentIcon(request.kind == .element ? "cursorarrow.click.2" : "pencil.and.scribble")
    let sub = NativeStack.iconRow(icon, ctx.muted(request.subject), spacing: Gap.small)
    return vCol(
      Gap.tiny,
      [
        sub,
        request.noScreenshot ? ctx.muted(DesignRequest.noScreenshotNote, style: .caption1) : nil,
      ]
    ).named("design-request-subject")
  }
}
/// DOM element metadata captured for a design annotation prompt.
nonisolated public struct DesignPromptElement: Hashable, Sendable {
  /// Lowercase tag name (`p`).
  public var tag: String?
  /// Element id with `#` (`#blurb`).
  public var id: String?
  /// Up to four classes with `.` (`.card.large`).
  public var classes: String?
  /// Element text content.
  public var text: String?
  /// Element `data-testid`.
  public var testID: String?
  /// Element `aria-label`.
  public var ariaLabel: String?
  /// Element `role`.
  public var role: String?
  /// Component name found by the picker.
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
  /// Line included when no element screenshot was attached.
  public static let noScreenshotLine = "Screenshot: none attached (it couldn't be taken)"
  /// Default draw request when the note is empty.
  public static let defaultDrawRequest = "Make the changes I marked on the attached screenshot."
  /// Builds an Annotate message containing the user's request and picked element block.
  public static func annotate(
    element: DesignPromptElement, request: String, screenshotAttached: Bool = true
  ) -> String {
    let clean = sanitized
    let (comp, tag) = (clean(element.component), clean(element.tag))
    let (tid, eid) = (clean(element.testID), clean(element.id))
    let (text, aria, role) = (clean(element.text), clean(element.ariaLabel), clean(element.role))
    let name = "<\(!comp.isEmpty ? comp : (tag.isEmpty ? "element" : tag))>"
    let sel =
      !tid.isEmpty
      ? "[data-testid=\"\(tid)\"]" : (eid.isEmpty ? tag + sanitized(element.classes) : eid)
    let lines = [
      "[Design Mode \u{2014} modify this element in the browser preview]", "Element: \(name)",
      "CSS selector: \(sel)", text.isEmpty ? "" : "Text: \"\(text)\"",
      aria.isEmpty ? "" : "Aria-label: \"\(aria)\"", role.isEmpty ? "" : "Role: \(role)",
      screenshotAttached ? "" : noScreenshotLine,
    ].filter { !$0.isEmpty }
    return "\(request)\n\n---\n\(lines.joined(separator: "\n"))\n---"
  }
  /// Builds a Draw message containing the note (or default request) and page origin.
  public static func draw(note: String, url: URL?) -> String {
    let req = note.trimmed.nonEmpty ?? defaultDrawRequest
    return "\(req)\n\n---\n[Design Mode \u{2014} marked-up screenshot of the browser preview]\n"
      + "Page: \(pageAddress(url))\nThe attached screenshot shows the page with my marks drawn on it.\n---"
  }
  /// Formats the page's origin (`https://example.test`, `file: page`, or `(unknown page)`).
  public static func pageAddress(_ url: URL?) -> String {
    guard let url, let scheme = url.scheme?.lowercased() else { return "(unknown page)" }
    guard scheme == "http" || scheme == "https" else { return "\(scheme): page" }
    guard let host = url.host(percentEncoded: true)?.lowercased(), !host.isEmpty else {
      return "(unknown page)"
    }
    let shown = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let suffix = url.port.flatMap { $0 == (scheme == "http" ? 80 : 443) ? nil : ":\($0)" } ?? ""
    return "\(scheme)://\(shown)\(suffix)"
  }
  static func sanitized(_ value: String?) -> String {
    guard let value else { return "" }
    var (clamped, pending, units) = (String.UnicodeScalarView(), false, 0)
    for scalar in value.unicodeScalars {
      let val = scalar.value
      if val <= 0x1F || (0x7F...0x9F).contains(val) || val == 0x2028 || val == 0x2029
        || val == 0xFEFF || scalar.properties.isWhitespace
      {
        pending = !clamped.isEmpty
        continue
      }
      let extra = (pending ? 1 : 0) + scalar.utf16.count
      guard units + extra <= fieldLimit else { break }
      if pending { clamped.append(" ") }
      clamped.append(scalar)
      (pending, units) = (false, units + extra)
    }
    return String(clamped)
  }
}
