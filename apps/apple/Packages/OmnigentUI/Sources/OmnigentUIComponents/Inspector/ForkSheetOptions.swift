import SwiftUI

/// The fork dialog's Host, Model, Effort and Permissions rows and its Advanced section (title
/// and a new worktree branch), as on the web's `ForkSessionDialog`.
struct ForkOptionsSections: View {
  let options: ForkOptions
  let actions: ForkActions
  let startsOnHost: Bool
  /// The chosen agent's harness, which names the run-configuration row.
  var harness: String?
  @Binding var choices: ForkChoices
  @State private var showsAdvanced = false

  /// The prefix of the new-sandbox host rows' tags; the provider follows.
  static let sandboxTag = "\u{0}sandbox:"

  var body: some View {
    if !options.hosts.isEmpty || options.offersSandbox {
      Section {
        Picker("Host", selection: hostSelection) {
          ForEach(options.hosts) { host in
            Text(host.unavailableReason == nil ? host.name : "\(host.name) (unavailable)")
              .tag(host.id)
          }
          if options.offersSandbox {
            ForEach(sandboxRows) { row in
              Text(row.label).tag(Self.sandboxTag + row.id)
            }
          }
        }
        .accessibilityIdentifier("fork-host")
        if choices.isSandbox {
          sandboxChoices
        }
      }
    }
    runConfiguration
    Section {
      DisclosureGroup("Advanced", isExpanded: $showsAdvanced) {
        TextField("Title", text: $choices.title, prompt: Text("Fork of the original"))
          .accessibilityIdentifier("fork-title")
        if startsOnHost {
          TextField("Branch", text: $choices.branch, prompt: Text("feature/my-branch"))
            .font(Theme.codeFont)
            .accessibilityIdentifier("fork-branch")
          Text(
            "Creates a git worktree for a new branch so the copy does not share files with the "
              + "original. Leave blank to start in the directory."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
      }
    }
  }

  @ViewBuilder private var runConfiguration: some View {
    let modes = options.approvalModes[choices.agentID] ?? []
    if !options.models.isEmpty || !modes.isEmpty {
      Section {
        if !options.models.isEmpty {
          Picker("Model", selection: $choices.model) {
            Text("Same as original").tag(String?.none)
            ForEach(options.models.filter { !$0.hidden }) { model in
              Text(model.displayName ?? model.id).tag(Optional(model.id))
            }
          }
          .accessibilityIdentifier("fork-model")
        }
        if !efforts.isEmpty {
          Picker("Effort", selection: $choices.effort) {
            Text("Default").tag(String?.none)
            ForEach(efforts, id: \.self) { effort in
              Text(ComposerConfiguration.effortLabel(effort)).tag(Optional(effort))
            }
          }
          .accessibilityIdentifier("fork-effort")
        }
        if !modes.isEmpty {
          Picker(Self.modeTitle(harness: harness), selection: $choices.approvalMode) {
            ForEach(modes) { mode in
              Text(mode.label).tag(mode.id == modes.first?.id ? String?.none : Optional(mode.id))
            }
          }
          .accessibilityIdentifier("fork-permissions")
          ForkModeNotes(
            mode: modes.first { $0.id == (choices.approvalMode ?? modes.first?.id) },
            harnessName: options.harnessNames[choices.agentID])
        }
      }
    }
  }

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

  @ViewBuilder private var sandboxChoices: some View {
    if let profiles = options.profiles, let profileActions = actions.profiles {
      LabeledContent("Profile") {
        SandboxProfilePicker(state: profiles, actions: profileActions)
          .buttonStyle(.borderless)
      }
    }
    if options.isCheckingBranches {
      Label("Checking current branches\u{2026}", systemImage: "arrow.triangle.branch")
        .foregroundStyle(.secondary)
    } else if let repositories = actions.repositories {
      SandboxRepositoriesEditor(state: options.repositories, actions: repositories)
    }
  }

  private var hostSelection: Binding<String> {
    Binding(
      get: {
        choices.isSandbox
          ? Self.sandboxTag + (choices.sandboxProvider ?? "") : (choices.hostID ?? "")
      },
      set: { tag in
        choices.isSandbox = tag.hasPrefix(Self.sandboxTag)
        choices.hostID = choices.isSandbox ? nil : tag
        if choices.isSandbox {
          let provider = String(tag.dropFirst(Self.sandboxTag.count))
          choices.sandboxProvider = provider.isEmpty ? nil : provider
          actions.sandboxSelected?(choices.sandboxProvider)
        }
      })
  }
}

/// The chosen mode's description, and a danger warning when it runs without prompts or the
/// command sandbox.
private struct ForkModeNotes: View {
  let mode: ApprovalModeOption?
  let harnessName: String?

  var body: some View {
    if let detail = mode?.detail {
      Text(detail).font(.caption).foregroundStyle(.secondary)
    }
    if let mode, mode.risk == .fullAccess {
      Label {
        Text(
          "Danger: this fork runs \(harnessName ?? "the agent") with \(mode.label): no "
            + "permission prompts and no command sandbox. It can edit any file and run any "
            + "command without asking.")
      } icon: {
        Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
      }
      .font(.caption.weight(.medium))
      .foregroundStyle(Theme.failure)
      .accessibilityIdentifier("fork-danger-warning")
    }
  }
}

/// The Fork sheet's presentation key: the dialog's id alone, so its state updates in place.
/// Keying the sheet on the whole state made iOS re-render the conversation without end.
struct ForkSheetID: Identifiable, Hashable {
  let id: String

  /// The key for `fork`; clearing it closes the dialog.
  static func binding(_ fork: Binding<ForkViewState?>) -> Binding<Self?> {
    Binding(
      get: { fork.wrappedValue.map { Self(id: $0.id) } },
      set: { if $0 == nil { fork.wrappedValue = nil } })
  }
}
