import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct QueueStrip {
  let queue: [QueuedMessage]
  let isRunning: Bool
  let canSteer: Bool
  let actions: ComposerExtraActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let host = QueueStripHost(frame: .zero)
    host.apply(self, in: context)
    return host
  }

  fileprivate func canReorder(_ message: QueuedMessage) -> Bool {
    actions.moveQueued != nil && queue.count > 1 && message.state != .sending
  }

  /// Moves the dragged message `id` to just before `target` (after it when dragged downward).
  fileprivate func move(_ id: String, before target: String) -> Bool {
    guard let move = actions.moveQueued,
      let change = Self.reorder(queue, moving: id, before: target)
    else { return false }
    move(IndexSet([change.from]), change.to)
    return true
  }

  /// Where a dragged message goes: `nil` when it is the target, gone, or already sending.
  static func reorder(
    _ queue: [QueuedMessage], moving id: String, before target: String
  ) -> (from: Int, to: Int)? {
    guard id != target, let from = queue.firstIndex(where: { $0.id == id }),
      let to = queue.firstIndex(where: { $0.id == target }), queue[from].state != .sending
    else { return nil }
    return (from, from < to ? to + 1 : to)
  }

  fileprivate func controls(for message: QueuedMessage) -> [QueuedMessageAction] {
    guard message.state != .sending else { return [] }
    var controls = [QueuedMessageAction]()
    if actions.editQueued != nil { controls.append(.edit) }
    if actions.sendQueuedNow != nil {
      switch message.state {
      case .failed: controls.append(.retry)
      case .queued where !isRunning || canSteer: controls.append(.sendNow)
      default: break
      }
    }
    if actions.removeQueued != nil { controls.append(.remove) }
    return controls
  }

}

final class QueueStripHost: NativeSlot {
  private let stack = NativeStack(spacing: Theme.Spacing.extraSmall)
  private let header = NativeSlot(frame: .zero)
  private var cards: [String: NativeSlot] = [:]
  private var model: QueueStrip?
  private var context = NativeViewContext()
  private var editing: String?
  private let draft = NativeValue.local("")

