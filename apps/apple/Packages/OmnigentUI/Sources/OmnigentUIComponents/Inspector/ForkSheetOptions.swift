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

  /// The chosen model's efforts.
  private var efforts: [String] {
    options.models.first { $0.id == choices.model }?.supportedReasoningEfforts ?? []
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
        updated.isSandbox = tag.hasPrefix(Self.sandboxTag)
        updated.hostID = updated.isSandbox ? nil : tag
        if updated.isSandbox {
          let provider = String(tag.dropFirst(Self.sandboxTag.count))
          updated.sandboxProvider = provider.isEmpty ? nil : provider
        }
        choices = updated
        if updated.isSandbox { actions.sandboxSelected?(updated.sandboxProvider) }
      })
  }

  func host(in context: NativeViewContext) -> NativeView? {
    guard !options.hosts.isEmpty || options.offersSandbox else { return nil }
    var rows = options.hosts.map { host in
      (host.id, host.unavailableReason == nil ? host.name : "\(host.name) (unavailable)")
    }
    if options.offersSandbox {
      rows += sandboxRows.map { (Self.sandboxTag + $0.id, $0.label) }
    }
    return context.formChoice(
      "Host", selection: hostSelection, options: rows, identifier: "fork-host")
  }

  func runConfiguration(in context: NativeViewContext) -> NativeView? {
    let modes = options.approvalModes[choices.agentID] ?? []
    guard !options.models.isEmpty || !modes.isEmpty else { return nil }
    let form = context.formSection()
    if !options.models.isEmpty {
      let rows = options.models.filter { !$0.hidden }.map {
        (Optional($0.id), $0.displayName ?? $0.id)
      }
      form.append(
        context.formChoice(
          "Model", selection: $choices.model,
          options: [(nil, "Same as original")] + rows, identifier: "fork-model"))
    }
    if !efforts.isEmpty {
      let rows = efforts.map { (Optional($0), ComposerConfiguration.effortLabel($0)) }
      form.append(
        context.formChoice(
          "Effort", selection: $choices.effort,
          options: [(nil, "Default")] + rows, identifier: "fork-effort"))
    }
    if !modes.isEmpty {
      let rows = modes.map { ($0.id == modes.first?.id ? nil : Optional($0.id), $0.label) }
      form.append(
        context.formChoice(
          Self.modeTitle(harness: harness), selection: $choices.approvalMode,
          options: rows, identifier: "fork-permissions"))
      if let mode = modes.first(where: { $0.id == (choices.approvalMode ?? modes.first?.id) }) {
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
    return form
  }
}

/// An arriving host or repository list must not discard text being typed into a form field.
final class ForkOptionsContent: NativeSlot {
  private let host = NativeSlot()
  private let profile = NativeSlot()
  private let repositories = NativeSlot()
  private let running = NativeSlot()
  private let advanced = NativeSlot()
  private let branchRow = NativeSlot()
  private let expanded = NativeValue<Bool>.local(false)
  private let title: ContentField
  private let branch: ContentField
  private let hostSection: NativeStack

  init(choices: NativeValue<ForkChoices>, in context: NativeViewContext) {
    title = ContentField("Fork of the original", text: choices.title, in: context)
    branch = ContentField("feature/my-branch", text: choices.branch, in: context)
    hostSection = context.formSection()
    super.init(frame: .zero)
    hostSection.append(host)
    hostSection.append(profile)
    hostSection.append(repositories)
    title.field.describeContent("Title")
    title.field.identify("fork-title")
    branch.field.describeContent("Branch")
    branch.field.identify("fork-branch")
    branch.setFont(.monospacedSystemFont(ofSize: context.font(.body).pointSize, weight: .regular))
    branchRow.content = NativeStack(
      spacing: Theme.Spacing.small,
      views: [
        ContentPair(contentLabel("Branch", font: context.font(.body)), branch),
        context.formDetail(
          "Creates a git worktree for a new branch so the copy does not share files with the original. Leave blank to start in the directory."
        ),
      ])
    let entry = NativeStack(
      spacing: Theme.Spacing.small,
      views: [
        ContentPair(contentLabel("Title", font: context.font(.body)), title), branchRow,
      ])
    advanced.content = context.formSection(views: [
      contentDisclosure("Advanced", expanded: expanded, in: context) { entry }
    ])
    content = NativeStack(spacing: Theme.Spacing.medium, views: [hostSection, running, advanced])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ input: ForkOptionsSections, in context: NativeViewContext) {
    host.content = input.host(in: context)
    hostSection.isHidden = host.content == nil
    title.setEditable(context.isEnabled)
    branch.setEditable(context.isEnabled)
    branchRow.isHidden = !input.startsOnHost
    running.content = input.runConfiguration(in: context)
    running.isHidden = running.content == nil
    if input.choices.isSandbox, let profiles = input.options.profiles,
      let actions = input.actions.profiles
    {
      let menu = SandboxProfilePicker(state: profiles, actions: actions)
      profile.content = ContentPair(
        contentLabel("Profile", font: context.font(.body)), menu.makeView(in: context))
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
