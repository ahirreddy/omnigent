public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A single destination-first form for whole sessions, response forks and directory recovery.
public struct ForkSheet {
  /// The session menu and transcript use the same form size.
  public static let preferredSize = CGSize(width: 512, height: 540)

  fileprivate let state: ForkViewState
  fileprivate let actions: ForkActions

  /// Creates the dialog.
  /// - Parameters:
  ///   - state: Choices.
  ///   - actions: Fork and cancel.
  public init(state: ForkViewState, actions: ForkActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the form for cloning, forking or continuing the session.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = ForkSheetContent(self, in: context)
    return view
  }

  /// Refreshes the choices and validation messages in the displayed form.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ForkSheetContent)?.show(self, in: context)
  }
}

private final class ForkSheetContent: NativeLayoutView {
  private var state: ForkViewState
  private var actions: ForkActions
  private var context: NativeViewContext
  @NativeValue private var choices: ForkChoices
  private let sheet = InspectorFormSheet(frame: .zero)
  private let setup = NativeSlot()
  private let directory = NativeSlot()
  private let field: ContentField
  private let recent = NativeSlot()
  private let browse = NativeSlot()
  private let options: ForkOptionsContent
  private let selection = NativeObservation()
  private let validation = NativeObservation()
  private var reported: ForkSelection?
  private var browser: NativeSheet?

  init(_ input: ForkSheet, in context: NativeViewContext) {
    state = input.state
    actions = input.actions
    self.context = context
    let binding = NativeValue<ForkChoices>.local(input.state.initialChoices)
    _choices = binding
    field = ContentField("Directory", text: binding.directory, in: context)
    options = ForkOptionsContent(
      choices: binding, namePlaceholder: state.namePlaceholder, in: context)
    super.init(frame: .zero)
    identify("fork-sheet")
    field.field.identify("fork-directory")
    field.field.describeContent("Directory")
    field.setVerbatim()
    field.setFont(.monospacedSystemFont(ofSize: context.font(.body).pointSize, weight: .regular))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(field, share: 1)
    row.append(recent)
    row.append(browse)
    directory.content = context.stackedField("Directory", row)
    sheet.fields.append(setup)
    sheet.fields.append(options)
    addSubview(sheet)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        self.reportSelection()
      } else {
        self.reported = nil
        self.actions.disappeared?()
      }
    }
    show(input, in: context)
    selection.bind {
      ChoiceSelection(binding.value)
    } update: { [weak self] _ in
      guard let self else { return }
      self.reportSelection()
      self.refresh()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Text edits must not remount the pickers or the editor with keyboard focus.
  private struct ChoiceSelection: Equatable {
    let destination: ForkSelection
    let model: String?
    let approvalMode: String?

    init(_ choices: ForkChoices) {
      destination = choices.selection
      model = choices.model
      approvalMode = choices.approvalMode
    }
  }

  func show(_ input: ForkSheet, in context: NativeViewContext) {
    let changed = state.id != input.state.id
    let waiting =
      state.isLoadingCatalog
      || (state.options.hosts.isEmpty && !state.options.offersSandbox)
    state = input.state
    actions = input.actions
    self.context = context
    if changed {
      browser?.dismiss()
      choices = state.initialChoices
      options.expanded.value = false
      reported = nil
    } else if waiting, !state.isLoadingCatalog,
      !state.options.hosts.isEmpty || state.options.offersSandbox
    {
      var initial = state.initialChoices
      initial.title = choices.title
      if choices.selection == initial.selection {
        initial.directory = choices.directory
        initial.branch = choices.branch
      }
      choices = initial
    }
    sheet.title(state.title, in: context)
    reportSelection()
    refresh()
  }

  private func reportSelection() {
    guard contentIsAttached, !state.isLoadingCatalog, !state.isForking else { return }
    let next = choices.selection
    guard next != reported else { return }
    let differentHost =
      reported?.hostID != next.hostID || reported?.isSandbox != next.isSandbox
      || reported?.provider != next.provider
    if differentHost { browser?.dismiss() }
    reported = next
    actions.selectionChanged?(next)
    if next.isSandbox && differentHost { actions.sandboxSelected?(next.provider) }
  }

  private var startsInDirectory: Bool { state.needsDestination && !choices.isSandbox }

  private var primaryDirectory: Bool {
    state.kind == .anotherDirectory || choices.hostID != state.options.sourceHostID
      || state.directory.isEmpty
  }

  private func refresh() {
    var enabled = context
    enabled.presentationAnchor = self
    enabled.isEnabled = context.isEnabled && !state.isForking && !state.isLoadingCatalog
    setup.isHidden = state.kind != .anotherDirectory
    if !setup.isHidden {
      setup.content = enabled.formDetail(
        "Choose an existing directory for the copy. Files from the missing workspace won’t be restored."
      ).named("fork-another-directory-description")
    }
    let binding = $choices
    let agent = NativeValue(
      get: { binding.value.agentID }, set: { binding.value.selectAgent($0) })
    options.agent.content = enabled.formChoice(
      "Agent", selection: agent, options: state.agents.map { ($0.id, $0.name) },
      identifier: "fork-agent", stacked: true)
    let input = ForkOptionsSections(
      options: state.options, actions: actions, startsOnHost: startsInDirectory,
      harness: state.agents.first { $0.id == choices.agentID }?.harness, choices: binding,
      originalAgentID: state.agentID, originalDirectory: state.directory,
      isRecovery: state.kind == .anotherDirectory, needsDestination: state.needsDestination)
    options.show(input, in: enabled)
    directory.isHidden = !startsInDirectory
    field.setEditable(enabled.isEnabled)
    options.placeDirectory(directory, primary: primaryDirectory)
    if startsInDirectory { directoryActions(in: enabled) }
    if state.rejectedDirectory == choices.directory && !primaryDirectory {
      options.expanded.value = true
    }
    validation.bind { [weak self] in
      self?.validationMessage
    } update: { [weak self] message in
      guard let self, let message else { return }
      self.feedback(message)
    }
  }

  private struct ValidationMessage: Equatable {
    let blocker: String?
    let error: String?
  }

  private var validationMessage: ValidationMessage {
    let relevant = state.rejectedDirectory == nil || state.rejectedDirectory == choices.directory
    return ValidationMessage(
      blocker: state.startProblem(choices), error: relevant ? state.errorMessage : nil)
  }

  private func feedback(_ message: ValidationMessage) {
    let footer = NativeStack()
    let status: NativeView?
    if state.isCreating {
      status = context.formDetail("Creating the copy… You can close this window and keep working.")
    } else if state.isCheckingDirectory {
      status = context.formDetail("Checking the directory…")
    } else if let error = message.error {
      status = contentCaption(
        error, symbol: "exclamationmark.triangle.fill", in: context,
        color: Theme.failure.resolve(in: context)
      ).named("fork-error")
    } else if let problem = message.blocker,
      !(choices.isSandbox && (state.options.isCheckingBranches || state.options.isLoadingModels))
    {
      status = context.formDetail(problem).named("fork-recovery-problem")
    } else {
      status = nil
    }
    if let status {
      footer.append(
        NativeStack(
          insets: .init(
            top: Theme.Spacing.medium, leading: Theme.Spacing.large, trailing: Theme.Spacing.large),
          views: [status]))
    }
    footer.append(bar(problem: message.blocker))
    sheet.actions.content = footer
  }

  private func bar(problem: String?) -> NativeView {
    let cancel = InspectorFormSheet.action(
      state.isCreating ? "Close" : "Cancel", id: "fork-cancel", cancel: true,
      in: context, perform: actions.cancel)
    let recovery = state.kind == .anotherDirectory
    let title = recovery ? "Continue" : (state.needsDestination ? "Clone & start" : "Clone")
    let id = recovery ? "fork-continue" : "fork-clone"
    let commit = InspectorFormSheet.action(
      title, id: id, primary: true, in: context,
      perform: { [weak self] in
        guard let self, !state.isForking, state.startProblem(choices) == nil else { return }
        var submitted = choices
        submitted.start = state.needsDestination
        actions.forkWith(submitted)
      })
    commit.isEnabled = context.isEnabled && !state.isForking && problem == nil
    commit.explain(problem)
    #if os(macOS)
      let row = InspectorFormSheet.strip()
      row.appendSpace()
      if state.isForking { row.append(inspectorSpinner(compact: true)) }
      row.append(cancel)
      row.append(commit)
      return row
    #else
      commit.configuration?.showsActivityIndicator = state.isForking
      let actions = NativeStack(
        spacing: Theme.Spacing.small,
        insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium))
      actions.append(commit, fixed: 44)
      actions.append(cancel, fixed: 44)
      return actions
    #endif
  }
}

