import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Destination-first form for cloning, forking, or recovering a session.
public struct ForkSheet {
  /// Preferred sheet dimensions shared by the session menu and transcript.
  public static let preferredSize = CGSize(width: 512, height: 540)
  fileprivate let state: ForkViewState
  fileprivate let actions: ForkActions

  /// Creates the fork dialog.
  public init(state: ForkViewState, actions: ForkActions) {
    (self.state, self.actions) = (state, actions)
  }

  /// Builds the form for cloning, forking or continuing the session.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ForkSheetContent(self, in: context)
  }

  /// Refreshes the choices and validation messages in the displayed form.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ForkSheetContent)?.show(self, in: context)
  }
}

private final class ForkSheetContent: NativeLayoutView {
  private static let sandboxTag = "\u{0}sandbox:"
  private var state: ForkViewState
  private var actions: ForkActions
  private var context: NativeViewContext
  @NativeValue private var choices: ForkChoices
  private let expanded = NativeValue<Bool>.local(false)
  private let sheet = InspectorFormSheet(frame: .zero)
  private let setup = NativeSlot()
  private let host = NativeSlot()
  private let primaryDirectory = NativeSlot()
  private let advancedDirectory = NativeSlot()
  private let recoveryBranch = NativeSlot()
  private let advancedBranch = NativeSlot()
  private let agent = NativeSlot()
  private let running = NativeSlot()
  private let profile = NativeSlot()
  private let repositories = NativeSlot()
  private let directory = NativeSlot()
  private let recent = NativeSlot()
  private let browse = NativeSlot()
  private let field: ContentField
  private let titleField: ContentField
  private let branchField: ContentField
  private let branchRow: NativeStack
  private let selection = NativeObservation()
  private let validation = NativeObservation()
  private var reported: ForkSelection?
  private var browser: NativeSheet?
  private var checking = false

  init(_ input: ForkSheet, in context: NativeViewContext) {
    (state, actions, self.context) = (input.state, input.actions, context)
    let binding = NativeValue<ForkChoices>.local(input.state.initialChoices)
    _choices = binding
    field = ContentField("Directory", text: binding.directory, in: context)
    titleField = ContentField(state.namePlaceholder, text: binding.title, in: context)
    branchField = ContentField("feature/my-branch", text: binding.branch, in: context)
    branchRow = NativeStack(
      spacing: Theme.Spacing.small,
      views: [
        context.stackedField("Git worktree (optional)", branchField),
        context.formDetail(
          "Enter a new branch name for a separate worktree. Leave blank to use the directory directly."
        ),
      ])
    super.init(frame: .zero)
    identify("fork-sheet")
    let mono = NativeFont.monospaced(size: context.font(.body).pointSize)
    for (inputField, id, label) in [
      (field, "fork-directory", "Directory"), (branchField, "fork-branch", "Git worktree branch"),
    ] {
      inputField.field.configureAccessibility(id: id, label: label)
      inputField.setVerbatim()
      inputField.setFont(mono)
    }
    titleField.field.configureAccessibility(id: "fork-title", label: "Name")
    let dirRow = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    dirRow.append(field, share: 1)
    dirRow.append(recent)
    dirRow.append(browse)
    directory.content = context.stackedField("Directory", dirRow)
    let advancedEntry = NativeStack(
      spacing: Theme.Spacing.medium,
      views: [
        context.stackedField("Name (optional)", titleField), advancedDirectory, advancedBranch,
      ])
    let advanced = contentDisclosure(
      "Advanced settings", identifier: "fork-advanced", expanded: expanded, in: context
    ) { advancedEntry }
    sheet.fields.setViews([
      setup, host, primaryDirectory, recoveryBranch, agent, running, profile, repositories,
      contentDivider(), advanced,
    ])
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
    selection.bind(
      { ChoiceSelection(binding.value) },
      update: { [weak self] _ in
        self?.reportSelection()
        self?.refresh()
      })
  }

