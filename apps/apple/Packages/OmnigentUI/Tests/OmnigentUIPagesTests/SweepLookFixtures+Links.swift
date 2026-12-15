import Foundation
import OmnigentPlatform

@testable import OmnigentUIComponents

/// Generic data for an approval link's sheet and a stale sandbox profile.
@MainActor
extension SweepLookFixtures {
  /// An `/approve/…` link's sheet: the request pending, or no longer.
  static func approvalLink(pending: Bool, in values: NativeViewContext) -> NativeView {
    return ApprovalLinkView(
      state: pending ? .pending(PreviewData.approval, .pending) : .resolved,
      respond: { _ in }, openSession: {}, done: {}
    ).makeView(in: values)
  }

  /// The new-session page on a branded server: its heading, and "Powered by Omnigent".
  static func brandedNewSession(in values: NativeViewContext) -> NativeView {
    return NewSessionPage(
      draft: .constant(""), composer: PreviewData.startComposer,
      actions: ComposerActions(send: {}), heading: "What should Acme build today?"
    ).makeView(
      in: values.setting(\.appBranding, AppBranding(appName: "Acme Agents", poweredBy: true)))
  }

  /// Settings › Account for an admin, with the Admin view switch.
  static func adminView(in values: NativeViewContext) -> NativeView {
    var actions = ServerSettingsActions()
    actions.setAdminView = { _ in }
    return LookFixtures.settings(
      NativeStack(
        spacing: Theme.Spacing.medium,
        views: [
          AccountSettingsPane(
            account: ServerAccountState(
              userID: "ada@example.com", isAdmin: true, canChangePassword: false,
              offersAdminView: true),
            actions: actions
          ).makeView(in: values)
        ]))
  }

  /// A harness's MCP servers with their Omnigent switches: on, locked, and none.
  static func mcpSwitches(in values: NativeViewContext) -> NativeView {
    var catalog = HarnessCatalogState()
    var github = HarnessCatalogState.Server(
      id: "github", title: "GitHub", detail: "api.github.com")
    github.omnigentSwitch = HarnessMcpSwitch(isOn: true)
    var jira = HarnessCatalogState.Server(
      id: "jira", title: "Jira", detail: "tools plugin", isOff: true)
    jira.omnigentSwitch = HarnessMcpSwitch(isOn: false, isLocked: true)
    catalog.servers = [github, jira, .init(id: "notes", title: "Notes")]
    return LookFixtures.settings(
      NativeStack(
        spacing: Theme.Spacing.medium,
        views: [
          HarnessCatalogList(
            catalog: catalog, tab: .mcpServers, openSkill: nil, openPlugin: { _ in },
            setServerEnabled: { _, _ in }
          ).makeView(in: values)
        ]))
  }

  /// The sandbox profile chip once the chosen profile changed on the server.
  static func staleProfile(in values: NativeViewContext) -> NativeView {
    let chosen = SandboxProfileOption(id: "p1", name: "Linux x86 32 GB", revision: "r1")
    let picker = SandboxProfilePicker(
      state: SandboxProfilesState(profiles: [chosen], selected: chosen, isStale: true),
      actions: SandboxProfilesActions(select: { _ in }))
    return NativeStack(
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large),
      views: [
        picker.makeView(in: values),
        values.formDetail(
          "This profile changed or is unavailable. Choose a profile again before launching."),
      ])
  }
}
