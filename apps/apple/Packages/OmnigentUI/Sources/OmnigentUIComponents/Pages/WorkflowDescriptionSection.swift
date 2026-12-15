import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// An in-flight edit survives proposal and status updates to the same workflow.
final class WorkflowDescriptionSection: NativeSlot {
  private var expanded = false
  private var editing: WorkflowDescriptionEditor?
  private var input: WorkflowDetailView?
  private var context = NativeViewContext()

  func show(_ source: WorkflowDetailView, in context: NativeViewContext) {
    if input?.state.id != source.state.id {
      editing = nil
      expanded = false
    }
    input = source
    self.context = context
    if let editing, !source.state.isReadOnly, let save = source.actions.saveDescription {
      editing.saveDescription = save
      return
    }
    editing = nil
    showSummary()
  }

  private func showSummary() {
    guard let input else { return }
    let state = input.state
    let long =
      state.description.count > 240
      || state.description.split(separator: "\n", omittingEmptySubsequences: false).count > 3
    let heading = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    if state.proposedDescription == nil, long {
      let toggle = ContentAction(
        "Description", symbol: expanded ? "chevron.down" : "chevron.forward", in: context
      ) { [weak self] in
        self?.expanded.toggle()
        self?.showSummary()
      }
      #if os(macOS)
        toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      #else
        toggle.accessibilityValue = expanded ? "Expanded" : "Collapsed"
      #endif
      heading.append(toggle.named("workflow-detail-description-toggle"))
    } else {
      heading.append(context.formHeading("Description"))
    }
    if !state.isReadOnly, input.actions.saveDescription != nil {
      let edit = ContentAction(
        "Edit description", symbol: "pencil", iconOnly: true, in: context
      ) { [weak self] in
        self?.edit()
      }
      heading.append(edit.named("workflow-detail-edit-description"))
    }
    let body = NativeStack(spacing: Theme.Spacing.small, views: [heading])
    if let proposal = state.proposedDescription {
      body.append(choices(state, proposed: proposal))
    } else {
      let text = reviewText(state.description, font: context.font(.body))
      #if os(macOS)
        (text as? NSTextField)?.maximumNumberOfLines = expanded ? 0 : 3
      #else
        (text as? UITextView)?.textContainer.maximumNumberOfLines = expanded ? 0 : 3
      #endif
      body.append(text.named("workflow-detail-description"))
    }
    content = body
  }

  private func choices(_ state: WorkflowDetailState, proposed: String) -> NativeView {
    let compact = context.layoutWidth == .compact
    let cards = NativeStack(
      compact ? .vertical : .horizontal, spacing: Theme.Spacing.medium, alignment: .fill)
    cards.describeContent("Description")
    cards.append(
      choice(
        "Keep current", text: state.description, proposed: false,
        chosen: !state.usesProposedDescription), share: compact ? 0 : 1)
    cards.append(
      choice(
        "Use proposed", text: proposed, proposed: true,
        chosen: state.usesProposedDescription), share: compact ? 0 : 1)
    return cards
  }

  private func choice(_ title: String, text: String, proposed: Bool, chosen: Bool) -> NativeView {
    let name = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    name.append(context.formDetail(title), share: 1)
    name.append(
      contentIcon(
        chosen ? "checkmark.circle.fill" : "circle",
        color: chosen ? context.controlAccent : .secondaryText))
    let card = NativeStack(
      spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.medium),
      views: [name, contentLabel(text, font: context.font(.callout))])
    card.backdrop = AutomationStyle.card(in: context, highlighted: chosen)
    let action = PressableContent(card, label: "\(title), \(text)", in: context) { [weak self] in
      self?.input?.actions.chooseProposedDescription?(proposed)
    }
    #if os(macOS)
      action.button.setAccessibilitySelected(chosen)
    #else
      if chosen { action.button.accessibilityTraits.insert(.selected) }
    #endif
    action.button.identify(
      proposed ? "workflow-detail-use-proposed-description" : "workflow-detail-keep-description")
    return action
  }

  private func edit() {
    guard let input, let save = input.actions.saveDescription else { return }
    let state = input.state
    let proposal = state.usesProposedDescription ? state.proposedDescription : nil
    let editor = WorkflowDescriptionEditor(proposal ?? state.description, save: save, in: context)
    editor.close = { [weak self] in
      self?.editing = nil
      self?.showSummary()
    }
    editing = editor
    content = editor
  }
}

