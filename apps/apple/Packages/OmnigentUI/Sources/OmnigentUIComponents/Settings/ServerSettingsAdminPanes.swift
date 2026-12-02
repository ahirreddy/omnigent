import OmnigentPlatform
import SwiftUI

/// Members: every account, with password reset and removal on password-account servers.
struct MembersPane: View {
  let members: [ServerMember]
  let actions: ServerSettingsActions
  var errorMessage: String?
  @State private var removing: ServerMember?
  @State private var newPassword: (member: String, password: String)?
  @State private var isInviting = false

  var body: some View {
    Section {
      if let invite = actions.invite {
        Button("Invite Member\u{2026}", systemImage: "person.badge.plus") { isInviting = true }
          .accessibilityIdentifier("settings.invite-member")
          .sheet(isPresented: $isInviting) {
            InviteMemberSheet(invite: invite, errorMessage: errorMessage)
          }
      }
      if members.isEmpty { Text("No members.").foregroundStyle(.secondary) }
      ForEach(members) { member in
        LabeledContent {
          HStack {
            if member.isAdmin { Text("Admin").foregroundStyle(.secondary) }
            if hasActions(member) { menu(member) }
          }
        } label: {
          HStack(spacing: Theme.Spacing.small) {
            AuthorAvatar(name: member.id)
            VStack(alignment: .leading) {
              Text(member.id)
              if !member.detail.isEmpty {
                Text(member.detail).font(.caption).foregroundStyle(.secondary)
              }
            }
          }
        }
      }
    } footer: {
      Text("Roles are set by the server's admin list.")
    }
    .confirmationDialog(
      "Remove \(removing?.id ?? "")?", isPresented: removingBinding, presenting: removing
    ) { member in
      Button("Remove", role: .destructive) { actions.removeMember?(member) }
    } message: { _ in
      Text("They are signed out and can no longer sign in.")
    }
    .alert(
      "New password for \(newPassword?.member ?? "")", isPresented: passwordBinding,
      presenting: newPassword
    ) { _ in
      Button("Copy") { Pasteboard.copy(newPassword?.password ?? "") }
      Button("Done", role: .cancel) {}
    } message: { reset in
      Text(
        "\(reset.password)\n\nShown once. Send it to them privately; their sessions were signed out."
      )
    }
  }

  /// Whether the member's menu would hold anything.
  private func hasActions(_ member: ServerMember) -> Bool {
    (member.canResetPassword && actions.resetPassword != nil)
      || (member.canRemove && actions.removeMember != nil)
  }

  private func menu(_ member: ServerMember) -> some View {
    Menu {
      if member.canResetPassword, let reset = actions.resetPassword {
        Button("Reset Password\u{2026}") {
          Task {
            if let password = await reset(member) { newPassword = (member.id, password) }
          }
        }
      }
      if member.canRemove, actions.removeMember != nil {
        Button("Remove\u{2026}", role: .destructive) { removing = member }
      }
    } label: {
      Image(systemName: "ellipsis.circle")
    }
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("Member actions")
  }

  private var removingBinding: Binding<Bool> {
    Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
  }

  private var passwordBinding: Binding<Bool> {
    Binding(get: { newPassword != nil }, set: { if !$0 { newPassword = nil } })
  }
}

/// A confirmation keeps its label while the table checks the latest permissions on approval.
struct PolicyRemoval {
  let name: String
  let confirm: @MainActor () -> Void
}

/// Policies: server-wide defaults applied to new sessions.
struct PoliciesPane: View {
  let policies: [ServerSettingRow]
  var templates: [PolicyTemplate] = []
  let actions: ServerSettingsActions
  var errorMessage: String?
  @State private var isAdding = false
  /// The policy whose removal is being confirmed.
  @State private var deleting: PolicyRemoval?

  private var addPolicy: some View {
    Group {
      if let add = actions.addPolicy {
        Button("Add Policy\u{2026}", systemImage: "plus") { isAdding = true }
          .accessibilityIdentifier("settings.add-policy")
          .sheet(isPresented: $isAdding) {
            AddPolicySheet(templates: templates, add: add, errorMessage: errorMessage)
          }
      }
    }
  }

  @ViewBuilder private var list: some View {
    #if os(macOS)
      VStack(alignment: .leading, spacing: 0) {
        if actions.addPolicy != nil {
          addPolicy.padding(Theme.Spacing.medium)
          Divider()
        }
        if policies.isEmpty {
          Text("No default policies.").foregroundStyle(.secondary).padding(Theme.Spacing.medium)
          Spacer(minLength: 0)
        } else {
          MacPolicyTable(
            rows: policies, setEnabled: actions.setPolicyEnabled,
            remove: actions.deletePolicy, requestRemoval: { deleting = $0 })
        }
        Divider()
        Text("Default policies apply to every new session on this server.")
          .font(.caption).foregroundStyle(.secondary).padding(Theme.Spacing.medium)
      }
    #else
      Section {
        addPolicy
        if policies.isEmpty { Text("No default policies.").foregroundStyle(.secondary) }
        ForEach(policies) { policy in
          HStack {
            Toggle(
              isOn: Binding(
                get: { policy.isEnabled }, set: { actions.setPolicyEnabled?(policy, $0) })
            ) {
              Text(policy.name)
              Text(policy.policyDetail)
            }
            .disabled(policy.isReadOnly || actions.setPolicyEnabled == nil)
            if !policy.isReadOnly, actions.deletePolicy != nil {
              Button(role: .destructive) {
                deleting = PolicyRemoval(name: policy.name) { actions.deletePolicy?(policy) }
              } label: {
                Image(systemName: "trash")
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("Delete \(policy.name)")
            }
          }
        }
      } footer: {
        Text("Default policies apply to every new session on this server.")
      }
    #endif
  }

  var body: some View {
    list
      .confirmationDialog(
        "Remove \(deleting?.name ?? "policy")?",
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        presenting: deleting
      ) { removal in
        Button("Remove", role: .destructive) { removal.confirm() }
      } message: { _ in
        Text(
          "This removes the global policy from all sessions. Existing session-level policies with the same handler are unaffected."
        )
      }
  }
}

extension ServerSettingRow {
  var policyDetail: String { isReadOnly ? "From the server's config file" : detail }
}

/// Sharing, with the web's labels and explanations: who can share sessions (each tier
/// described), public access, its maximum permission and whether new sessions start shared.
/// A control another setting overrides is disabled with the reason.
struct SharingPane: View {
  let sharing: SharingViewState?
  let actions: ServerSettingsActions

