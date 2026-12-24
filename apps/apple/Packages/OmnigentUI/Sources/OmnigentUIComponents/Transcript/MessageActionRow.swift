import OmnigentCoreFFI
import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  /// Controls outside a message host are visible by default.
  var messageActionsRevealed: Bool {
    get { self[MessageActionsRevealedOption.self] }
    set { self[MessageActionsRevealedOption.self] = newValue }
  }

  private enum MessageActionsRevealedOption: NativeContextKey {
    static let defaultValue: Bool = true
  }
}

/// One action on a message, shared by the action row, the context menu and VoiceOver.
struct MessageActionItem: Identifiable {
  /// Which action.
  enum Kind: String {
    case copy, edit, fork, link, reply, askSideChat
  }

  let kind: Kind
  /// The button and VoiceOver title.
  let title: String
  /// The context-menu title.
  let menuTitle: String
  let systemImage: String
  /// The row button's accessibility identifier.
  let identifier: String
  /// Why the action does not apply; it then shows disabled with this as its tooltip and subtitle.
  var unavailableReason: String?
  let perform: @MainActor () -> Void

  var id: Kind { kind }

  /// Copy (when the message has text), Edit and resend (the viewer's own sent message, when the
  /// composer can take it), Fork from here (a settled assistant message with a response, when
  /// the host can fork) and Copy link (when the host has links), in row order.
  static func items(
    for row: Row, actions: ConversationActions, copy: CopyAction = CopyAction(presenter: nil)
  ) -> [Self] {
    var items: [Self] = []
    if !row.text.isEmpty {
      let text = row.text
      items.append(
        Self(
          kind: .copy, title: "Copy", menuTitle: "Copy", systemImage: "doc.on.doc",
          identifier: "message-copy-\(row.id)", perform: { Pasteboard.copy(text) }))
    }
    guard row.startupDelivery == nil else { return items }
    if let edit = actions.editSentMessage, isEditable(row, viewerID: actions.viewerID) {
      items.append(
        Self(
          kind: .edit, title: "Edit and resend", menuTitle: "Edit and Resend",
          systemImage: "pencil", identifier: "message-edit-\(row.id)", perform: { edit(row) }))
    }
    // A session that can't be forked keeps the action, disabled with the reason (as the web).
    let reason = actions.forkFrom == nil ? actions.forkUnavailableReason : nil
    if actions.forkFrom != nil || reason != nil, isForkPoint(row) {
      let fork = actions.forkFrom
      items.append(
        Self(
          kind: .fork, title: "Fork from here", menuTitle: "Fork from Here\u{2026}",
          systemImage: "arrow.triangle.branch", identifier: "message-fork-\(row.id)",
          unavailableReason: reason, perform: { fork?(row) }))
    }
    if let url = actions.messageURL?(row) {
      items.append(
        Self(
          kind: .link, title: "Copy link", menuTitle: "Copy Link", systemImage: "link",
          identifier: "message-link-\(row.id)",
          perform: { copy(url.absoluteString, confirmation: "Link copied") }))
    }
    return items
  }

  /// Reply and Ask in side chat with the whole message quoted: touch has no selection popup,
  /// so the message's context menu offers them (the web's selection popup actions).
  static func quoteItems(for row: Row, actions: ConversationActions) -> [Self] {
    let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !row.isStreaming else { return [] }
    var items: [Self] = []
    if let reply = actions.replyWithSelection {
      items.append(
        Self(
          kind: .reply, title: "Reply", menuTitle: "Reply", systemImage: "arrowshape.turn.up.left",
          identifier: "message-reply-\(row.id)", perform: { reply(text) }))
    }
    if let ask = actions.askInSideChat {
      items.append(
        Self(
          kind: .askSideChat, title: "Ask in side chat", menuTitle: "Ask in Side Chat",
          systemImage: "bubble.left.and.bubble.right",
          identifier: "message-side-chat-\(row.id)", perform: { ask(text) }))
    }
    return items
  }

  /// A message Edit and resend can copy, as on the web: one the server has (not a message still
  /// being sent), with text, written by the viewer or by no one in particular.
  static func isEditable(_ row: Row, viewerID: String?) -> Bool {
    row.role == .user && row.startupDelivery == nil && !row.isEphemeral && !row.isStreaming
      && row.activity == nil
      && !row.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (row.author == nil || row.author == viewerID)
  }

