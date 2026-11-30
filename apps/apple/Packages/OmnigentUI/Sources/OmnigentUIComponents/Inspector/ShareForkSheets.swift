import OmnigentPlatform
public import SwiftUI

/// "Share this session": general access, workspace files, people with Read or Edit, Copy link,
/// the system share menu, and Done.
public struct ShareSheet: View {
  private let state: ShareViewState
  private let actions: ShareActions
  private let done: @MainActor () -> Void

  @State private var newPrincipal = ""
  @State private var newRole: ShareGrant.Role = .read
  @State private var copied = false
  /// How long "Copied!" shows.
  var copiedDuration: Duration = .seconds(2)

  /// Creates the sheet.
  /// - Parameters:
  ///   - state: Access and grants.
  ///   - actions: Changes.
  ///   - done: Close.
  public init(state: ShareViewState, actions: ShareActions, done: @escaping @MainActor () -> Void) {
    self.state = state
    self.actions = actions
    self.done = done
  }

  /// The sheet.
  public var body: some View {
    NavigationStack {
      Form {
        if let automation = state.managedBy {
          Section {
            ShareManagedNotice(
              automation: automation, open: actions.openManagingAutomation, close: done)
          }
        }
        Section {
          description
          Picker(
            "General access",
            selection: Binding(
              get: { state.generalAccess }, set: { actions.setGeneralAccess?($0) })
          ) {
            ForEach(state.generalAccessOptions, id: \.self) { Text($0).tag($0) }
          }
          .disabled(actions.setGeneralAccess == nil || state.generalAccessOptions.count < 2)
          .accessibilityIdentifier("share-general-access")
          // Shown only where the server can store the choice.
          if let setWorkspaceFiles = actions.setWorkspaceFiles {
            Toggle(
              isOn: Binding(get: { state.workspaceFiles }, set: { setWorkspaceFiles($0) })
            ) {
              VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
                Text("Workspace files")
                Text("Let people with view access browse this session's files")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
            .accessibilityIdentifier("share-workspace-files")
          }
        }
        if let mobileLink = state.mobileLink {
          ShareMobileSection(session: mobileLink, state: state, actions: actions)
            .id(mobileLink)
        }
        Section("People") {
          if state.grants.isEmpty {
            Text("No grants yet.").foregroundStyle(.secondary)
          }
          ForEach(state.grants) { grant in
            HStack {
              AuthorAvatar(name: grant.principal)
              Text(grant.principal)
              Spacer()
              if state.roles.count > 1 {
                Picker(
                  "Role",
                  selection: Binding(get: { grant.role }, set: { actions.setRole?(grant, $0) })
                ) {
                  ForEach(state.roles, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("share-role-\(grant.id)")
              } else {
                // As the web, a read-only server shows the level without changing it.
                Text(grant.role.title).foregroundStyle(.secondary)
                  .accessibilityIdentifier("share-role-\(grant.id)")
              }
              if let remove = actions.removeGrant {
                Button("Remove", systemImage: "xmark.circle") { remove(grant) }
                  .labelStyle(.iconOnly)
                  .buttonStyle(.borderless)
                  .help("Remove access")
                  .accessibilityLabel("Remove access")
                  .accessibilityIdentifier("share-remove-\(grant.id)")
              }
            }
          }
          HStack {
            TextField("Add people", text: $newPrincipal, prompt: Text("alice@example.com"))
              .textContentType(.emailAddress)
              .onSubmit(add)
              .accessibilityIdentifier("share-add-principal")
            Picker("Role", selection: $newRole) {
              ForEach(state.roles, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("share-add-role")
            Button("Add", action: add)
              .disabled(newPrincipal.trimmingCharacters(in: .whitespaces).isEmpty)
              .accessibilityIdentifier("share-add")
          }
          .disabled(actions.addGrant == nil || state.blockedReason != nil)
          .onChange(of: state.roles, initial: true) { _, roles in
            if !roles.contains(newRole) { newRole = roles.first ?? .read }
          }
        }
        if let error = state.errorMessage {
          Section {
            Label(error, systemImage: "exclamationmark.triangle.fill")
              .foregroundStyle(Theme.failure)
              .textSelection(.enabled)
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle("Share this session")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", action: done)
            .accessibilityIdentifier("share-done")
        }
        // One item holding both: a Mac sheet's bar keeps only the first in this placement.
        ToolbarItem(placement: .cancellationAction) {
          if let link = state.link {
            HStack {
              Button(copied ? "Copied!" : "Copy link", systemImage: "link") {
                Pasteboard.copy(link.absoluteString)
                copied = true
              }
              .accessibilityIdentifier("share-copy-link")
              .task(id: copied) {
                guard copied else { return }
                do {
                  try await Task.sleep(for: Theme.Timing.pause(copiedDuration))
                } catch {
                  // Cancelled because the sheet closed; nothing to reset.
                  return
                }
                copied = false
              }
              ShareLink(item: link)
                .accessibilityIdentifier("share-link")
            }
          }
        }
      }
    }
    #if os(macOS)
      .frame(width: 520, height: 520)
    #endif
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("share-sheet")
  }

  /// What sharing allows here, as the web words it.
  @ViewBuilder private var description: some View {
    if state.isReadOnlySharing {
      Text("This server allows read-only sharing \u{2014} invite others to view this session.")
        .foregroundStyle(.secondary)
      Text(
        "Please be careful when sharing. Read access will allow for reading of all session "
          + "outputs."
      )
      .foregroundStyle(.secondary)
    } else {
      Text("Invite others to view or collaborate on this session.")
        .foregroundStyle(.secondary)
    }
    if let blocked = state.blockedReason {
      Label(blocked, systemImage: "exclamationmark.triangle")
        .foregroundStyle(Theme.warning)
        .accessibilityIdentifier("share-blocked")
    }
  }

  private func add() {
    let principal = newPrincipal.trimmingCharacters(in: .whitespaces)
    guard !principal.isEmpty, let addGrant = actions.addGrant else { return }
    addGrant(principal, newRole)
    newPrincipal = ""
  }
}

/// The Fork dialog: "Clone session", "Fork from this response" or "Continue in another
/// directory", with the agent, host (or a new sandbox), directory, model, effort and
/// permissions, and under Advanced the title and a worktree branch. The buttons repeat the
/// title's verb: Clone and Clone & start, Fork and Fork & start, or Continue.
public struct ForkSheet: View {
  private let state: ForkViewState
  private let actions: ForkActions
  @State private var choices: ForkChoices
  @State private var isBrowsing = false

  /// Creates the dialog.
  /// - Parameters:
  ///   - state: Choices.
  ///   - actions: Fork and cancel.
  public init(state: ForkViewState, actions: ForkActions) {
    self.state = state
    self.actions = actions
    _choices = State(
      initialValue: ForkChoices(
        agentID: state.agentID, directory: state.directory, start: false,
        hostID: state.options.hosts.first?.id))
  }

  /// The dialog.
  public var body: some View {
    NavigationStack {
      Form {
        if case .anotherDirectory = state.kind {
          Text(
            "Choose an existing directory to continue this conversation in a new session, "
              + "optionally in a new git worktree. Files from the missing workspace won\u{2019}t "
              + "be restored."
          )
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("fork-another-directory-description")
        }
        Picker("Agent", selection: $choices.agentID) {
          // Menu pickers on macOS show text labels only; the harness reads from the name.
          ForEach(state.agents) { agent in
            Text(agent.name).tag(agent.id)
          }
        }
        .accessibilityIdentifier("fork-agent")
        ForkOptionsSections(
          options: state.options, actions: actions, startsOnHost: startsInDirectory,
          harness: state.agents.first { $0.id == choices.agentID }?.harness, choices: $choices)
        // The directory is where "Clone & start" runs, so it shows only when that can.
        if startsInDirectory {
          directoryField
        }
        if let error = state.errorMessage {
          Label(error, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(Theme.failure)
            .accessibilityIdentifier("fork-error")
        }
        if let reason = startUnavailableReason, state.kind != .anotherDirectory, !choices.isSandbox
        {
          Text("\(state.verb) copies the conversation without starting it. \(reason)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("fork-start-unavailable")
        }
      }
      .formStyle(.grouped)
      .disabled(state.isForking)
      .navigationTitle(state.title)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", action: actions.cancel)
            .accessibilityIdentifier("fork-cancel")
        }
        // One item holding them all: a Mac sheet's bar keeps only the first in this placement.
        ToolbarItem(placement: .confirmationAction) {
          HStack {
            if state.isForking {
              ProgressView().controlSize(.small)
            }
            if case .anotherDirectory = state.kind {
              Button("Continue") { fork(start: true) }
                .primaryActionStyle()
                .disabled(state.isForking)
                .accessibilityIdentifier("fork-continue")
            } else if !startsInDirectory {
              Button(state.verb) { fork(start: choices.isSandbox) }
                .primaryActionStyle()
                .disabled(state.isForking || sandboxBlocked)
                .help(choices.isSandbox ? state.options.sandboxProblem ?? "" : "")
                .accessibilityIdentifier("fork-clone")
            } else {
              Button(state.verb) { fork(start: false) }
                .disabled(state.isForking)
                .accessibilityIdentifier("fork-clone")
              Button("\(state.verb) & start") { fork(start: true) }
                .primaryActionStyle()
                .disabled(state.isForking)
                .accessibilityIdentifier("fork-clone-start")
            }
          }
        }
      }
    }
    #if os(macOS)
      .frame(width: 520)
      .frame(minHeight: 240, idealHeight: startsInDirectory ? 460 : 340)
    #endif
    .onChange(of: choices.agentID, initial: true) { reportSelection() }
    .onChange(of: choices.hostID) { reportSelection() }
    // The host list loads after the sheet opens: start on the source's host.
    .onChange(of: state.options.hosts) { _, hosts in
      if choices.hostID == nil, !choices.isSandbox { choices.hostID = hosts.first?.id }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("fork-sheet")
    .onDisappear { actions.disappeared?() }
  }

  private func fork(start: Bool) {
    var chosen = choices
    chosen.start = start
    actions.forkWith(chosen)
  }

  private func reportSelection() {
    actions.selectionChanged?(choices.agentID, choices.hostID)
  }

  /// A new sandbox waits for the original's branches, and needs usable repositories and a
  /// profile where its provider requires one.
  private var sandboxBlocked: Bool {
    choices.isSandbox
      && (state.options.isCheckingBranches || state.options.sandboxProblem != nil)
  }

  /// Why the copy cannot start on the chosen host (or the source's, without a host list).
  private var startUnavailableReason: String? {
    guard !state.options.hosts.isEmpty else { return state.startUnavailableReason }
    return state.options.hosts.first { $0.id == choices.hostID }?.unavailableReason
      ?? (choices.hostID == nil ? state.startUnavailableReason : nil)
  }

  /// Continue always runs in the directory; a fork can when its start is available. A new
  /// sandbox has no directory.
  private var startsInDirectory: Bool {
    if choices.isSandbox { return false }
    if case .anotherDirectory = state.kind { return true }
    return startUnavailableReason == nil
  }

  private var directoryField: some View {
    LabeledContent("Directory") {
      HStack {
        TextField("Directory", text: $choices.directory)
          .labelsHidden()
          .font(Theme.codeFont)
          .accessibilityIdentifier("fork-directory")
        if !state.recentDirectories.isEmpty {
          Menu {
            ForEach(state.recentDirectories, id: \.self) { path in
              Button(path) { choices.directory = path }
            }
          } label: {
            Label("Recent directories", systemImage: "clock")
          }
          .labelStyle(.iconOnly)
          .fixedSize()
          .help("Recent directories")
          .accessibilityIdentifier("fork-recent-directories")
        }
        if let browse = actions.browse {
          Button("Browse Folders\u{2026}", systemImage: "folder") { isBrowsing = true }
            .labelStyle(.iconOnly)
            .help("Browse the host's folders")
            .accessibilityIdentifier("fork-browse-folders")
            .sheet(isPresented: $isBrowsing) {
              FolderBrowserView(
                initialPath: choices.directory.isEmpty ? nil : choices.directory,
                load: { path in await browse(choices.hostID, path) },
                choose: { path in
                  choices.directory = path
                  isBrowsing = false
                },
                cancel: { isBrowsing = false })
            }
        }
      }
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
