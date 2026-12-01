import SwiftUI

/// Messages waiting for the running turn to end, in send order, under "Queued · after this turn",
/// each with the files and `@` paths it carries. Each has labelled Edit, Send now (steers the running turn; Retry after a failure) and Remove
/// actions, always visible. Editing happens in place, so the draft below is never replaced; Esc
/// cancels the edit only. The handle drags a message to another place in the order; the context
/// menu moves it up or down.
struct QueueStrip: View {
  let queue: [QueuedMessage]
  let isRunning: Bool
  let canSteer: Bool
  let actions: ComposerExtraActions

  @Environment(\.locale) private var locale
  @State private var editingID: String?
  @State private var editText = ""
  @FocusState private var isEditorFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.extraSmall) {
      HStack(spacing: Theme.Spacing.extraSmall) {
        Image(systemName: "clock").accessibilityHidden(true)
        Text(ComposerSendIntent.queue.label ?? "Queued")
        Spacer(minLength: 0)
        Text(queue.count == 1 ? "1 message" : "\(queue.count) messages")
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .padding(.horizontal, Theme.Spacing.medium)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("queue-header")
      ForEach(queue) { message in
        Group {
          if editingID == message.id {
            editor(message)
          } else {
            row(message)
          }
        }
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.vertical, Theme.Spacing.small)
        .cardSurface(cornerRadius: Theme.Radius.medium)
        .dropDestination(for: String.self) { ids, _ in
          guard let id = ids.first else { return false }
          return move(id, before: message.id)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queued-\(message.id)")
      }
    }
  }

  private func row(_ message: QueuedMessage) -> some View {
    let controls = controls(for: message)
    return QueuedMessageLayout(spacing: Theme.Spacing.small) {
      messageSummary(message)
      FlowLayout(spacing: Theme.Spacing.small) {
        stateLabel(message.state)
        ForEach(controls, id: \.self) { kind in
          QueuedMessageButton(kind: kind, messageID: message.id, running: isRunning) {
            perform(kind, for: message)
          }
        }
      }
    }
    .labelStyle(.titleAndIcon)
    .controlSize(.small)
    .tint(.secondary)
    .contextMenu {
      ForEach(controls, id: \.self) { kind in
        Button {
          perform(kind, for: message)
        } label: {
          Label {
            Text(kind.title(in: locale))
          } icon: {
            if let symbol = kind.symbol { Image(systemName: symbol) }
          }
        }
        .help(kind.help(running: isRunning, locale: locale))
        .accessibilityIdentifier(kind.identifier(for: message.id))
      }
      if canReorder(message), let index = queue.firstIndex(of: message) {
        Button("Move Up", systemImage: "arrow.up.to.line") {
          actions.moveQueued?(IndexSet([index]), index - 1)
        }
        .disabled(index == 0)
        Button("Move Down", systemImage: "arrow.down.to.line") {
          actions.moveQueued?(IndexSet([index]), index + 2)
        }
        .disabled(index == queue.count - 1)
      }
    }
  }

  private func messageSummary(_ message: QueuedMessage) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
      if canReorder(message) {
        Image(systemName: "line.3.horizontal")
          .foregroundStyle(.tertiary)
          .help("Drag to reorder")
          .draggable(message.id) {
            Text(message.text).lineLimit(1).padding(Theme.Spacing.small)
          }
          .accessibilityLabel("Reorder")
          .accessibilityIdentifier("queued-handle-\(message.id)")
      }
      VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
        if !message.text.isEmpty {
          Text(message.text).font(.callout).lineLimit(2)
            .accessibilityIdentifier("queued-text-\(message.id)")
        }
        QueuedExtras(message: message)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func canReorder(_ message: QueuedMessage) -> Bool {
    actions.moveQueued != nil && queue.count > 1 && message.state != .sending
  }

  /// Moves the dragged message `id` to just before `target` (after it when dragged downward).
  private func move(_ id: String, before target: String) -> Bool {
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

  private func controls(for message: QueuedMessage) -> [QueuedMessageAction] {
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

  private func perform(_ control: QueuedMessageAction, for message: QueuedMessage) {
    switch control {
    case .edit: beginEditing(message)
    case .sendNow, .retry: actions.sendQueuedNow?(message)
    case .remove: actions.removeQueued?(message)
    case .cancel: cancelEditing()
    case .save: save(message)
    }
  }

  private func editor(_ message: QueuedMessage) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
      TextField("Queued message", text: $editText, axis: .vertical)
        .textFieldStyle(.plain)
        .font(.callout)
        .lineLimit(1...6)
        .focused($isEditorFocused)
        .onSubmit { save(message) }
        .onKeyPress(.escape) {
          cancelEditing()
          return .handled
        }
        .accessibilityIdentifier("queued-editor-\(message.id)")
      QueuedMessageButton(kind: .cancel, messageID: message.id, running: isRunning) {
        cancelEditing()
      }
      QueuedMessageButton(kind: .save, messageID: message.id, running: isRunning) {
        save(message)
      }
      .disabled(!canSave(message))
    }
    .buttonStyle(.borderless)
    .controlSize(.small)
  }

  @ViewBuilder
  private func stateLabel(_ state: QueuedMessage.State) -> some View {
    switch state {
    case .queued:
      EmptyView()
    case .sending:
      HStack(spacing: Theme.Spacing.extraSmall) {
        ProgressView().controlSize(.mini)
        Text("Sending")
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    case .waitingForHost:
      Text("Waiting for host").font(.caption).foregroundStyle(.secondary)
    case .failed(let message):
      Label("Send failed", systemImage: "exclamationmark.circle")
        .font(.caption)
        .foregroundStyle(Theme.failure)
        .help(message)
        .accessibilityValue(message)
    }
  }

  private func beginEditing(_ message: QueuedMessage) {
    editText = message.text
    editingID = message.id
    isEditorFocused = true
  }

  private func cancelEditing() {
    editingID = nil
    editText = ""
  }

  /// Blank text is fine while files or paths are the message.
  private func canSave(_ message: QueuedMessage) -> Bool {
    !editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !message.files.isEmpty
      || !message.mentions.isEmpty
  }

  private func save(_ message: QueuedMessage) {
    guard canSave(message) else { return }
    actions.editQueued?(message, editText.trimmingCharacters(in: .whitespacesAndNewlines))
    cancelEditing()
  }
}

/// A queued message's files (the first name, then how many more, as on the web) and its `@`
/// paths.
private struct QueuedExtras: View {
  let message: QueuedMessage

  var body: some View {
    if !message.files.isEmpty || !message.mentions.isEmpty {
      HStack(spacing: Theme.Spacing.small) {
        if let first = message.files.first {
          let names = message.files.map(\.name)
          Label {
            HStack(spacing: Theme.Spacing.extraSmall) {
              Text(first.name).lineLimit(1).truncationMode(.middle)
              if names.count > 1 { Text("+\(names.count - 1)").monospacedDigit() }
            }
          } icon: {
            Image(systemName: message.files.allSatisfy(\.isImage) ? "photo" : "paperclip")
          }
          .help(names.joined(separator: "\n"))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Attached \(names.joined(separator: ", "))")
          .accessibilityIdentifier("queued-attachments-\(message.id)")
        }
        ForEach(message.mentions, id: \.self) { path in
          Label(path, systemImage: path.hasSuffix("/") ? "folder" : "doc")
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
}