  var body: some View {
    if let sharing {
      let sharingOff = sharing.mode == "off"
      Section("Session sharing") {
        picker(
          ("Who can share", Self.tierDescription(sharing.mode)), sharing.mode,
          sharing.modeChoices, editable: sharing.modeEditable, change: SharingChange.mode)
      }
      Section("Public sharing") {
        Toggle(
          isOn: Binding(
            get: { sharing.publicSharing && !sharingOff },
            set: { actions.changeSharing?(.publicSharing($0)) })
        ) {
          Text("Public access")
          Text(
            sharingOff
              ? "Turn sharing on to use public access."
              : "Allow sharing a session with anyone who has the link and can sign in. When off, "
                + "new public grants are rejected; existing ones stay accessible and can be "
                + "revoked." + managedNote(sharing.publicSharingEditable))
        }
        .disabled(sharingOff || !sharing.publicSharingEditable || actions.changeSharing == nil)
        if let level = sharing.publicLevel, !sharing.publicLevelChoices.isEmpty {
          picker(
            (
              "Maximum public permission",
              "The maximum access a public link can grant. Lowering this to Read also limits "
                + "existing public Edit grants. Raising it does not upgrade Read grants."
                + managedNote(sharing.publicLevelEditable)
            ), level, sharing.publicLevelChoices, editable: sharing.publicLevelEditable,
            change: SharingChange.publicLevel)
        }
        if let defaultPublic = sharing.defaultPublic, !sharing.defaultPublicChoices.isEmpty {
          let blocked =
            sharingOff
            ? "Turn sharing on to change the default visibility."
            : sharing.publicSharing
              ? nil : "Turn on public access to change the default visibility."
          picker(
            (
              "Share new sessions by default",
              blocked
                ?? "New sessions start with public read access for anyone with the link who "
                + "can sign in. Owners can revoke it in Share. Existing sessions are unchanged."
                + managedNote(sharing.defaultPublicEditable)
            ), defaultPublic, sharing.defaultPublicChoices,
            editable: sharing.defaultPublicEditable && blocked == nil,
            change: SharingChange.defaultPublic)
        }
      }
    }
  }

  /// The web's explanation of each sharing tier.
  static func tierDescription(_ mode: String) -> String? {
    switch mode {
    case "on":
      "Anyone with manage access can share a session at any level (read, edit, or manage) and "
        + "toggle public / workspace read."
    case "read_only":
      "New shares are capped at read (view) access. Edit and manage grants are rejected."
    case "restricted_read_only":
      "Read-only, and sessions whose working directory is a home directory or the filesystem "
        + "root cannot be shared at all, not even read."
    case "off":
      "Sharing is disabled. No new grants can be created and the Share control is hidden."
    default: nil
    }
  }

  private func managedNote(_ editable: Bool) -> String {
    editable ? "" : " Managed by this deployment and can't be changed here."
  }

  private func picker(
    _ label: (title: String, detail: String?), _ value: String, _ choices: [SettingChoice],
    editable: Bool, change: @escaping (String) -> SharingChange
  ) -> some View {
    Picker(selection: Binding(get: { value }, set: { actions.changeSharing?(change($0)) })) {
      ForEach(choices) { Text($0.title).tag($0.id) }
    } label: {
      Text(label.title)
      if let detail = label.detail { Text(detail) }
    }
    .disabled(!editable || actions.changeSharing == nil)
  }
}

/// Admin › General (the web's `AdminGeneralPage`): where a nested agent may start, and Omni
/// Advisor's workspace switch, prompt and Run now.
struct AdminGeneralPane: View {
  let sharing: SharingViewState?
  var advisor: AdvisorViewState?
  let actions: ServerSettingsActions

  var body: some View {
    nestedAgents
    if let advisor, advisor.showsAdminControls {
      AdvisorAdminSections(state: advisor, actions: actions.advisor)
    }
  }

  @ViewBuilder private var nestedAgents: some View {
    if let sharing, let destinations = sharing.nestedAgentDestinations {
      Section("Nested agent destinations") {
        Picker(
          selection: Binding(
            get: { destinations },
            set: { actions.changeSharing?(.nestedAgentDestinations($0)) })
        ) {
          ForEach(sharing.nestedAgentDestinationChoices) { Text($0.title).tag($0.id) }
        } label: {
          Text("Nested agents start on")
          if let detail = Self.description(destinations) { Text(detail) }
        }
        .disabled(!sharing.nestedAgentDestinationsEditable || actions.changeSharing == nil)
        .accessibilityIdentifier("settings-nested-agent-destinations")
      }
    }
  }

  /// The web's explanation of each destination.
  static func description(_ destinations: String) -> String? {
    switch destinations {
    case "current_host":
      "New agents must run on the same host as the session they are added from."
    case "current_host_or_new_sandbox":
      "New agents can use the current host or start in a fresh managed sandbox."
    case "any_host":
      "New agents can use the current host, another connected host, or a fresh managed sandbox."
    default: nil
    }
  }
}
