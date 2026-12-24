import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// MCP services and the caller's connections.
struct MCPPane: SettingsPane {
  let services: [MCPServiceRow]
  let actions: ServerSettingsActions
  var errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let results = NativeValue.local([String: String]())
    return ObservedContent {
      var rows = input.value.services.map { service in
        row(service, input: input, results: results, in: context)
      }
      if rows.isEmpty { rows.append(context.formDetail("No MCP services.")) }
      return settingsGroup(
        footer:
          "Services agents can use with your accounts. Connected tools appear in new sessions.",
        in: context, rows: rows)
    }
  }

  private static func row(
    _ service: MCPServiceRow, input: NativeValue<Self>,
    results: NativeValue<[String: String]>, in context: NativeViewContext
  ) -> NativeView {
    let actions = NativeStack(.horizontal, spacing: 10)
    if service.acceptsToken, !service.isConnected {
      actions.append(
        ContentAction("Connect…", in: context) {
          context.presentSheet(
            "Connect \(service.name)", size: CGSize(width: 420, height: 240),
            showsDone: false
          ) { sheet in
            tokenSheet(service, input: input, in: sheet)
          }
        })
    }
    if service.connectsInBrowser {
      actions.append(
        ContentAction("Connect in Browser", in: context) {
          input.value.actions.openInBrowser?(.mcp)
        })
    }
    if service.isConnected {
      actions.append(
        ContentAction("Test", in: context) {
          Task { results.value[service.id] = await input.value.actions.testMCP?(service) }
        })
    }
    if service.canDisconnect {
      actions.append(
        ContentAction("Disconnect", in: context) {
          results.value[service.id] = nil
          input.value.actions.disconnectMCP?(service)
        })
    }
    let label = ObservedContent(
      reading: { results.value[service.id] },
      render: { result in
        context.settingsCaption(service.name, detail: detail(service, testResult: result))
      })
    return ContentPair(label, actions)
  }

  private static func tokenSheet(
    _ service: MCPServiceRow, input: NativeValue<Self>,
    in sheet: NativeViewContext
  ) -> NativeView {
    let token = NativeValue.local("")
    let connecting = NativeValue.local(false)
    let failed = NativeValue.local(false)
    let field = ContentField(
      "Personal access token",
      text: NativeValue(
        get: { token.value },
        set: {
          token.value = $0
          failed.value = false
        }),
      secure: true, in: sheet)
    let error = ObservedContent {
      guard failed.value else { return nil }
      let message = sheet.settingsError(input.value.errorMessage ?? "The token was not accepted.")
      message.identify("mcp-token-error")
      return message
    }
    let connect = SettingsSubmit("Connect", primary: true, in: sheet) {
      !cleanedToken(token.value).isEmpty && !connecting.value
    } action: {
      connecting.value = true
      failed.value = false
      Task { [value = cleanedToken(token.value)] in
        let connected = await input.value.actions.connectMCP?(service, value) == true
        connecting.value = false
        if connected { sheet.dismiss() } else { failed.value = true }
      }
    }
    field.onSubmit = connect.submit
    return NativeStack(
      spacing: 12, insets: ContentInsets(16),
      views: [
        settingsGroup("Connect \(service.name)", in: sheet, rows: [field, error]),
        sheet.settingsActions([sheet.settingsProgress(connecting), sheet.settingsCancel(), connect]
        ),
      ])
  }

  /// The token to send: copying one often brings a stray space or newline along.
  static func cleanedToken(_ typed: String) -> String {
    typed.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The row's second line: the last test's result while connected, else what it is.
  static func detail(_ service: MCPServiceRow, testResult: String?) -> String {
    if service.isConnected, let testResult { return testResult }
    let status = service.isConnected ? "Connected" : "Not connected"
    let count = service.tools.count
    let tools = count == 0 ? "" : " \u{00B7} \(count) \(count == 1 ? "tool" : "tools")"
    return service.detail.isEmpty ? status + tools : "\(service.detail) \u{00B7} \(status)\(tools)"
  }

}