  private struct ChoiceSelection: Equatable {
    let destination: ForkSelection
    let model: String?
    let approvalMode: String?
    init(_ choices: ForkChoices) {
      (destination, model, approvalMode) = (choices.selection, choices.model, choices.approvalMode)
    }
  }

  private struct ValidationMessage: Equatable {
    let blocker: String?
    let error: String?
  }

  func show(_ input: ForkSheet, in context: NativeViewContext) {
    let changed = state.id != input.state.id
    let waiting =
      state.isLoadingCatalog || (state.options.hosts.isEmpty && !state.options.offersSandbox)
    (state, actions, self.context) = (input.state, input.actions, context)
    if changed {
      browser?.dismiss()
      (choices, expanded.value, reported) = (state.initialChoices, false, nil)
    } else if waiting, !state.isLoadingCatalog,
      !state.options.hosts.isEmpty || state.options.offersSandbox
    {
      var initial = state.initialChoices
      initial.title = choices.title
      if choices.selection == initial.selection {
        (initial.directory, initial.branch) = (choices.directory, choices.branch)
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
  private var primaryDir: Bool {
    state.kind == .anotherDirectory || choices.hostID != state.options.sourceHostID
      || state.directory.isEmpty
  }

  private func move(
    _ view: NativeView, to active: NativeSlot, clearing other: NativeSlot, hidden: Bool
  ) {
    other.setOptional(nil)
    (active.content, active.isHidden) = (view, hidden)
  }

  private func refresh() {
    var enabled = context
    enabled.presentationAnchor = self
    enabled.isEnabled = context.isEnabled && !state.isForking && !state.isLoadingCatalog
    let recovery = state.kind == .anotherDirectory
    setup.setOptional(
      recovery
        ? enabled.formDetail(
          "Choose an existing directory for the copy. Files from the missing workspace won’t be restored."
        ).named("fork-another-directory-description")
        : nil)
    let binding = $choices
    agent.content = enabled.formChoice(
      "Agent",
      selection: NativeValue(
        get: { binding.value.agentID }, set: { binding.value.selectAgent($0) }),
      options: state.agents.map { ($0.id, $0.name) }, identifier: "fork-agent", stacked: true)
    host.setOptional(hostChoice(in: enabled))
    for inputField in [field, titleField, branchField] { inputField.setEditable(enabled.isEnabled) }
    directory.isHidden = !startsInDirectory
    move(
      directory, to: primaryDir ? primaryDirectory : advancedDirectory,
      clearing: primaryDir ? advancedDirectory : primaryDirectory, hidden: directory.isHidden)
    move(
      branchRow, to: recovery ? recoveryBranch : advancedBranch,
      clearing: recovery ? advancedBranch : recoveryBranch, hidden: !startsInDirectory)
    running.setOptional(runConfiguration(in: enabled))
    refreshSandbox(in: enabled)
    if startsInDirectory { directoryActions(in: enabled) }
    if state.rejectedDirectory == choices.directory && !primaryDir { expanded.value = true }
    invalidateMeasurement()
    validation.bind(
      { [weak self] in self?.validationMessage },
      update: { [weak self] message in if let message { self?.feedback(message) } })
  }

  private func refreshSandbox(in enabled: NativeViewContext) {
    if choices.isSandbox, let profiles = state.options.profiles, let actions = actions.profiles {
      let picker = SandboxProfilePicker(state: profiles, actions: actions).makeView(in: enabled)
      profile.setOptional(enabled.stackedField("Sandbox profile", picker))
    } else {
      profile.setOptional(nil)
    }
    if choices.isSandbox && state.options.isCheckingBranches {
      repositories.setOptional(
        contentCaption("Checking current branches…", symbol: "arrow.triangle.branch", in: enabled))
    } else if choices.isSandbox, let repoActions = actions.repositories {
      let editor = SandboxRepositoriesEditor(
        state: state.options.repositories, actions: repoActions)
      repositories.mountOrUpdate(
        keeping: !checking, make: { editor.makeView(in: enabled) },
        update: { editor.update($0, in: enabled) })
      repositories.isHidden = false
    } else {
      repositories.setOptional(nil)
    }
    checking = state.options.isCheckingBranches
  }

  private func hostChoice(in context: NativeViewContext) -> NativeView? {
    let options = state.options
    guard state.needsDestination, !options.hosts.isEmpty || options.offersSandbox else {
      return nil
    }
    let sandboxes =
      options.sandboxes.isEmpty
      ? [ForkSandboxOption(provider: nil, label: "New sandbox")] : options.sandboxes
    var rows = options.offersSandbox ? sandboxes.map { (Self.sandboxTag + $0.id, $0.label) } : []
    rows += options.hosts.map {
      ($0.id, $0.unavailableReason == nil ? $0.name : "\($0.name) (unavailable)")
    }
    let unavailable = Set(options.hosts.filter { $0.unavailableReason != nil }.map(\.id))
    let (binding, origDir) = ($choices, state.directory)
    let hostBinding = NativeValue<String>(
      get: {
        binding.value.isSandbox
          ? Self.sandboxTag + (binding.value.sandboxProvider ?? "") : (binding.value.hostID ?? "")
      },
      set: { tag in
        var updated = binding.value
        if tag.hasPrefix(Self.sandboxTag) {
          let provider = String(tag.dropFirst(Self.sandboxTag.count))
          updated.selectHost(nil, sandbox: true, provider: provider.isEmpty ? nil : provider)
        } else {
          guard tag != updated.hostID,
            options.hosts.contains(where: { $0.id == tag && $0.unavailableReason == nil })
          else { return }
          updated.selectHost(tag)
          if tag == options.sourceHostID { updated.directory = origDir }
        }
        binding.value = updated
      })
    return context.formChoice(
      "Host", selection: hostBinding, options: rows, identifier: "fork-host", stacked: true,
      enabled: { !unavailable.contains($0) })
  }

  private func efforts(for model: String) -> [String] {
    model == "default"
      ? state.options.defaultEfforts
      : (state.options.models.first { $0.id == model }?.supportedReasoningEfforts ?? [])
  }

  private func appendModels(to form: NativeStack, in context: NativeViewContext) {
    let options = state.options
    guard options.modelSelection == nil || options.modelSelection == choices.selection else {
      return
    }
    if options.isLoadingModels {
      form.append(context.formDetail("Loading models…"))
      return
    }
    if let notice = options.modelNotice { form.append(context.formDetail(notice)) }
    let binding = $choices
    let modelBinding = NativeValue<String>(
      get: { binding.value.model ?? options.selectedModel ?? "default" },
      set: { [weak self] value in
        var updated = binding.value
        let effort = updated.effort ?? options.selectedEffort ?? "default"
        updated.model = value
        updated.effort = self?.efforts(for: value).contains(effort) == true ? effort : "default"
        binding.value = updated
      })
    let models = options.models.filter { !$0.hidden && $0.id != "default" }
    if !models.isEmpty {
      form.append(
        context.formChoice(
          "Model", selection: modelBinding,
          options: [("default", "Default")] + models.map { ($0.id, $0.displayName ?? $0.id) },
          identifier: "fork-model", stacked: true))
    }
    let supported = efforts(for: modelBinding.value).filter { $0 != "default" }
    if !supported.isEmpty {
      let effortBinding = NativeValue<String>(
        get: { binding.value.effort ?? options.selectedEffort ?? "default" },
        set: { binding.value.effort = $0 })
      form.append(
        context.formChoice(
          "Effort", selection: effortBinding,
          options: [("default", "Default")]
            + supported.map { ($0, ComposerConfiguration.effortLabel($0)) },
          identifier: "fork-effort", stacked: true))
    }
  }

  private func runConfiguration(in context: NativeViewContext) -> NativeView? {
    let form = NativeStack(spacing: Theme.Spacing.medium)
    appendModels(to: form, in: context)
    let modes = state.options.approvalModes[choices.agentID] ?? []
    if let first = modes.first {
      let source = state.agentID == choices.agentID ? state.options.originalApprovalMode : nil
      let initial = modes.first { $0.id == source } ?? first
      let binding = $choices
      let selection = NativeValue(
        get: { binding.value.approvalMode ?? initial.id }, set: { binding.value.approvalMode = $0 })
      let harness = state.agents.first { $0.id == choices.agentID }?.harness?.lowercased() ?? ""
      let title =
        harness.hasPrefix("codex")
        ? "Approval" : (harness.hasPrefix("cursor") ? "Mode" : "Permissions")
      form.append(
        context.formChoice(
          title, selection: selection, options: modes.map { ($0.id, $0.label) },
          identifier: "fork-permissions", stacked: true))
      if let mode = modes.first(where: { $0.id == selection.value }) {
        if let detail = mode.detail { form.append(context.formDetail(detail)) }
        if mode.risk == .fullAccess {
          let name = state.options.harnessNames[choices.agentID] ?? "the agent"
          let text =
            "Danger: this fork runs \(name) with \(mode.label): no permission prompts and no command sandbox. It can edit any file and run any command without asking."
          form.append(
            contentCaption(
              text, symbol: "exclamationmark.triangle.fill", in: context,
              color: Theme.failure.resolve(in: context)
            ).named("fork-danger-warning"))
        }
      }
    }
    return form.subviews.isEmpty ? nil : form
  }

  private var validationMessage: ValidationMessage {
    let relevant = state.rejectedDirectory == nil || state.rejectedDirectory == choices.directory
    return ValidationMessage(
      blocker: state.startProblem(choices), error: relevant ? state.errorMessage : nil)
  }

  private func feedback(_ message: ValidationMessage) {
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
    let views: [NativeView] =
      status.map {
        [
          NativeStack(
            insets: .init(
              top: Theme.Spacing.medium, leading: Theme.Spacing.large,
              trailing: Theme.Spacing.large), views: [$0])
        ]
      } ?? []
    sheet.actions.content = NativeStack(views: views + [bar(problem: message.blocker)])
  }

  private func bar(problem: String?) -> NativeView {
    let cancel = InspectorFormSheet.action(
      state.isCreating ? "Close" : "Cancel", id: "fork-cancel", cancel: true, in: context,
      perform: actions.cancel)
    let recovery = state.kind == .anotherDirectory
    let title = recovery ? "Continue" : (state.needsDestination ? "Clone & start" : "Clone")
    let commit = InspectorFormSheet.action(
      title, id: recovery ? "fork-continue" : "fork-clone", primary: true, in: context
    ) { [weak self] in
      guard let self, !state.isForking, state.startProblem(choices) == nil else { return }
      var submitted = choices
      submitted.start = state.needsDestination
      actions.forkWith(submitted)
    }
    commit.isEnabled = context.isEnabled && !state.isForking && problem == nil
    commit.explain(problem)
    return InspectorFormSheet.commitBar(primary: commit, cancel: cancel, busy: state.isForking)
  }

  private func directoryActions(in context: NativeViewContext) {
    recent.isHidden = state.recentDirectories.isEmpty
    if !recent.isHidden {
      recent.content = contentMenu("Recent directories", symbol: "clock", in: context) {
        [weak self] in
        (self?.state.recentDirectories ?? []).map { path in
          .action(.init(title: path) { [weak self] in self?.choices.directory = path })
        }
      }.named("fork-recent-directories")
    }
    browse.isHidden = actions.browse == nil
    if let load = actions.browse {
      let button = ContentAction("Browse Folders…", symbol: "folder", iconOnly: true, in: context) {
        [weak self] in
        guard let self else { return }
        var anchor = context
        anchor.presentationAnchor = self
        let (host, path) = (self.choices.hostID, self.choices.directory)
        self.browser = anchor.presentSheet("Browse Folders", showsDone: false) { sheet in
          FolderBrowserView(
            initialPath: path.isEmpty ? nil : path, load: { await load(host, $0) },
            choose: { [weak self] chosen in
              self?.choices.directory = chosen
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