  func apply(_ next: QueueStrip, in context: NativeViewContext) {
    model = next
    self.context = context
    if next.queue.isEmpty {
      cards = [:]
      stack.reset()
      content = nil
      editing = nil
      return
    }
    let title = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: 0))
    title.append(
      contentCaption(ComposerSendIntent.queue.label ?? "Queued", symbol: "clock", in: context))
    title.appendSpace()
    title.append(
      context.formDetail(next.queue.count == 1 ? "1 message" : "\(next.queue.count) messages"))
    header.content = title.named("queue-header")
    var ordered: [NativeView] = [header]
    var current: [String: NativeSlot] = [:]
    for message in next.queue where current[message.id] == nil {
      let card = cards[message.id] ?? NativeSlot(frame: .zero).named("queued-\(message.id)")
      if message.id == editing, message.state == .sending || next.actions.editQueued == nil {
        editing = nil
      }
      if message.id != editing {
        card.content = row(message, model: next)
      }
      current[message.id] = card
      ordered.append(card)
    }
    cards = current
    if let editing, cards[editing] == nil { self.editing = nil }
    stack.setViews(ordered)
    content = stack
  }

  private func row(_ message: QueuedMessage, model: QueueStrip) -> NativeView {
    let controls = model.controls(for: message)
    var items: [NativeView] = []
    if let state = status(message.state) { items.append(state) }
    for kind in controls { items.append(button(kind, message: message, in: context)) }
    let tools = FlowLayout(spacing: Theme.Spacing.small, views: items)
    let summary = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
    if model.canReorder(message) {
      summary.append(
        QueuedMessageHandle(in: stack) { [weak self] point, ended in
          self?.drag(message.id, to: point, ended: ended)
        }.named("queued-handle-\(message.id)"))
    }
    let text = NativeStack(spacing: Theme.Spacing.tiny)
    if !message.text.isEmpty {
      text.append(
        contentLabel(message.text, font: context.font(.callout), lines: 2)
          .named("queued-text-\(message.id)"))
    }
    if let extras = extras(message) { text.append(extras) }
    summary.append(text, share: 1)
    let pair = ContentPair(summary, tools, minimumLeading: 144, spacing: Theme.Spacing.small)
    return ContentMenuHost(surface(pair)) { [weak self] _ in
      self?.menu(for: message, controls: controls) ?? []
    }
  }

  private func menu(for message: QueuedMessage, controls: [QueuedMessageAction]) -> [TabMenuEntry] {
    guard let model else { return [] }
    let locale = context.locale
    var entries: [TabMenuEntry] = controls.map { action in
      .action(
        .init(
          title: action.title(in: locale), symbol: action.symbol,
          identifier: action.identifier(for: message.id),
          help: action.help(running: model.isRunning, locale: locale)
        ) { [weak self] in
          self?.perform(action, id: message.id)
        })
    }
    if model.canReorder(message), let index = model.queue.firstIndex(of: message) {
      for moveUp in [true, false] {
        entries.append(
          .action(
            .init(
              title: moveUp ? "Move Up" : "Move Down",
              symbol: moveUp ? "arrow.up.to.line" : "arrow.down.to.line",
              enabled: moveUp ? index > 0 : index < model.queue.count - 1
            ) { [weak self] in
              guard let model = self?.model,
                let from = model.queue.firstIndex(where: { $0.id == message.id })
              else { return }
              let to = from + (moveUp ? -1 : 1)
              guard model.queue.indices.contains(to) else { return }
              _ = model.move(message.id, before: model.queue[to].id)
            }))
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
    if ended, let target { _ = model?.move(id, before: target) }
  }

  private func surface(_ body: NativeView) -> NativeView {
    let stack = NativeStack(
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      views: [body])
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    return stack
  }

  private func button(
    _ action: QueuedMessageAction, message: QueuedMessage,
    in values: NativeViewContext
  ) -> NativeView {
    QueuedMessageButton(
      kind: action, messageID: message.id, running: model?.isRunning == true,
      press: { [weak self] in
        self?.perform(action, id: message.id)
      }
    ).makeView(in: values)
  }

  private func perform(_ action: QueuedMessageAction, id: String) {
    guard let model, let message = model.queue.first(where: { $0.id == id }),
      message.state != .sending
    else { return }
    switch action {
    case .edit:
      guard model.actions.editQueued != nil else { return }
      editing = id
      draft.value = message.text
      apply(model, in: context)
      cards[id]?.content = editor(message)
    case .sendNow, .retry:
      if model.controls(for: message).contains(action) { model.actions.sendQueuedNow?(message) }
    case .remove: model.actions.removeQueued?(message)
    case .cancel, .save:
      guard editing == id, action == .cancel || canSave(message) else { return }
      let text = draft.value.trimmingCharacters(in: .whitespacesAndNewlines)
      editing = nil
      apply(model, in: context)
      if action == .save { model.actions.editQueued?(message, text) }
    }
  }

  private func editor(_ message: QueuedMessage) -> NativeView {
    let field = ContentField("Queued message", text: draft, lines: 1...6, in: context)
    field.onSubmit = { [weak self] in self?.perform(.save, id: message.id) }
    field.keyPressed = { [weak self] key in
      guard key == .cancel else { return false }
      self?.perform(.cancel, id: message.id)
      return true
    }
    field.focusWhenShown()
    let actions = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    actions.append(button(.cancel, message: message, in: context))
    actions.append(
      ObservedContent(
        reading: { [weak self] in self?.canSave(message) ?? false },
        render: { [weak self] enabled in
          guard let self else { return nil }
          return self.button(
            .save, message: message, in: self.context.setting(\.isEnabled, enabled))
        }))
    return surface(
      ContentPair(
        field.named("queued-editor-\(message.id)"), actions,
        minimumLeading: 144, spacing: Theme.Spacing.small))
  }

  private func canSave(_ message: QueuedMessage) -> Bool {
    !draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !message.files.isEmpty || !message.mentions.isEmpty
  }

  private func status(_ state: QueuedMessage.State) -> NativeView? {
    switch state {
    case .queued: return nil
    case .sending:
      return NativeStack(
        .horizontal, spacing: Theme.Spacing.extraSmall,
        views: [
          inspectorSpinner(compact: true), context.formDetail("Sending"),
        ])
    case .waitingForHost: return context.formDetail("Waiting for host")
    case .failed(let message):
      let failure = contentCaption(
        "Send failed", symbol: "exclamationmark.circle", in: context,
        color: Theme.failure.resolve(in: context))
      failure.explain(message)
      failure.describeContent("Send failed, \(message)")
      return failure
    }
  }

  private func extras(_ message: QueuedMessage) -> NativeView? {
    var items: [NativeView] = []
    if let first = message.files.first {
      let names = message.files.map(\.name)
      let title = first.name + (names.count > 1 ? " +\(names.count - 1)" : "")
      let label = contentCaption(
        title, symbol: message.files.allSatisfy(\.isImage) ? "photo" : "paperclip",
        in: context)
      label.explain(names.joined(separator: "\n"))
      label.describeContent("Attached \(names.joined(separator: ", "))")
      items.append(label.named("queued-attachments-\(message.id)"))
    }
    for path in message.mentions {
      items.append(
        contentCaption(path, symbol: path.hasSuffix("/") ? "folder" : "doc", in: context))
    }
    return items.isEmpty ? nil : FlowLayout(spacing: Theme.Spacing.small, views: items)
  }
}