  /// A conversation can be forked after a settled assistant message that belongs to a response.
  static func isForkPoint(_ row: Row) -> Bool {
    row.role == .assistant && !row.isStreaming && !row.isEphemeral && row.responseId != nil
  }
}

/// Message actions and timestamp. The host controls visibility without moving the text.
struct MessageActionRow {
  static let awaitingTitle: LocalizedStringResource =
    "The agent will read this after its current step"

  static func awaitingCaption(locale: Locale, reason: String?) -> String {
    var resource = awaitingTitle
    resource.locale = locale
    let caption = String(localized: resource)
    return reason.map { "\(caption) · \($0)" } ?? caption
  }

  let row: Row
  let actions: ConversationActions
  var timestamp: Date?
  var focus: NativeValue<Bool>

  func makeView(in context: NativeViewContext) -> NativeView {
    let area = NativeStack(.vertical, spacing: Theme.Spacing.tiny, alignment: .end)
    let items = MessageActionItem.items(
      for: row, actions: actions, copy: context.copyWithConfirmation)
    let sent = row.awaitingAgentSince
    if sent != nil { area.append(pendingNote(in: context)) }
    return appendControls(to: area, items: items, sent: sent, in: context)
  }

  private func pendingNote(in context: NativeViewContext) -> NativeView {
    let submission = actions.pendingSubmission?(row.id)
    let note = contentLabel(
      Self.awaitingCaption(locale: context.locale, reason: submission?.unavailableReason),
      font: context.font(.caption1), color: .secondaryText
    ).named("awaiting-agent-\(row.id)")
    guard let resolve = actions.pendingSubmission, let submission else { return note }
    let status = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    let button = ContentAction(submission.title(locale: context.locale), in: context) {
      guard let current = resolve(row.id), current.isEnabled else { return }
      current.submit()
    }
    button.isEnabled = submission.isEnabled && context.isEnabled
    Self.configurePendingButton(button)
    status.append(note)
    status.append(
      SizedContent(button.named("message-submit-now-\(row.id)"), height: Theme.Control.target),
      fixed: ceil(button.intrinsicContentSize.width))
    return status
  }
}

final class MessageActionsHost: ContentMenuHost {
  init(
    row: Row, pinned: Bool, showsOnTouch: Bool, in context: NativeViewContext,
    build: (NativeViewContext, NativeValue<Bool>) -> NativeView
  ) {
    super.init(nil) { host in
      MessageContextMenu(row: row, actions: context.conversationActions).entries(
        in: context, anchor: host)
    }
    var local = context
    let focus = configureVisibility(
      row: row, pinned: pinned, showsOnTouch: showsOnTouch, in: &local)
    content = build(local, focus)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    private let visibility = MessageActionVisibility()
    private var hover: NSTrackingArea?

    private func configureVisibility(
      row: Row, pinned: Bool, showsOnTouch: Bool, in local: inout NativeViewContext
    ) -> NativeValue<Bool> {
      visibility.pinned =
        pinned || row.awaitingAgentSince != nil || local.accessibilityVoiceOverEnabled
      local.messageActionVisibility = visibility
      return NativeValue<Bool>(
        get: { [weak visibility] in visibility?.focused ?? false },
        set: { [weak visibility] in
          visibility?.focused = $0
          visibility?.refresh()
        })
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard hover == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      hover = area
    }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
      visibility.focused = true
      visibility.refresh()
      return true
    }
    override func resignFirstResponder() -> Bool {
      visibility.focused = false
      visibility.refresh()
      return true
    }
    override func mouseEntered(with event: NSEvent) {
      visibility.hovered = true
      visibility.refresh()
    }
    override func mouseExited(with event: NSEvent) {
      visibility.hovered = false
      visibility.refresh()
    }
  #else
    private func configureVisibility(
      row: Row, pinned: Bool, showsOnTouch: Bool, in local: inout NativeViewContext
    ) -> NativeValue<Bool> {
      local.messageActionsRevealed = showsOnTouch || local.accessibilityVoiceOverEnabled
      return .constant(false)
    }
  #endif
}

struct MessageContextMenu {
  let row: Row
  let actions: ConversationActions

