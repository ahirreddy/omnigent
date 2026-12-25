import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct MCPPane: SettingsPane {
  let services: [MCPServiceRow]
  let actions: ServerSettingsActions
  var errorMessage: String?

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let results = NativeValue<[String: String]>.local([:])
    return ObservedContent {
      var rows = input.value.services.map { row($0, input: input, results: results, in: ctx) }
      if rows.isEmpty { rows.append(ctx.formDetail("No MCP services.")) }
      return ctx.group(
        footer:
          "Services agents can use with your accounts. Connected tools appear in new sessions.",
        rows)
    }
  }

  private static func row(
    _ service: MCPServiceRow, input: NativeValue<Self>,
    results: NativeValue<[String: String]>, in ctx: NativeViewContext
  ) -> NativeView {
    var buttons: [NativeView] = []
    if service.acceptsToken, !service.isConnected {
      buttons.append(
        ContentAction("Connect…", in: ctx) {
          ctx.presentSheet(
            "Connect \(service.name)", size: CGSize(width: 420, height: 240), showsDone: false
          ) { tokenSheet(service, input: input, in: $0) }
        })
    }
    if service.connectsInBrowser {
      buttons.append(
        ContentAction("Connect in Browser", in: ctx) { input.value.actions.openInBrowser?(.mcp) })
    }
    if service.isConnected {
      buttons.append(
        ContentAction("Test", in: ctx) {
          Task { results.value[service.id] = await input.value.actions.testMCP?(service) }
        })
    }
    if service.canDisconnect {
      buttons.append(
        ContentAction("Disconnect", in: ctx) {
          results.value[service.id] = nil
          input.value.actions.disconnectMCP?(service)
        })
    }
    let label = ObservedContent(
      { results.value[service.id] },
      { ctx.caption(service.name, detail: detail(service, testResult: $0)) })
    return ContentPair(label, hStack(10, buttons))
  }

  private static func tokenSheet(
    _ service: MCPServiceRow, input: NativeValue<Self>, in sheet: NativeViewContext
  ) -> NativeView {
    let (token, connecting, failed) = (
      NativeValue.local(""), NativeValue.local(false), NativeValue.local(false)
    )
    let field = ContentField(
      "Personal access token",
      text: NativeValue({ token.value }, { (token.value, failed.value) = ($0, false) }),
      secure: true, in: sheet)
    let error = ObservedContent {
      failed.value
        ? sheet.errorView(input.value.errorMessage ?? "The token was not accepted.")
          .named("mcp-token-error") : nil
    }
    let connect = sheet.submitButton(
      "Connect", primary: true,
      enabled: { !cleanedToken(token.value).isEmpty && !connecting.value },
      action: {
        (connecting.value, failed.value) = (true, false)
        Task { [value = cleanedToken(token.value)] in
          let connected = await input.value.actions.connectMCP?(service, value) == true
          connecting.value = false
          if connected { sheet.dismiss() } else { failed.value = true }
        }
      })
    field.onSubmit = connect.submit
    return vStack(
      12, insets: ContentInsets(16),
      [
        sheet.group("Connect \(service.name)", [field, error]),
        sheet.bar([sheet.spinner(connecting), sheet.cancelButton(), connect]),
      ])
  }

  static func cleanedToken(_ typed: String) -> String { typed.trimmed }
  static func detail(_ service: MCPServiceRow, testResult: String?) -> String {
    if service.isConnected, let testResult { return testResult }
    let status = service.isConnected ? "Connected" : "Not connected"
    let count = service.tools.count
    let tools = count == 0 ? "" : " \u{00B7} \(count) \(count == 1 ? "tool" : "tools")"
    return service.detail.isEmpty ? status + tools : "\(service.detail) \u{00B7} \(status)\(tools)"
  }
}

struct IntegrationsPane: SettingsPane {
  let connections: [ProviderConnectionRow]
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    ObservedContent {
      var rows = input.value.connections.map { connection -> NativeView in
        let action = ContentAction(
          connection.isConnected ? "Disconnect" : "Connect in Browser", in: ctx
        ) {
          if connection.isConnected {
            input.value.actions.disconnectProvider?(connection)
          } else {
            input.value.actions.openInBrowser?(.integrations)
          }
        }
        return ContentPair(ctx.caption(connection.name, detail: status(connection)), action)
      }
      if rows.isEmpty { rows.append(ctx.formDetail("No integrations.")) }
      return ctx.group(
        footer:
          "Connecting signs in on the server's web page in your browser. Refresh this pane afterwards.",
        rows)
    }
  }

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

