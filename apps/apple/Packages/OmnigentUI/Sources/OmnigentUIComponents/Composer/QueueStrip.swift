import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
final class QueueStripHost: NativeSlot {
  private let (stack, header, draft) = (vCol(Gap.extraSmall), NativeSlot(), NativeValue.local(""))
  private var (queue, isRunning, canSteer): ([QueuedMessage], Bool, Bool) = ([], false, false)
  private var (actions, ctx) = (ComposerExtraActions(), NativeViewContext())
  private var (cards, editing): ([String: NativeSlot], String?) = ([:], nil)
  func apply(
    _ state: ComposerViewState, actions next: ComposerExtraActions, in ctx: NativeViewContext
  ) {
    (queue, isRunning, canSteer) = (state.queue, state.isRunning, state.canSteer)
    (actions, self.ctx) = (next, ctx)
    rebuild()
  }
  private func rebuild() {
    guard !queue.isEmpty else {
      (cards, content, editing) = ([:], nil, nil)
      stack.reset()
      return
    }
    let title = hRow(Gap.extraSmall, insets: .edges(Gap.medium, 0))
    title.append(ctx.note(ComposerSendIntent.queue.label ?? "Queued", "clock"))
    title.appendSpace()
    title.append(ctx.formDetail(queue.count == 1 ? "1 message" : "\(queue.count) messages"))
    header.content = title.named("queue-header")
    var (ordered, current): ([NativeView], [String: NativeSlot]) = ([header], [:])
    for msg in queue where current[msg.id] == nil {
      let card = cards[msg.id] ?? NativeSlot().named("queued-\(msg.id)")
      if msg.id == editing, msg.state == .sending || actions.editQueued == nil { editing = nil }
      if msg.id != editing { card.content = row(msg) }
      current[msg.id] = card
      ordered.append(card)
    }
    cards = current
    if let editing, cards[editing] == nil { self.editing = nil }
    stack.setViews(ordered)
    content = stack
  }
  private func canReorder(_ msg: QueuedMessage) -> Bool {
    actions.moveQueued != nil && queue.count > 1 && msg.state != .sending
  }
  private func move(_ id: String, before target: String) -> Bool {
    guard id != target, let move = actions.moveQueued,
      let from = queue.firstIndex(where: { $0.id == id }),
      let to = queue.firstIndex(where: { $0.id == target }), queue[from].state != .sending
    else { return false }
    move(IndexSet([from]), from < to ? to + 1 : to)
    return true
  }
  private func controls(for msg: QueuedMessage) -> [QueuedMessageAction] {
    guard msg.state != .sending else { return [] }
    var out: [QueuedMessageAction] = actions.editQueued == nil ? [] : [.edit]
    if actions.sendQueuedNow != nil {
      if case .failed = msg.state {
        out.append(.retry)
      } else if case .queued = msg.state, !isRunning || canSteer {
        out.append(.sendNow)
      }
    }
    if actions.removeQueued != nil { out.append(.remove) }
    return out
  }
  private func row(_ msg: QueuedMessage) -> NativeView {
    let ctrls = controls(for: msg)
    let items = (status(msg.state).map { [$0] } ?? []) + ctrls.map { button($0, msg: msg, in: ctx) }
    let summary = hRow(Gap.small, alignment: .start)
    if canReorder(msg) {
      let handle = QueuedMessageHandle(in: stack) { [weak self] in
        self?.drag(msg.id, to: $0, ended: $1)
      }
      summary.append(handle.named("queued-handle-\(msg.id)"))
    }
    let body =
      msg.text.isEmpty
      ? nil : ctx.text(msg.text, style: .callout, lines: 2).named("queued-text-\(msg.id)")
    summary.append(vCol(Gap.tiny, [body, extras(msg)]), share: 1)
    let pair = ContentPair(
      summary, FlowLayout(spacing: Gap.small, views: items), minimumLeading: 144, spacing: Gap.small
    )
    return ContentMenuHost(composerCard(pair, in: ctx)) { [weak self] _ in
      self?.menu(for: msg, controls: ctrls) ?? []
    }
  }
  private func menu(for msg: QueuedMessage, controls: [QueuedMessageAction]) -> [TabMenuEntry] {
    let locale = ctx.locale
    var entries: [TabMenuEntry] = controls.map { act in
      .item(
        act.title(in: locale), symbol: act.symbol, id: act.identifier(for: msg.id),
        help: act.help(running: isRunning, locale: locale)
      ) { [weak self] in self?.perform(act, id: msg.id) }
    }
    if canReorder(msg), let idx = queue.firstIndex(of: msg) {
      for moveUp in [true, false] {
        let title = moveUp ? "Move Up" : "Move Down"
        let sym = moveUp ? "arrow.up.to.line" : "arrow.down.to.line"
        entries.append(
          .item(title, symbol: sym, enabled: moveUp ? idx > 0 : idx < queue.count - 1) {
            [weak self] in
            guard let self, let from = queue.firstIndex(where: { $0.id == msg.id }) else { return }
            let to = from + (moveUp ? -1 : 1)
            if queue.indices.contains(to) { _ = move(msg.id, before: queue[to].id) }
          })
      }
    }
    return entries
  }
  private func drag(_ id: String, to point: CGPoint?, ended: Bool) {
    var target: String?
    for (key, card) in cards {
      let hit = key != id && point.map(card.frame.contains) == true
      if hit { target = key }
      card.fade(!ended && hit ? 0.6 : 1)
    }
    if ended, let target { _ = move(id, before: target) }
  }
  private func button(_ kind: QueuedMessageAction, msg: QueuedMessage, in values: NativeViewContext)
    -> NativeView
  {
    let (title, id) = (kind.title(in: values.locale), kind.identifier(for: msg.id))
    let help = kind.help(running: isRunning, locale: values.locale)
    let run = { [weak self] in self?.perform(kind, id: msg.id) }
    #if os(macOS)
      let btn = MacDecisionButton(frame: .zero)
      (btn.secondary, btn.controlSize, btn.imageScaling) = (true, .small, .scaleProportionallyDown)
      btn.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
      (btn.contentTintColor, btn.onPress) = (.secondaryLabelColor, { _ in run() })
      btn.identify(id, title: title)
      btn.imagePosition = kind.symbol == nil ? .noImage : .imageLeading
      btn.image = kind.symbol.flatMap {
        NativeImage.symbol($0, pointSize: NSFont.smallSystemFontSize)
      }
    #else
      let btn = NativeButton("")
      btn.setSymbolTint(.secondaryLabel)
      btn.onPress = run
      let size = values.font(.subheadline).pointSize
      var cfg = UIButton.Configuration.plain()
      (cfg.title, cfg.image) = (title, kind.symbol.flatMap { UIImage(systemName: $0) })
      (cfg.imagePadding, cfg.contentInsets) = (Gap.extraSmall, .zero)
      cfg.preferredSymbolConfigurationForImage = .init(pointSize: size, weight: .regular)
      cfg.titleTextAttributesTransformer = .init {
        var attrs = $0
        attrs.font = .systemFont(ofSize: size)
        return attrs
      }
      btn.configuration = cfg
    #endif
    btn.configureAccessibility(id: id, label: title, help: help)
    btn.setToolTip(help)
    btn.isEnabled = values.isEnabled
    let fit = btn.intrinsicContentSize
    return SizedContent(
      btn, width: fit.width + 4, height: max(platformValue(mac: 22, ios: 44), fit.height))
  }
  private func perform(_ action: QueuedMessageAction, id: String) {
    guard let msg = queue.first(where: { $0.id == id }), msg.state != .sending else { return }
    switch action {
    case .edit:
      guard actions.editQueued != nil else { return }
      (editing, draft.value) = (id, msg.text)
      rebuild()
      cards[id]?.content = editor(msg)
    case .sendNow, .retry: if controls(for: msg).contains(action) { actions.sendQueuedNow?(msg) }
    case .remove: actions.removeQueued?(msg)
    case .cancel, .save:
      guard editing == id, action == .cancel || canSave(msg) else { return }
      let text = draft.value.trimmed
      editing = nil
      rebuild()
      if action == .save { actions.editQueued?(msg, text) }
    }
  }
  private func editor(_ msg: QueuedMessage) -> NativeView {
    let field = ContentField("Queued message", text: draft, lines: 1...6, in: ctx)
    field.onSubmit = { [weak self] in self?.perform(.save, id: msg.id) }
    field.keyPressed = { [weak self] key in
      guard key == .cancel else { return false }
      self?.perform(.cancel, id: msg.id)
      return true
    }
    field.focusWhenShown()
    let saveBtn = observing(
      { [weak self] in self?.canSave(msg) ?? false },
      { [weak self] ok in
        self.map { $0.button(.save, msg: msg, in: $0.ctx.setting(\.isEnabled, ok)) }
      })
    let btns = hRow([button(.cancel, msg: msg, in: ctx), saveBtn])
    let pair = ContentPair(
      field.named("queued-editor-\(msg.id)"), btns, minimumLeading: 144, spacing: Gap.small)
    return composerCard(pair, in: ctx)
  }
  private func canSave(_ msg: QueuedMessage) -> Bool {
    !draft.value.trimmed.isEmpty || !msg.files.isEmpty || !msg.mentions.isEmpty
  }
  private func status(_ state: QueuedMessage.State) -> NativeView? {
    switch state {
    case .queued: nil
    case .sending:
      hRow(Gap.extraSmall, [inspectorSpinner(compact: true), ctx.formDetail("Sending")])
    case .waitingForHost: ctx.formDetail("Waiting for host")
    case .failed(let msg):
      ctx.note("Send failed", "exclamationmark.circle", color: ctx.tint(Theme.failure))
        .composerMeta(label: "Send failed, \(msg)", help: msg)
    }
  }
  private func extras(_ msg: QueuedMessage) -> NativeView? {
    var items: [NativeView] = []
    if let first = msg.files.first {
      let names = msg.files.map(\.name)
      let title = first.name + (names.count > 1 ? " +\(names.count - 1)" : "")
      let icon = msg.files.allSatisfy(\.isImage) ? "photo" : "paperclip"
      let meta = ctx.note(title, icon).composerMeta(
        id: "queued-attachments-\(msg.id)", label: "Attached \(names.joined(separator: ", "))",
        help: names.joined(separator: "\n"))
      items.append(meta)
    }
    for path in msg.mentions {
      items.append(ctx.note(path, path.hasSuffix("/") ? "folder" : "doc"))
    }
    return items.isEmpty ? nil : FlowLayout(spacing: Gap.small, views: items)
  }
}
enum QueuedMessageAction: Hashable {
  case edit, sendNow, retry, remove, save, cancel
  private typealias Spec = (
    symbol: String?, title: String.LocalizationValue, help: String.LocalizationValue?, id: String
  )
  private var spec: Spec {
    switch self {
    case .edit: ("pencil", "Edit", "Edit this queued message", "edit")
    case .sendNow: ("arrow.up", "Send now", nil, "send-now")
    case .retry: ("arrow.up", "Retry", "Send this message again", "send-now")
    case .remove: ("xmark", "Remove", "Remove from the queue", "remove")
    case .save: (nil, "Save", nil, "edit-save")
    case .cancel: (nil, "Cancel", nil, "edit-cancel")
    }
  }
  var symbol: String? { spec.symbol }
  func title(in locale: Locale) -> String { String(localized: spec.title, locale: locale) }
  func identifier(for id: String) -> String { "queued-\(spec.id)-\(id)" }
  func help(running: Bool, locale: Locale) -> String {
    let key = self == .sendNow && running ? "Send now and steer the running turn" : spec.help
    return key.map { String(localized: $0, locale: locale) } ?? title(in: locale)
  }
}
final class QueuedMessageHandle: NativeSlot {
  private weak var queueStack: NativeStack?
  private let change: (CGPoint?, Bool) -> Void
  init(in queueStack: NativeStack, change: @escaping (CGPoint?, Bool) -> Void) {
    (self.queueStack, self.change) = (queueStack, change)
    super.init(frame: .zero)
    content = SizedContent(contentIcon("line.3.horizontal", size: 13), width: 24, height: 24)
    composerMeta(label: "Reorder", help: "Drag to reorder")
    addGestureRecognizer(ComposerPanGesture(target: self, action: #selector(dragged(_:))))
  }
  @objc private func dragged(_ gesture: ComposerPanGesture) {
    guard let queueStack else { return }
    switch gesture.state {
    case .began, .changed: change(gesture.location(in: queueStack), false)
    case .ended: change(gesture.location(in: queueStack), true)
    default: change(nil, true)
    }
  }
}
