import Foundation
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
