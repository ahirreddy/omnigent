import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  /// Conversation actions for the rows below; rows read them here so their own values stay
  /// comparable and unchanged rows skip re-rendering.
  var conversationActions: ConversationActions {
    get { self[ConversationActionsOption.self] }
    set { self[ConversationActionsOption.self] = newValue }
  }

  private enum ConversationActionsOption: NativeContextKey {
    static let defaultValue = ConversationActions()
  }
  /// The width class the components lay out for. Set by ``AdaptiveWidthReader`` or the host.
  public var layoutWidth: LayoutWidth {
    get { self[LayoutWidthOption.self] }
    set { self[LayoutWidthOption.self] = newValue }
  }

  private enum LayoutWidthOption: NativeContextKey {
    static let defaultValue: LayoutWidth = .regular
  }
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
    #if os(macOS)
      circle.wantsLayer = true
      circle.layer?.backgroundColor = color.cgColor
      circle.layer?.cornerRadius = size / 2
    #else
      circle.backgroundColor = color
      circle.layer.cornerRadius = size / 2
    #endif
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
    #if os(macOS)
      if let view = MacMessageAccessory(.interrupted, rowID: rowID, in: context) { return view }
    #endif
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
    #if os(macOS)
      if let view = MacMessageAccessory(.unsupported(activity), rowID: rowID, in: context) {
        return view
      }
    #endif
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
