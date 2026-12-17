import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The fork dialog's Host, Model, Effort and Permissions rows and its Advanced section (title
/// and a new worktree branch), as on the web's `ForkSessionDialog`.
struct ForkOptionsSections {
  let options: ForkOptions
  let actions: ForkActions
  let startsOnHost: Bool
  /// The chosen agent's harness, which names the run-configuration row.
  var harness: String?
  @NativeValue var choices: ForkChoices
  var originalAgentID: String?
  var originalDirectory = ""
  var isRecovery = false
  var needsDestination = true
  /// The prefix of the new-sandbox host rows' tags; the provider follows.
  static let sandboxTag = "\u{0}sandbox:"

  /// The run-configuration row's name, as the web's fork dialog: Codex's "Approval", Cursor's
  /// "Mode", otherwise "Permissions".
  static func modeTitle(harness: String?) -> String {
    let harness = harness?.lowercased() ?? ""
    if harness.hasPrefix("codex") { return "Approval" }
    if harness.hasPrefix("cursor") { return "Mode" }
    return "Permissions"
  }

  private var currentCatalog: Bool {
    options.modelSelection == nil || options.modelSelection == choices.selection
  }

  private func efforts(for model: String) -> [String] {
    if model == "default" { return options.defaultEfforts }
    return options.models.first { $0.id == model }?.supportedReasoningEfforts ?? []
  }

  private var modelSelection: NativeValue<String> {
    NativeValue(
      get: { choices.model ?? options.selectedModel ?? "default" },
      set: { value in
        var updated = choices
        let effort = updated.effort ?? options.selectedEffort ?? "default"
        updated.model = value
        updated.effort = efforts(for: value).contains(effort) ? effort : "default"
        choices = updated
      })
  }

  private var effortSelection: NativeValue<String> {
    NativeValue(
      get: { choices.effort ?? options.selectedEffort ?? "default" },
      set: { choices.effort = $0 })
  }

  /// The sandbox rows; a server naming no provider gets one "New sandbox".
  private var sandboxRows: [ForkSandboxOption] {
    options.sandboxes.isEmpty
      ? [ForkSandboxOption(provider: nil, label: "New sandbox")]
      : options.sandboxes
  }

  private var hostSelection: NativeValue<String> {
    NativeValue(
      get: {
        choices.isSandbox
          ? Self.sandboxTag + (choices.sandboxProvider ?? "") : (choices.hostID ?? "")
      },
      set: { tag in
        var updated = choices
        if tag.hasPrefix(Self.sandboxTag) {
          let provider = String(tag.dropFirst(Self.sandboxTag.count))
          updated.selectHost(nil, sandbox: true, provider: provider.isEmpty ? nil : provider)
        } else {
          guard tag != choices.hostID,
            options.hosts.contains(where: { $0.id == tag && $0.unavailableReason == nil })
          else { return }
          updated.selectHost(tag)
          if tag == options.sourceHostID { updated.directory = originalDirectory }
        }
        choices = updated
      })
  }

  func host(in context: NativeViewContext) -> NativeView? {
    guard needsDestination, !options.hosts.isEmpty || options.offersSandbox else { return nil }
    var rows = options.offersSandbox ? sandboxRows.map { (Self.sandboxTag + $0.id, $0.label) } : []
    rows += options.hosts.map { host in
      (host.id, host.unavailableReason == nil ? host.name : "\(host.name) (unavailable)")
    }
    let unavailable = Set(options.hosts.filter { $0.unavailableReason != nil }.map(\.id))
    return context.formChoice(
      "Host", selection: hostSelection, options: rows, identifier: "fork-host", stacked: true,
      enabled: { !unavailable.contains($0) })
  }

  private func appendModels(to form: NativeStack, in context: NativeViewContext) {
    guard currentCatalog else { return }
    if options.isLoadingModels {
      form.append(context.formDetail("Loading models…"))
      return
    }
    if let notice = options.modelNotice { form.append(context.formDetail(notice)) }
    let models = options.models.filter { !$0.hidden && $0.id != "default" }
    if !models.isEmpty {
      form.append(
        context.formChoice(
          "Model", selection: modelSelection,
          options: [("default", "Default")] + models.map { ($0.id, $0.displayName ?? $0.id) },
          identifier: "fork-model", stacked: true))
    }
    let efforts = efforts(for: modelSelection.value).filter { $0 != "default" }
    if !efforts.isEmpty {
      form.append(
        context.formChoice(
          "Effort", selection: effortSelection,
          options: [("default", "Default")]
            + efforts.map { ($0, ComposerConfiguration.effortLabel($0)) },
          identifier: "fork-effort", stacked: true))
    }
  }