extension ForkSheetContent {
  private func directoryActions(in context: NativeViewContext) {
    recent.isHidden = state.recentDirectories.isEmpty
    if !recent.isHidden {
      recent.content = contentMenu(
        "Recent directories", symbol: "clock", in: context
      ) { [weak self] in
        guard let self else { return [] }
        return self.state.recentDirectories.map { path in
          .action(.init(title: path) { [weak self] in self?.choices.directory = path })
        }
      }.named("fork-recent-directories")
    }
    browse.isHidden = actions.browse == nil
    if let load = actions.browse {
      let button = ContentAction(
        "Browse Folders…", symbol: "folder", iconOnly: true,
        in: context
      ) { [weak self] in
        guard let self else { return }
        var anchor = context
        anchor.presentationAnchor = self
        let host = self.choices.hostID
        let path = self.choices.directory
        self.browser = anchor.presentSheet("Browse Folders", showsDone: false) { sheet in
          FolderBrowserView(
            initialPath: path.isEmpty ? nil : path, load: { await load(host, $0) },
            choose: { [weak self] path in
              self?.choices.directory = path
              sheet.dismiss()
            }, cancel: sheet.dismiss
          ).makeView(in: sheet)
        }
      }
      button.explain("Browse the host's folders")
      browse.content = button.named("fork-browse-folders")
    }
  }
}