struct GitSettingsPane: SettingsPane {
  let archiveWorktreeCleanup: Bool

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let store = ctx.settingsDefaults
    return settingsForm(in: ctx) { col in
      let fresh = col.toggle(
        "Always use a random worktree",
        detail:
          "Start new sessions in a fresh randomly named git worktree. A project's own setting overrides this.",
        identifier: "settings.git.always-use-worktree",
        isOn: store.setting(GitPreferences.alwaysUseWorktreeKey, default: false))
      let defaultBranch = NativeValue(
        { store.string(forKey: GitPreferences.defaultBaseBranchKey) ?? "" },
        { store.set($0, forKey: GitPreferences.defaultBaseBranchKey) })
      let field = ContentField("e.g. main", text: defaultBranch, in: ctx)
      col.onUpdate { _ in field.bind(defaultBranch) }
      field.field.configureAccessibility(label: "Default base branch")
      let branch = ContentPair(
        ctx.caption(
          "Default base branch",
          detail: "Pre-filled as the base when you name a new worktree branch."),
        SizedContent(field, width: 180))
      let deletion = NativeValue(
        { store.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey) ?? "" },
        { store.set($0, forKey: GitPreferences.deleteWorktreesOnArchiveKey) })
      let option = col.choice(
        "When archiving a worktree session",
        detail: "Deleting removes uncommitted changes. The branch is kept.",
        identifier: "settings.git.archive", selection: deletion, choices: ["", "true", "false"]
      ) {
        $0 == "true"
          ? "Delete the worktree" : $0 == "false" ? "Keep the worktree" : "Ask each time"
      }
      return [
        ObservedContent(
          { input.value.archiveWorktreeCleanup },
          {
            ctx.group(
              "Worktrees", footer: "Saved on this \(SettingsDevice.name).",
              $0 ? [fresh, branch, option] : [fresh, branch])
          })
      ]
    }
  }
}

private func sharingChoice(
  _ title: String, detail: String?, id: String, value: String, choices: [SettingChoice],
  editable: Bool, in ctx: NativeViewContext, actions: ServerSettingsActions,
  change: @escaping (String) -> SharingChange
) -> NativeView {
  let values = ctx.setting(\.isEnabled, ctx.isEnabled && editable && actions.changeSharing != nil)
  return settingsForm(in: values) {
    [
      $0.pick(
        title, detail: detail, id: id,
        selection: NativeValue({ value }, { actions.changeSharing?(change($0)) }), options: choices)
    ]
  }
}

struct SharingPane: SettingsPane {
  let sharing: SharingViewState?
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    ObservedContent {
      guard let sharing = input.value.sharing else { return nil }
      let choice = sharingChoice(
        "Who can share", detail: tierDescription(sharing.mode), id: "settings.sharing.mode",
        value: sharing.mode, choices: sharing.modeChoices, editable: sharing.modeEditable, in: ctx,
        actions: input.value.actions, change: SharingChange.mode)
      return vStack(
        16, [ctx.group("Session sharing", [choice]), input.value.publicSharing(sharing, in: ctx)])
    }
  }

  private func publicSharing(_ sharing: SharingViewState, in ctx: NativeViewContext) -> NativeView {
    let sharingOff = sharing.mode == "off"
    let detail: LocalizedStringResource =
      sharingOff
      ? "Turn sharing on to use public access."
      : "Allow sharing a session with anyone who has the link and can sign in. When off, new public grants are rejected; existing ones stay accessible and can be revoked.\(managedNote(sharing.publicSharingEditable))"
    var rows: [NativeView] = [
      ctx.switchRow(
        "Public access", detail: detail, id: "settings.sharing.public-access",
        isOn: NativeValue(
          { sharing.publicSharing && !sharingOff }, { actions.changeSharing?(.publicSharing($0)) }
        ),
        enabled: !sharingOff && sharing.publicSharingEditable && actions.changeSharing != nil)
    ]
    if let level = sharing.publicLevel, !sharing.publicLevelChoices.isEmpty {
      rows.append(
        sharingChoice(
          "Maximum public permission",
          detail: "The maximum access a public link can grant. Lowering this to Read also limits "
            + "existing public Edit grants. Raising it does not upgrade Read grants."
            + managedNote(sharing.publicLevelEditable),
          id: "settings.sharing.public-permission", value: level,
          choices: sharing.publicLevelChoices, editable: sharing.publicLevelEditable, in: ctx,
          actions: actions, change: SharingChange.publicLevel))
    }
    if let visibility = sharing.defaultPublic, !sharing.defaultPublicChoices.isEmpty {
      let blocked =
        sharingOff
        ? "Turn sharing on to change the default visibility."
        : sharing.publicSharing ? nil : "Turn on public access to change the default visibility."
      rows.append(
        sharingChoice(
          "Share new sessions by default",
          detail: blocked
            ?? "New sessions start with public read access for anyone with the link who "
            + "can sign in. Owners can revoke it in Share. Existing sessions are unchanged."
            + managedNote(sharing.defaultPublicEditable),
          id: "settings.sharing.default", value: visibility, choices: sharing.defaultPublicChoices,
          editable: sharing.defaultPublicEditable && blocked == nil, in: ctx, actions: actions,
          change: SharingChange.defaultPublic))
    }
    return ctx.group("Public sharing", rows)
  }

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

struct AdminGeneralPane: SettingsPane {
  let sharing: SharingViewState?
  var advisor: AdvisorViewState?
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let nested = ObservedContent {
      guard let sharing = input.value.sharing, let destinations = sharing.nestedAgentDestinations
      else { return nil }
      return ctx.group(
        "Nested agent destinations",
        [
          sharingChoice(
            "Nested agents start on", detail: description(destinations),
            id: "settings-nested-agent-destinations", value: destinations,
            choices: sharing.nestedAgentDestinationChoices,
            editable: sharing.nestedAgentDestinationsEditable, in: ctx,
            actions: input.value.actions, change: SharingChange.nestedAgentDestinations)
        ])
    }
    let advisor = ObservedContent(
      { input.value.advisor?.showsAdminControls == true },
      {
        $0
          ? AdvisorAdminSections.controls(
            .readOnly {
              AdvisorAdminSections(
                state: input.value.advisor ?? AdvisorViewState(settings: .loading),
                actions: input.value.actions.advisor)
            }, in: ctx) : nil
      })
    return vStack(16, [nested, advisor])
  }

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