  func runConfiguration(in context: NativeViewContext) -> NativeView? {
    let form = NativeStack(spacing: Theme.Spacing.medium)
    appendModels(to: form, in: context)
    let modes = options.approvalModes[choices.agentID] ?? []
    if let first = modes.first {
      let source = originalAgentID == choices.agentID ? options.originalApprovalMode : nil
      let initial = modes.first { $0.id == source } ?? first
      let selection = NativeValue(
        get: { choices.approvalMode ?? initial.id }, set: { choices.approvalMode = $0 })
      form.append(
        context.formChoice(
          Self.modeTitle(harness: harness), selection: selection,
          options: modes.map { ($0.id, $0.label) }, identifier: "fork-permissions", stacked: true))
      if let mode = modes.first(where: { $0.id == selection.value }) {
        if let detail = mode.detail { form.append(context.formDetail(detail)) }
        if mode.risk == .fullAccess {
          let name = options.harnessNames[choices.agentID] ?? "the agent"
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
}

/// An arriving host or repository list must not discard text being typed into a form field.
final class ForkOptionsContent: NativeSlot {
  private let host = NativeSlot()
  private let profile = NativeSlot()
  private let repositories = NativeSlot()
  private let running = NativeSlot()
  let agent = NativeSlot()
  let expanded = NativeValue<Bool>.local(false)
  private let primaryDirectory = NativeSlot()
  private let advancedDirectory = NativeSlot()
  private let recoveryBranch = NativeSlot()
  private let advancedBranch = NativeSlot()
  private let branchRow: NativeStack
  private let title: ContentField
  private let branch: ContentField

  init(
    choices: NativeValue<ForkChoices>, namePlaceholder: String = "Fork of the original",
    in context: NativeViewContext
  ) {
    title = ContentField(namePlaceholder, text: choices.title, in: context)
    branch = ContentField("feature/my-branch", text: choices.branch, in: context)
    branchRow = NativeStack(
      spacing: Theme.Spacing.small,
      views: [
        context.stackedField("Git worktree (optional)", branch),
        context.formDetail(
          "Enter a new branch name for a separate worktree. Leave blank to use the directory directly."
        ),
      ])
    super.init(frame: .zero)
    title.field.describeContent("Name")
    title.field.identify("fork-title")
    branch.field.describeContent("Git worktree branch")
    branch.field.identify("fork-branch")
    branch.setVerbatim()
    branch.setFont(.monospacedSystemFont(ofSize: context.font(.body).pointSize, weight: .regular))
    let entry = NativeStack(
      spacing: Theme.Spacing.medium,
      views: [
        context.stackedField("Name (optional)", title), advancedDirectory, advancedBranch,
      ])
    let advanced = contentDisclosure(
      "Advanced settings", identifier: "fork-advanced", expanded: expanded, in: context
    ) { entry }
    content = NativeStack(
      spacing: Theme.Spacing.medium,
      views: [
        host, primaryDirectory, recoveryBranch, agent, running, profile, repositories,
        contentDivider(), advanced,
      ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// The same controls retain their edits across catalog updates and validation failures.
  func placeDirectory(_ directory: NativeView, primary: Bool) {
    let active = primary ? primaryDirectory : advancedDirectory
    let other = primary ? advancedDirectory : primaryDirectory
    other.content = nil
    other.isHidden = true
    active.content = directory
    active.isHidden = directory.isHidden
  }

  func show(_ input: ForkOptionsSections, in context: NativeViewContext) {
    host.content = input.host(in: context)
    host.isHidden = host.content == nil
    title.setEditable(context.isEnabled)
    branch.setEditable(context.isEnabled)
    let active = input.isRecovery ? recoveryBranch : advancedBranch
    let other = input.isRecovery ? advancedBranch : recoveryBranch
    other.isHidden = true
    other.content = nil
    active.content = branchRow
    active.isHidden = !input.startsOnHost
    running.content = input.runConfiguration(in: context)
    running.isHidden = running.content == nil
    if input.choices.isSandbox, let profiles = input.options.profiles,
      let actions = input.actions.profiles
    {
      let menu = SandboxProfilePicker(state: profiles, actions: actions)
      profile.content = context.stackedField("Sandbox profile", menu.makeView(in: context))
    } else {
      profile.content = nil
    }
    profile.isHidden = profile.content == nil
    if input.choices.isSandbox && input.options.isCheckingBranches {
      repositories.content = contentCaption(
        "Checking current branches…", symbol: "arrow.triangle.branch",
        in: context)
    } else if input.choices.isSandbox, let actions = input.actions.repositories {
      let editor = SandboxRepositoriesEditor(state: input.options.repositories, actions: actions)
      if let previous = repositories.content, !checking {
        editor.update(previous, in: context)
      } else {
        repositories.content = editor.makeView(in: context)
      }
    } else {
      repositories.content = nil
    }
    checking = input.options.isCheckingBranches
    repositories.isHidden = repositories.content == nil
    invalidateMeasurement()
  }

  private var checking = false
}

/// The Fork sheet's presentation key: the dialog's id alone, so its state updates in place.
/// Keying the sheet on the whole state made iOS re-render the conversation without end.
struct ForkSheetID: Identifiable, Hashable {
  let id: String

  /// The key for `fork`; clearing it closes the dialog.
  static func binding(_ fork: NativeValue<ForkViewState?>) -> NativeValue<Self?> {
    NativeValue(
      get: { fork.wrappedValue.map { Self(id: $0.id) } },
      set: { if $0 == nil { fork.wrappedValue = nil } })
  }
}