  func entries(in context: NativeViewContext, anchor: NativeView) -> [TabMenuEntry] {
    let copy = context.copyWithConfirmation
    var result = leadingEntries(in: context)
    for item in MessageActionItem.items(for: row, actions: actions, copy: copy) {
      result.append(
        .action(
          .init(
            title: item.menuTitle, symbol: item.systemImage, identifier: item.identifier,
            help: item.unavailableReason, enabled: item.unavailableReason == nil, run: item.perform)
        ))
    }
    let share: @MainActor () -> Void = { [weak anchor] in
      anchor?.shareContent(row.text)
    }
    result.append(
      .action(
        .init(
          title: "Share", symbol: "square.and.arrow.up", enabled: !row.text.isEmpty,
          run: share)))
    result.append(.divider)
    result.append(
      .action(
        .init(title: "Copy Message ID", symbol: "number") {
          copy(row.id, confirmation: "Message ID copied")
        }))
    return result
  }
}

#if os(macOS)
  final class MessageActionVisibility {
    weak var controls: NativeView?
    var pinned = false
    var hovered = false
    var focused = false
    func refresh() {
      let shown = pinned || hovered || focused
      controls?.fade(shown ? 1 : 0)
      controls?.setAccessibilityElement(shown)
    }
  }

  extension NativeViewContext {
    private enum VisibilityKey: NativeContextKey {
      static let defaultValue: MessageActionVisibility? = nil
    }
    var messageActionVisibility: MessageActionVisibility? {
      get { self[VisibilityKey.self] }
      set { self[VisibilityKey.self] = newValue }
    }
  }

  extension MessageActionRow {
    fileprivate static func configurePendingButton(_ button: ContentAction) {
      TranscriptAwaitingPrompt.configure(button)
    }

    fileprivate func appendControls(
      to area: NativeStack, items: [MessageActionItem], sent: Date?, in context: NativeViewContext
    ) -> NativeView {
      let controls = TranscriptMessageActionsView()
      controls.show(
        items, timestamp: timestamp ?? sent, hover: ThemeColor.hover.resolve(in: context))
      controls.focusChanged = { [weak controls] in
        guard let controls else { return }
        let window = unsafe controls.window
        let responder = window?.firstResponder as? NSView
        focus.value = responder?.isDescendant(of: controls) == true
        context.messageActionVisibility?.refresh()
      }
      controls.setShown(true, animated: false)
      area.append(
        SizedContent(controls, width: controls.frame.width, height: controls.frame.height))
      if let visibility = context.messageActionVisibility {
        visibility.controls = area
        visibility.refresh()
      } else {
        area.fade(context.messageActionsRevealed || sent != nil ? 1 : 0)
      }
      return area
    }
  }

  extension MessageContextMenu {
    fileprivate func leadingEntries(in context: NativeViewContext) -> [TabMenuEntry] { [] }
  }
#else
  extension MessageActionRow {
    fileprivate static func configurePendingButton(_ button: ContentAction) {}

    fileprivate func appendControls(
      to area: NativeStack, items: [MessageActionItem], sent: Date?, in context: NativeViewContext
    ) -> NativeView {
      guard context.messageActionsRevealed || sent != nil else { return NativeSlot(frame: .zero) }
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      for item in items {
        let button = ContentAction(
          item.title, symbol: item.systemImage, iconOnly: true, in: context, action: item.perform)
        button.isEnabled = item.unavailableReason == nil
        button.explain(item.unavailableReason ?? item.title)
        line.append(button.named(item.identifier), fixed: Theme.Control.target)
      }
      if let date = timestamp ?? sent {
        line.append(
          contentLabel(
            MessageTimestamp.format(date, now: Date()), font: context.font(.caption1),
            color: .secondaryText))
      }
      area.append(line)
      return area
    }
  }

  extension MessageContextMenu {
    fileprivate func leadingEntries(in context: NativeViewContext) -> [TabMenuEntry] {
      var result: [TabMenuEntry] = []
      if let select = context.selectAcrossMessages, !row.text.isEmpty, !row.isStreaming {
        result.append(
          .action(
            .init(title: TranscriptQuotePicker.actionTitle, symbol: "text.cursor") {
              select(row.id, nil)
            }))
      }
      for item in MessageActionItem.quoteItems(for: row, actions: actions) {
        result.append(
          .action(.init(title: item.menuTitle, symbol: item.systemImage, run: item.perform)))
      }
      if !result.isEmpty { result.append(.divider) }
      return result
    }
  }
#endif