/// Provider accounts the server's sandboxes use for the caller.
struct IntegrationsPane: SettingsPane {
  let connections: [ProviderConnectionRow]
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    ObservedContent {
      var rows = input.value.connections.map { connection -> NativeView in
        let name = connection.isConnected ? "Disconnect" : "Connect in Browser"
        let action = ContentAction(name, in: context) {
          if connection.isConnected {
            input.value.actions.disconnectProvider?(connection)
          } else {
            input.value.actions.openInBrowser?(.integrations)
          }
        }
        return ContentPair(
          context.settingsCaption(connection.name, detail: status(connection)), action)
      }
      if rows.isEmpty { rows.append(context.formDetail("No integrations.")) }
      return settingsGroup(
        footer:
          "Connecting signs in on the server's web page in your browser. Refresh this pane afterwards.",
        in: context, rows: rows)
    }
  }
  /// Who is connected. A connected provider may not name its account.
  static func status(_ connection: ProviderConnectionRow) -> String {
    guard connection.isConnected else { return "Not connected" }
    return connection.account.map { "Connected as \($0)" } ?? "Connected"
  }
}
/// Device-local Git preferences under the web's keys; the new-session form reads them.
public enum GitPreferences {
  /// Start new sessions in a fresh random worktree (`true`/`false`).
  public static let alwaysUseWorktreeKey = "omnigent:always-use-worktree"
  /// The base branch pre-filled for a new worktree branch.
  public static let defaultBaseBranchKey = "omnigent:default-base-branch"
  /// Remove a session's worktree when it is archived: `true`, `false`, or unset to ask.
  public static let deleteWorktreesOnArchiveKey = "omnigent:delete-worktrees-on-archive"
}

/// Worktree defaults for new sessions on this device.
struct GitSettingsPane: SettingsPane {
  let archiveWorktreeCleanup: Bool

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let store = context.settingsDefaults
    let form = SettingsColumn(in: context)
    let fresh = form.toggle(
      "Always use a random worktree",
      detail:
        "Start new sessions in a fresh randomly named git worktree. A project's own setting overrides this.",
      identifier: "settings.git.always-use-worktree",
      isOn: store.setting(GitPreferences.alwaysUseWorktreeKey, default: false))
    let defaultBranch = NativeValue(
      get: { store.string(forKey: GitPreferences.defaultBaseBranchKey) ?? "" },
      set: { store.set($0, forKey: GitPreferences.defaultBaseBranchKey) })
    let field = ContentField("e.g. main", text: defaultBranch, in: context)
    form.onUpdate { _ in field.bind(defaultBranch) }
    field.field.describeContent("Default base branch")
    let branch = ContentPair(
      context.settingsCaption(
        "Default base branch",
        detail: "Pre-filled as the base when you name a new worktree branch."),
      SizedContent(field, width: 180))
    let deletion = NativeValue(
      get: { store.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey) ?? "" },
      set: { store.set($0, forKey: GitPreferences.deleteWorktreesOnArchiveKey) })
    let option = form.choice(
      "When archiving a worktree session",
      detail: "Deleting removes uncommitted changes. The branch is kept.",
      identifier: "settings.git.archive", selection: deletion, choices: ["", "true", "false"]
    ) {
      switch $0 {
      case "true": "Delete the worktree"
      case "false": "Keep the worktree"
      default: "Ask each time"
      }
    }
    let rows = ObservedContent(
      reading: { input.value.archiveWorktreeCleanup },
      render: { cleanup in
        settingsGroup(
          "Worktrees", footer: "Saved on this \(SettingsDevice.name).", in: context,
          rows: cleanup ? [fresh, branch, option] : [fresh, branch])
      })
    form.stack.append(rows)
    form.apply(context)
    return form
  }
}

// MARK: - SharingSettingsPane

/// Server-owned choices share an action and opt out of editing independently.
private struct SharingChoice {
  let title: String
  let detail: String?
  let identifier: String
  let value: String
  let choices: [SettingChoice]
  let editable: Bool

  func control(
    in context: NativeViewContext, actions: ServerSettingsActions,
    change: @escaping (String) -> SharingChange
  ) -> NativeView {
    let values = context.setting(
      \.isEnabled, context.isEnabled && editable && actions.changeSharing != nil)
    let form = SettingsColumn(in: values)
    let selection = NativeValue(get: { value }, set: { actions.changeSharing?(change($0)) })
    form.stack.append(
      form.choice(
        title, detail: detail, identifier: identifier, selection: selection,
        choices: choices.map(\.id)
      ) { id in choices.first { $0.id == id }?.title ?? id })
    form.apply(values)
    return form
  }
}