private final class WorkflowDescriptionEditor: NativeSlot {
  typealias Save = @MainActor (String) async -> String?
  var saveDescription: Save
  var close: (@MainActor () -> Void)?
  private let start: String
  private let draft: NativeValue<String>
  private let context: NativeViewContext
  private let editor: ContentField
  private let error = NativeSlot()
  private let saving = NativeValue.local(false)
  private let validation = NativeObservation()

  init(_ start: String, save: @escaping Save, in context: NativeViewContext) {
    let draft = NativeValue.local(start)
    self.draft = draft
    self.start = start
    self.context = context
    self.saveDescription = save
    self.editor = ContentField(
      "Workflow description",
      text: .init(
        get: { draft.value },
        set: {
          draft.value = String($0.prefix(NewWorkflowSheet.descriptionLimit))
        }), lines: 4...12, in: context)
    super.init(frame: .zero)
    editor.identifyEditor("workflow-description-editor")
    editor.keyPressed = { [weak self] key in
      guard key == .cancel else { return false }
      self?.cancel()
      return true
    }
    editor.focusWhenShown()
    error.isHidden = true
    content = NativeStack(
      spacing: Theme.Spacing.small,
      views: [context.formHeading("Description"), editor, error, buttons()])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func buttons() -> NativeView {
    let save = ContentAction("Save", in: context) { [weak self] in self?.save() }.pageButton(
      primary: true)
    let cancel = ContentAction("Cancel", in: context) { [weak self] in self?.cancel() }.pageButton()
    let spinner = inspectorSpinner()
    #if os(macOS)
      save.keyEquivalent = "\r"
      save.keyEquivalentModifierMask = [.command]
    #endif
    validation.observe { [weak self] in
      guard let self else { return }
      let enabled = !self.saving.value && self.context.isEnabled
      cancel.isEnabled = enabled
      save.isEnabled = enabled && !self.trimmed.isEmpty
      spinner.isHidden = !self.saving.value
      self.editor.setEditable(enabled)
      self.invalidateMeasurement()
    }
    return NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      views: [
        save.named("workflow-description-save"), cancel.named("workflow-description-cancel"),
        spinner,
      ])
  }

  private var trimmed: String { draft.value.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func cancel() {
    guard !saving.value, let close else { return }
    if trimmed == start.trimmingCharacters(in: .whitespacesAndNewlines) {
      close()
    } else {
      context.confirm(
        "Discard your description changes?", message: "", accept: "Discard Changes",
        destructive: true, action: close)
    }
  }

  private func save() {
    guard !saving.value, !trimmed.isEmpty else { return }
    saving.value = true
    error.isHidden = true
    let text = draft.value
    Task { [weak self, saveDescription] in
      let failure = await saveDescription(text)
      guard let self else { return }
      self.saving.value = false
      guard let failure else {
        self.close?()
        return
      }
      self.error.content = contentLabel(
        "Couldn’t save the description. \(failure)",
        font: self.context.font(.callout), color: .systemRed
      ).named("workflow-description-error")
      self.error.isHidden = false
      self.editor.setEditable(true)
      self.editor.focus()
    }
  }

  #if os(iOS)
    override var keyCommands: [UIKeyCommand] {
      [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(saveFromKeyboard))]
    }
    @objc private func saveFromKeyboard() { save() }
  #endif
}

struct WorkflowAutomationRow {
  let row: WorkflowAutomationRowState
  let open: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let name = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    name.append(contentLabel(row.name, font: context.font(.body), lines: 1))
    if row.isPaused { name.append(inspectorBadge("Paused", in: context)) }
    let schedule = NativeStack(.horizontal, spacing: 0, views: [context.formDetail(row.schedule)])
    if let last = row.lastRun {
      schedule.append(context.formDetail(" · "))
      schedule.append(
        context.formDetail(last, color: row.lastRunFailed ? .systemRed : .secondaryText))
    }
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(Theme.Spacing.small), alignment: .start)
    line.append(contentIcon("clock"), fixed: 20)
    line.append(NativeStack(spacing: Theme.Spacing.tiny, views: [name, schedule]), share: 1)
    let action = PressableContent(
      line, label: "\(row.name), \(row.schedule)", in: context, action: open)
    action.button.identify("workflow-automation-\(row.id)")
    return action
  }
}