/// Public links and their maximum and default grants depend on the current sharing tier.
struct SharingPane: SettingsPane {
  let sharing: SharingViewState?
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    ObservedContent {
      guard let sharing = input.value.sharing else { return nil }
      let choice = SharingChoice(
        title:
          "Who can share", detail: tierDescription(sharing.mode),
        identifier: "settings.sharing.mode", value: sharing.mode, choices: sharing.modeChoices,
        editable: sharing.modeEditable
      ).control(
        in: context, actions: input.value.actions,
        change: SharingChange.mode)
      return NativeStack(
        spacing: 16,
        views: [
          settingsGroup("Session sharing", in: context, rows: [choice]),
          input.value.publicSharing(sharing, in: context),
        ])
    }
  }

  private func publicSharing(_ sharing: SharingViewState, in context: NativeViewContext)
    -> NativeView
  {
    let sharingOff = sharing.mode == "off"
    let note = managedNote(sharing.publicSharingEditable)
    let detail: LocalizedStringResource =
      sharingOff
      ? "Turn sharing on to use public access."
      : "Allow sharing a session with anyone who has the link and can sign in. When off, new public grants are rejected; existing ones stay accessible and can be revoked.\(note)"
    let publicRow = SettingsSwitchRow(
      title: "Public access", detail: detail,
      identifier: "settings.sharing.public-access",
      isOn: NativeValue(
        get: { sharing.publicSharing && !sharingOff },
        set: { actions.changeSharing?(.publicSharing($0)) }))
    let active = !sharingOff && sharing.publicSharingEditable && actions.changeSharing != nil
    var rows: [NativeView] = [
      publicRow.makeView(in: context.setting(\.isEnabled, context.isEnabled && active))
    ]
    if let level = sharing.publicLevel, !sharing.publicLevelChoices.isEmpty {
      rows.append(
        SharingChoice(
          title:
            "Maximum public permission",
          detail: "The maximum access a public link can grant. Lowering this to Read also limits "
            + "existing public Edit grants. Raising it does not upgrade Read grants."
            + managedNote(sharing.publicLevelEditable),
          identifier: "settings.sharing.public-permission", value: level,
          choices: sharing.publicLevelChoices, editable: sharing.publicLevelEditable
        ).control(in: context, actions: actions, change: SharingChange.publicLevel))
    }
    if let visibility = sharing.defaultPublic, !sharing.defaultPublicChoices.isEmpty {
      let blocked =
        sharingOff
        ? "Turn sharing on to change the default visibility."
        : sharing.publicSharing ? nil : "Turn on public access to change the default visibility."
      rows.append(
        SharingChoice(
          title:
            "Share new sessions by default",
          detail: blocked
            ?? "New sessions start with public read access for anyone with the link who "
            + "can sign in. Owners can revoke it in Share. Existing sessions are unchanged."
            + managedNote(sharing.defaultPublicEditable), identifier: "settings.sharing.default",
          value: visibility, choices: sharing.defaultPublicChoices,
          editable: sharing.defaultPublicEditable && blocked == nil
        ).control(in: context, actions: actions, change: SharingChange.defaultPublic))
    }
    return settingsGroup("Public sharing", in: context, rows: rows)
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

}

/// Nested agent destinations and workspace-level Advisor controls.
struct AdminGeneralPane: SettingsPane {
  let sharing: SharingViewState?
  var advisor: AdvisorViewState?
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let nested = ObservedContent {
      guard let sharing = input.value.sharing, let destinations = sharing.nestedAgentDestinations
      else {
        return nil
      }
      let choice = SharingChoice(
        title:
          "Nested agents start on", detail: description(destinations),
        identifier: "settings-nested-agent-destinations", value: destinations,
        choices: sharing.nestedAgentDestinationChoices,
        editable: sharing.nestedAgentDestinationsEditable
      ).control(
        in: context, actions: input.value.actions, change: SharingChange.nestedAgentDestinations)
      return settingsGroup("Nested agent destinations", in: context, rows: [choice])
    }
    let advisor = ObservedContent(
      reading: { input.value.advisor?.showsAdminControls == true },
      render: { show in
        guard show else { return nil }
        let source = NativeValue(
          get: {
            AdvisorAdminSections(
              state: input.value.advisor ?? AdvisorViewState(settings: .loading),
              actions: input.value.actions.advisor)
          }, set: { _ in })
        return AdvisorAdminSections.controls(source, in: context)
      })
    return NativeStack(spacing: 16, views: [nested, advisor])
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
