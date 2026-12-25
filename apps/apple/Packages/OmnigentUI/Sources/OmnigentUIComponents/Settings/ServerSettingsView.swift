import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Server settings appear in a split view on Mac and a navigation stack on iOS.
public struct ServerSettingsView: SettingsContent {
  fileprivate let state: ServerSettingsViewState
  fileprivate let selectedServer: NativeValue<String?>
  fileprivate let selectedPane: NativeValue<ServerSettingsPane?>?
  fileprivate let actions: ServerSettingsActions
  fileprivate let leadingSections: NativeView?
  fileprivate let pushPane: (@MainActor (ServerSettingsPane) -> Void)?
  fileprivate let hostedPane: @MainActor (ServerSettingsPane) -> NativeView?
  static let paneListWidth: CGFloat = 200
  static let minimumSize = CGSize(width: 440, height: 400)
  /// The host can prepend device settings and supply a pane backed by the app's own stores.
  public init(
    state: ServerSettingsViewState, selectedServer: NativeValue<String?>,
    selectedPane: NativeValue<ServerSettingsPane?>? = nil, actions: ServerSettingsActions,
    leadingSections: NativeView? = nil, pushPane: (@MainActor (ServerSettingsPane) -> Void)? = nil,
    hostedPane: @escaping @MainActor (ServerSettingsPane) -> NativeView? = { _ in nil }
  ) {
    (self.state, self.selectedServer, self.selectedPane, self.actions) = (
      state, selectedServer, selectedPane, actions
    )
    (self.leadingSections, self.pushPane, self.hostedPane) = (leadingSections, pushPane, hostedPane)
  }
  /// Builds the navigation list for this server's settings.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let list = ServerSettingsList(frame: .zero)
    list.apply(self, in: context)
    return list
  }
  /// Refreshes the server settings list and its actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ServerSettingsList)?.apply(self, in: context)
  }
  /// A pushed or embedded pane with its own loading and error presentation.
  public func makePane(_ pane: ServerSettingsPane, in context: NativeViewContext) -> NativeView {
    let detail = ServerSettingsDetail(frame: .zero)
    detail.apply(self, pane: pane, in: context)
    return detail
  }
  /// Applies the selected pane and latest server state to an existing detail view.
  public func updatePane(
    _ pane: ServerSettingsPane, view: NativeView, in context: NativeViewContext
  ) { (view as? ServerSettingsDetail)?.apply(self, pane: pane, in: context) }
  fileprivate func form(_ pane: ServerSettingsPane?) -> (any SettingsPane)? {
    switch pane {
    case .account: AccountSettingsPane(account: state.account, actions: actions)
    case .mcp:
      MCPPane(services: state.mcpServices, actions: actions, errorMessage: state.errorMessage)
    case .integrations: IntegrationsPane(connections: state.connections, actions: actions)
    case .git: GitSettingsPane(archiveWorktreeCleanup: state.archiveWorktreeCleanup)
    case .sessions: SessionTitleInstructionsPane(state: state.titleInstructions, actions: actions)
    case .advisor: AdvisorSettingsPane(state: state.advisor, actions: actions.advisor)
    case .importSessions:
      ImportSessionsPane(hosts: state.importHosts, sources: state.importSources, actions: actions)
    case .archived:
      ArchivedSessionsPane(
        sessions: state.archived, info: state.archivedInfo, projects: state.archivedProjects,
        hasMore: state.hasMoreArchived, actions: actions,
        selectedProject: state.selectedArchiveProject, revision: state.archiveProjectRevision,
        projectFailure: state.archiveProjectFailure)
    case .adminGeneral:
      AdminGeneralPane(sharing: state.sharing, advisor: state.advisor, actions: actions)
    case .members:
      MembersPane(
        members: state.members, accountsEnabled: state.account?.canChangePassword ?? false,
        currentUserID: state.account?.userID, actions: actions, errorMessage: state.errorMessage)
    case .policies:
      PoliciesPane(
        policies: state.policies, templates: state.policyTemplates, actions: actions,
        errorMessage: state.errorMessage)
    case .sharing: SharingPane(sharing: state.sharing, actions: actions)
    default: nil
    }
  }
  fileprivate func fallback(_ pane: ServerSettingsPane?, in ctx: NativeViewContext) -> NativeView {
    guard pane == .harnesses else {
      return ctx.formDetail(
        pane == nil
          ? "Sign in to a server to see its settings." : "Custom agents are not available here.")
    }
    let canEdit = !state.isSaving && actions.setHarnessEnabled != nil
    return ctx.group(
      state.harnesses.map { harness in
        settingsRow(
          leading: HarnessGlyph(harness: harness.harness, size: 18).makeView(in: ctx),
          ctx.switchRow(
            "\(harness.name)", detail: "\(harness.note ?? "")",
            id: "settings.harness-\(harness.id)",
            isOn: NativeValue({ harness.isEnabled }, { actions.setHarnessEnabled?(harness, $0) }),
            enabled: canEdit))
      })
  }
}
private final class ServerSettingsList: NativeSlot {
  private let selection = NativeObservation()
  func apply(_ source: ServerSettingsView, in ctx: NativeViewContext) {
    identify("server-settings")
    applyPlatform(source, in: ctx.setting(\.presentationAnchor, self))
  }
  #if os(macOS)
    private let localPane = NativeValue<ServerSettingsPane?>.local(nil)
    private let detail = ServerSettingsDetail(frame: .zero)
    private var navigation: ServerNavigationColumn?
    private func applyPlatform(_ source: ServerSettingsView, in values: NativeViewContext) {
      let selected = source.selectedPane ?? localPane
      selection.bind(
        { [source.selectedServer.value, selected.value?.rawValue] },
        update: { [weak self] _ in
          guard let self else { return }
          let panes = source.state.panes
          let shown = selected.value.flatMap { panes.contains($0) ? $0 : nil } ?? panes.first
          if navigation == nil {
            let column = ServerNavigationColumn(frame: .zero)
            navigation = column
            let split = NativeStack(.horizontal, alignment: .fill)
            split.append(column, fixed: ServerSettingsView.paneListWidth)
            split.append(contentDivider(vertical: true), fixed: 1)
            split.append(detail, share: 1)
            content = split
          }
          navigation?.apply(
            panes: panes, selectedPane: shown, selectPane: { selected.value = $0 },
            servers: source.state.servers, selectedServer: source.selectedServer, in: values)
          detail.apply(source, pane: shown, in: values)
        })
    }
  #else
    private let (leading, rows) = (NativeSlot(), NativeSlot())
    private weak var presented: NativeView?
    private var (presentedPane, loadedServer): (ServerSettingsPane?, String?) = (nil, nil)
    private var didLoad = false
    private func applyPlatform(_ source: ServerSettingsView, in values: NativeViewContext) {
      if content == nil { content = values.scrollPage([leading, rows], spacing: 18) }
      leading.content = source.leadingSections
      selection.bind(
        { source.selectedServer.value },
        update: { [weak self] _ in
          guard let self else { return }
          rows.content = phoneRows(source, in: values)
          if let presented, let presentedPane {
            source.updatePane(presentedPane, view: presented, in: values)
          }
          let server = source.selectedServer.value
          guard !didLoad || loadedServer != server else { return }
          (didLoad, loadedServer) = (true, server)
          Task { [weak self] in if self?.loadedServer == server { source.actions.loadServer?() } }
        })
    }
    private func phoneRows(_ source: ServerSettingsView, in ctx: NativeViewContext) -> NativeView {
      let servers = source.state.servers
      return settingsForm(in: ctx) { col in
        var sections: [NativeView] = []
        if servers.count > 1 {
          sections.append(
            ctx.group([
              col.choice(
                "Server", identifier: "server-settings-picker", selection: source.selectedServer,
                choices: servers.map { Optional($0.id) }
              ) {
                id in servers.first { $0.id == id }?.name ?? "Server"
              }
            ]))
        }
        if let error = source.state.errorMessage { sections.append(ctx.errorView(error)) }
        let groups = ServerPaneSections(source.state.panes)
        let name = servers.first { $0.id == source.selectedServer.value }?.name ?? "Server"
        for (title, panes) in [
          (name as String?, groups.general), ("Customize", groups.customize),
          ("Admin", groups.admin), (nil, groups.hasArchived ? [.archived] : []),
        ] where !panes.isEmpty {
          sections.append(
            ctx.group(
              title,
              panes.map { pane in
                ctx.listLink(
                  pane.title, symbol: pane.systemImage, id: "server-settings-pane-\(pane.rawValue)",
                  iconSize: 24
                ) { [weak self] in
                  if let push = source.pushPane {
                    push(pane)
                  } else {
                    ctx.presentSheet(pane.title) { sheet in
                      let view = source.makePane(pane, in: sheet)
                      self?.presentedPane = pane
                      self?.presented = view
                      return view
                    }
                  }
                }
              }))
        }
        return sections
      }
    }
  #endif
}
private final class ServerSettingsDetail: NativeSlot {
  private struct Key: Equatable {
    let server: String?
    let user: String?
    let pane: ServerSettingsPane?
  }
  private var (key, load): (Key?, Task<Void, Never>?) = (nil, nil)
  private var hosted = false
  private var reveal: NativeSettingsReveal?
  private let (page, error) = (NativeSlot(), NativeSlot())
  private let loading = LoadingCaptionView(title: "Loading…")
  private let shield = NativeView(frame: .zero)
  deinit { load?.cancel() }
  func apply(_ source: ServerSettingsView, pane: ServerSettingsPane?, in ctx: NativeViewContext) {
    let next = Key(
      server: source.selectedServer.value, user: source.state.account?.userID, pane: pane)
    let changed = next != key
    let reload = next.pane != key?.pane || next.server != key?.server || key == nil
    key = next
    var values = ctx.setting(\.presentationAnchor, self)
    prepareReveal(&values)
    if changed {
      identify(pane.map { "server-settings-\($0.rawValue)" } ?? "server-settings-none")
      page.content = pane.flatMap(source.hostedPane)
      hosted = page.content != nil
      let column = vStack(10, insets: hosted ? .zero : ContentInsets(12), [error, loading])
      if pane == .archived || hosted {
        column.append(page, share: 1)
        content = column
      } else {
        column.append(page)
        content = NativeScrollPane(content: column)
      }
    }
    let state = source.state
    if !hosted {
      if let form = source.form(pane) {
        if page.content.map(form.refresh) != true { page.content = form.makeView(in: values) }
      } else {
        page.content = source.fallback(pane, in: values)
      }
    }
    (error.content, error.isHidden, loading.isHidden) = (
      state.errorMessage.map(values.errorView), state.errorMessage == nil, !state.isLoading
    )
    let busy = state.isSaving && !hosted
    lockPlatform(busy)
    page.setOpacity(busy ? 0.55 : 1)
    invalidateMeasurement()
    if reload {
      load?.cancel()
      if let pane {
        load = Task { [weak self] in
          if self != nil, !Task.isCancelled { source.actions.load?(pane) }
        }
      }
    }
    finishReveal()
  }
  #if os(macOS)
    private func prepareReveal(_ values: inout NativeViewContext) {}
    private func finishReveal() {}
    private func lockPlatform(_ busy: Bool) {
      if busy {
        if let window = unsafe window, let focused = window.firstResponder as? NSView,
          focused.isDescendant(of: page)
        {
          window.makeFirstResponder(nil)
        }
        if shield.parentView == nil { addSubview(shield) }
      } else {
        shield.removeFromSuperview()
      }
    }
  #else
    private func prepareReveal(_ values: inout NativeViewContext) {
      if reveal == nil, let request = values.settingsRevealRequest {
        reveal = NativeSettingsReveal(request: request)
        reveal?.changed = { [weak self] in self?.finishReveal() }
      }
      reveal?.update(&values)
    }
    private func finishReveal() {
      var ctx = NativeViewContext(view: self)
      reveal?.update(&ctx)
      reveal?.reveal(in: page)
    }
    private func lockPlatform(_ busy: Bool) {
      if busy { page.endEditing(true) }
      page.setInteractionEnabled(!busy)
    }
  #endif
}
struct ServerPaneSections {
  let general: [ServerSettingsPane]
  let customize: [ServerSettingsPane]
  let admin: [ServerSettingsPane]
  let hasArchived: Bool
  init(_ panes: [ServerSettingsPane]) {
    let hasCustomize = panes.contains(.customAgents)
    func inCustomize(_ pane: ServerSettingsPane) -> Bool {
      hasCustomize && (pane == .harnesses || pane == .customAgents)
    }
    general = panes.filter { !$0.isAdmin && $0 != .archived && !inCustomize($0) }
    customize = panes.filter(inCustomize)
    admin = panes.filter(\.isAdmin)
    hasArchived = panes.contains(.archived)
  }
}
struct AccountSettingsPane: SettingsPane {
  let account: ServerAccountState?
  let actions: ServerSettingsActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let identity = ObservedContent {
      guard let account = input.value.account else { return nil }
      let name = vStack(2, [contentLabel(account.userID, font: ctx.font(.body), selectable: true)])
      if account.isAdmin { name.append(ctx.formDetail("Administrator")) }
      let trailing: [NativeView] =
        input.value.actions.signOut.map { signOut in
          [
            ContentAction("Sign Out…", in: ctx) {
              ctx.confirm(
                "Sign out of this server?",
                message: "Windows on this server return to the sign-in screen.", accept: "Sign Out",
                action: signOut)
            }
          ]
        } ?? []
      return ctx.group(
        "Signed in as",
        [
          settingsRow(leading: contentIcon("person.crop.circle"), name, trailing: trailing).named(
            "settings.account.identity")
        ])
    }
    let administration = ObservedContent {
      guard let account = input.value.account, account.offersAdminView else { return nil }
      return ctx.group(
        "Administration",
        [
          ctx.switchRow(
            "Admin view", detail: "Turn off to use your normal session access.",
            id: "settings.account.admin-view",
            isOn: NativeValue({ account.adminViewOn }, { input.value.actions.setAdminView?($0) }),
            enabled: input.value.actions.setAdminView != nil)
        ])
    }
    let password = ObservedContent(
      { input.value.account?.canChangePassword ?? true },
      {
        $0
          ? ChangePasswordPane.controls(
            .readOnly { ChangePasswordPane(actions: input.value.actions) }, in: ctx) : nil
      })
    return vStack(16, [identity, administration, password])
  }
}
struct ChangePasswordPane: SettingsPane {
  let actions: ServerSettingsActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let (current, next, confirmation) = (
      NativeValue.local(""), NativeValue.local(""), NativeValue.local("")
    )
    let (changed, busy) = (NativeValue.local(false), NativeValue.local(false))
    let status = ObservedContent {
      if changed.value, current.value.isEmpty, next.value.isEmpty, confirmation.value.isEmpty {
        return contentCaption("Password changed", symbol: "checkmark.circle", in: ctx)
      }
      return !confirmation.value.isEmpty && confirmation.value != next.value
        ? ctx.formDetail("The new passwords don't match.", color: .systemRed) : nil
    }
    let submit = ctx.submitButton(
      "Change Password",
      enabled: {
        !current.value.isEmpty && !next.value.isEmpty && next.value == confirmation.value
          && !busy.value && input.value.actions.changePassword != nil
      },
      action: {
        guard let change = input.value.actions.changePassword else { return }
        busy.value = true
        Task { [old = current.value, password = next.value] in
          changed.value = await change(old, password)
          if changed.value { (current.value, next.value, confirmation.value) = ("", "", "") }
          busy.value = false
        }
      })
    return ctx.group(
      "Change password", footer: "Your other sessions and command-line sign-ins are signed out.",
      [
        ContentField("Current password", text: current, secure: true, in: ctx),
        ContentField("New password", text: next, secure: true, in: ctx),
        ContentField("Confirm new password", text: confirmation, secure: true, in: ctx),
        ctx.bar([submit], leading: status),
      ])
  }
}
struct AdvisorSettingsPane: SettingsPane {
  let state: AdvisorViewState?
  let actions: AdvisorActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    ObservedContent { input.value.switchSection(for: .me, in: ctx) }
  }
  func switchSection(for scope: AdvisorScopeRecord, in ctx: NativeViewContext) -> NativeView {
    var rows: [NativeView] = []
    let admin = scope == .workspace
    switch state?.settings ?? .loading {
    case .loading: rows.append(LoadingCaptionView(title: "Loading…"))
    case .failed:
      rows.append(
        advisorFailure("Couldn’t load Omni Advisor settings.", retry: actions.retry, in: ctx))
    case .ready(let settings):
      let explanation: LocalizedStringResource =
        admin
        ? "Let Omni Advisor post follow-ups, related information, and reminders to each user’s Inbox. Users can turn it off for themselves."
        : settings.workspaceEnabled
          ? "Omni Advisor reads your recent sessions on a schedule and posts follow-ups, related information, and reminders to your Inbox."
          : "An admin turned Omni Advisor off for this workspace."
      rows.append(
        ctx.switchRow(
          "Omni Advisor", detail: explanation,
          id: admin ? "settings.advisor-workspace-switch" : "settings.advisor-switch",
          isOn: NativeValue(
            { admin ? settings.workspaceEnabled : settings.showsOn },
            { actions.setEnabled?(scope, $0) }),
          enabled: (admin || settings.workspaceEnabled) && state?.isSavingSwitch != true
            && actions.setEnabled != nil))
    }
    if let error = state?.switchError { rows.append(ctx.errorView(error)) }
    return ctx.group(admin ? "Omni Advisor" : nil, rows)
  }
}
private func advisorFailure(
  _ error: String, retry: (@MainActor () -> Void)?, in ctx: NativeViewContext
) -> NativeView {
  let message = ctx.errorView(error)
  return retry.map { ContentPair(message, ContentAction("Retry", in: ctx, action: $0)) } ?? message
}
struct AdvisorAdminSections: SettingsPane {
  let state: AdvisorViewState
  let actions: AdvisorActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let workspace = ObservedContent {
      AdvisorSettingsPane(state: input.value.state, actions: input.value.actions).switchSection(
        for: .workspace, in: ctx)
    }
    return vStack(16, [workspace, promptSection(input, in: ctx), runSection(input, in: ctx)])
  }
  private static func promptSection(_ input: NativeValue<Self>, in ctx: NativeViewContext)
    -> NativeView
  {
    let draft = NativeValue<String?>.local(nil)
    let editor = ObservedContent(
      { input.value.state.prompt ?? .loading },
      { status in
        switch status {
        case .loading: LoadingCaptionView(title: "Loading…")
        case .failed(let message):
          advisorFailure(message, retry: input.value.actions.retryPrompt, in: ctx)
        case .ready(let record):
          promptEditor(
            record.prompt, overridden: record.overridden, draft: draft, input: input, in: ctx)
        }
      })
    let promptError = ObservedContent { input.value.state.promptError.map(ctx.errorView) }
    return ctx.group(
      "Prompt",
      footer:
        "Replaces Omni Advisor’s built-in instructions for every user, starting with the next run. Restoring the default follows the built-in prompt again as releases update it.",
      [vStack(8, [editor, promptError])])
  }
  private static func promptEditor(
    _ prompt: String, overridden: Bool, draft: NativeValue<String?>,
    input: NativeValue<Self>, in ctx: NativeViewContext
  ) -> NativeView {
    settingsForm(in: ctx) { col in
      let field = ContentField(
        "Prompt", text: NativeValue({ draft.value ?? prompt }, { draft.value = $0 }),
        lines: 11...24, in: ctx)
      field.configureAccessibility(id: "settings.advisor-prompt", label: "Prompt")
      field.setFont(.monospaced(size: ctx.font(.callout).pointSize))
      col.onUpdate { field.setEditable($0.isEnabled && !input.value.state.isSavingPrompt) }
      @MainActor func save(_ value: String?) {
        guard let perform = input.value.actions.savePrompt else { return }
        Task { if let saved = await perform(value) { draft.value = saved } }
      }
      let restore = ctx.submitButton(
        "Restore Default", id: "settings.advisor-prompt-restore",
        enabled: {
          !input.value.state.isSavingPrompt && overridden && input.value.actions.savePrompt != nil
        }, action: { save(nil) })
      let submit = ctx.submitButton(
        "Save Prompt", id: "settings.advisor-prompt-save",
        enabled: {
          guard let text = draft.value, !text.trimmed.isEmpty else { return false }
          return !input.value.state.isSavingPrompt && text != prompt
            && input.value.actions.savePrompt != nil
        }, action: { save(draft.value) })
      let caption = ctx.formDetail(
        overridden ? "Using a custom prompt" : "Using the built-in prompt")
      return [field]
        + platformValue(
          mac: [ctx.bar([restore, submit], leading: caption)], ios: [caption, submit, restore])
    }
  }
  private static func runSection(_ input: NativeValue<Self>, in ctx: NativeViewContext)
    -> NativeView
  {
    let users = NativeValue.local("")
    let field = ContentField("alice@example.com, bob@example.com or *", text: users, in: ctx)
    field.field.configureAccessibility(id: "settings.advisor-run-users", label: "Users to run for")
    field.setEmailInput()
    let run = ctx.submitButton(
      "Run Now", id: "settings.advisor-run",
      enabled: {
        !input.value.state.isRunning && !isBlank(users.value) && input.value.actions.run != nil
      }, action: { input.value.actions.run?(users.value) })
    let summary = ObservedContent {
      input.value.state.runSummary.map { ctx.formDetail($0).named("settings.advisor-run-summary") }
    }
    return ctx.group(
      "Run now",
      footer:
        "Start runs right away for these users, separated by commas or spaces, or * for everyone who has Omni Advisor on. Users who have not started a session since it was enabled have no run to start yet.",
      [
        vStack(
          8,
          [
            ContentPair(field, run), summary,
            ObservedContent { input.value.state.runError.map(ctx.errorView) },
          ])
      ])
  }
  static func isBlank(_ users: String) -> Bool {
    users.split(whereSeparator: { $0 == "," || $0.isWhitespace }).isEmpty
  }
}
/// The caller's saved guidance for automatic session titles, as the server reports it.
nonisolated public enum TitleInstructionsState: Hashable, Sendable {
  case loading, failed
  case ready(saved: String, maxChars: Int)
  /// Unicode scalar length of `draft` once trimmed.
  public static func length(of draft: String) -> Int { draft.trimmed.unicodeScalars.count }
}
struct SessionTitleInstructionsPane: SettingsPane {
  let state: TitleInstructionsState
  let actions: ServerSettingsActions
  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let (draft, saving, notice) = (
      NativeValue.local(""), NativeValue.local(false), NativeValue<String?>.local(nil)
    )
    return settingsForm(in: ctx) { col in
      let editor = ContentField(
        "e.g. Start every title with the ticket id, like OMNI-123.", text: draft, lines: 6...14,
        in: ctx)
      editor.configureAccessibility(
        id: "settings.session-title-instructions", label: "Title instructions")
      var loaded: TitleInstructionsState?
      col.onUpdate { env in
        let state = input.value.state
        if case .ready(let saved, _) = state {
          if loaded != state { draft.value = saved }
          editor.setEditable(env.isEnabled && !saving.value)
        } else {
          editor.setEditable(false)
        }
        loaded = state
      }
      let buttons = ObservedContent {
        let pane = input.value
        return pane.commands(draft.value, saving: saving.value, in: ctx) { instructions in
          guard !saving.value, let save = pane.actions.saveTitleInstructions else { return }
          (saving.value, notice.value) = (true, nil)
          Task {
            let saved = await save(instructions)
            saving.value = false
            if saved {
              notice.value =
                instructions == nil ? "Title instructions cleared" : "Title instructions saved"
            }
          }
        }
      }
      let footer = vStack(
        8, [buttons, ObservedContent { notice.value.map { ctx.formDetail($0) } }])
      return [
        ctx.group(
          "Title instructions",
          footer:
            "Guidance for automatic session titles, such as a format, language or prefix. Leave blank to use the server's title instructions, or the default prompt.",
          [editor, footer])
      ]
    }
  }
  private func commands(
    _ draft: String, saving: Bool, in ctx: NativeViewContext, persist: @escaping (String?) -> Void
  ) -> NativeView {
    let prefix = "settings.session-title-instructions."
    var buttons: [NativeView] = []
    let status: String
    var tooLong = false
    switch state {
    case .failed:
      status = "Couldn't load your title instructions."
      if let retry = actions.load {
        buttons.append(ctx.actionButton("Retry", id: prefix + "retry") { retry(.sessions) })
      }
    case .loading: status = "Loading…"
    case .ready(let saved, let limit):
      let (trimmed, count) = (draft.trimmed, TitleInstructionsState.length(of: draft))
      let (dirty, canSave) = (saved != trimmed, !saving && actions.saveTitleInstructions != nil)
      tooLong = count > limit
      status = "\(count) / \(limit) characters" + (tooLong ? " — shorten to save" : "")
      if !saved.isEmpty {
        buttons.append(
          ctx.actionButton("Clear", id: prefix + "clear", enabled: canSave && !dirty) {
            persist(nil)
          })
      }
      buttons.append(
        ctx.actionButton(
          saving ? "Saving…" : "Save", id: prefix + "save", enabled: canSave && dirty && !tooLong
        ) { persist(trimmed.nilIfEmpty) })
    }
    return ctx.bar(
      buttons,
      leading: ctx.formDetail(status, color: tooLong ? .systemRed : .secondaryText).named(
        prefix + "status"))
  }
}
struct ImportSessionsPane: SettingsPane {
  let hosts: [SettingChoice]
  let sources: [SettingChoice]
  let actions: ServerSettingsActions
  private struct Options: Equatable {
    let hosts: [SettingChoice]
    let sources: [SettingChoice]
    let mode: ImportMode
  }
  @Observable fileprivate final class Draft {
    var host: String?
    var source = "all"
    var limit = 25
    var mode = ImportMode.recent
    var sessionID = ""
    var result: String?
    var isImporting = false
    func canImport(_ input: ImportSessionsPane) -> Bool {
      host != nil && !isImporting && input.actions.importSessions != nil
        && (mode == .recent || !sessionID.trimmedSpaces.isEmpty)
    }
    func runImport(_ input: ImportSessionsPane) {
      guard let host, let perform = input.actions.importSessions, canImport(input) else { return }
      isImporting = true
      let exact = mode == .session ? sessionID.trimmedSpaces : nil
      Task { [source, limit] in
        result = await perform(host, source, limit, exact)
        isImporting = false
      }
    }
  }
  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let draft = Draft()
    return ObservedContent(
      { Options(hosts: input.value.hosts, sources: input.value.sources, mode: draft.mode) },
      { options in
        draft.host = liveHost(draft.host, in: options.hosts)
        if options.mode == .session {
          draft.source = singleSource(draft.source, in: options.sources)
        }
        let footer =
          options.mode == .recent
          ? "Sessions already imported are skipped."
          : "The harness's own id for the session, as its CLI shows it."
        guard !options.hosts.isEmpty else {
          return context.group(
            "Import from a machine", footer: footer,
            [
              context.formDetail(
                "No machine is online. Run omnigent host on the machine with your sessions.")
            ])
        }
        return settingsForm(in: context) { col in
          let bound = NativeValue.constant(draft)
          let sources = options.sources.filter { options.mode == .recent || $0.id != "all" }
          let submit = context.submitButton(
            "Import", enabled: { draft.canImport(input.value) },
            action: { draft.runImport(input.value) })
          let criteria: NativeView
          if options.mode == .session {
            let field = ContentField("Enter a session ID", text: bound.sessionID, in: context)
            field.onSubmit = submit.submit
            field.field.configureAccessibility(
              id: "settings.import.session-id", label: "Session ID")
            criteria = ContentPair(context.caption("Session ID"), field)
          } else {
            criteria = col.choice(
              "Most recent", identifier: "settings.import.limit", selection: bound.limit,
              choices: [25, 50, 100, 200, 500, 1000]
            ) { "\($0) sessions" }
          }
          let result = ObservedContent {
            draft.result.map {
              contentLabel($0, font: context.font(.body), color: .secondaryText, selectable: true)
            }
          }
          return [
            context.group(
              "Import from a machine", footer: footer,
              [
                col.pickOptional(
                  "Machine", id: "settings.import.host", selection: bound.host,
                  options: options.hosts),
                col.choice(
                  "Import", identifier: "settings.import.mode", selection: bound.mode,
                  choices: ImportMode.allCases, title: \.title),
                col.pick(
                  "Harness", id: "settings.import.harness", selection: bound.source,
                  options: sources), criteria,
                context.bar([context.spinner(bound.isImporting), submit], leading: result),
              ])
          ]
        }
      })
  }
  static func liveHost(_ host: String?, in hosts: [SettingChoice]) -> String? {
    hosts.contains { $0.id == host } ? host : hosts.first?.id
  }
  static func singleSource(_ source: String, in sources: [SettingChoice]) -> String {
    guard source == "all" else { return source }
    let named = sources.filter { $0.id != "all" }
    return (named.first { $0.id == "claude" } ?? named.first)?.id ?? source
  }
}
enum ImportMode: String, CaseIterable, Identifiable {
  case recent, session
  var id: Self { self }
  var title: String { self == .recent ? "Recent sessions" : "Session by ID" }
}
/// One harness in the import review.
nonisolated public struct ImportReviewHarnessState: Hashable, Sendable, Identifiable {
  /// The harness (`claude-native`).
  public var id: String
  /// Display label (e.g. "Claude Code").
  public var label: String
  /// Credential source, or `nil` when none is detected.
  public var credential: String?
  /// Detected MCP servers.
  public var mcpServers: [String]
  /// Detected skills.
  public var skills: [String]
  /// Detected plugins.
  public var plugins: [String]
  /// Read notices explaining missing items.
  public var notices: [String]
  /// Creates a harness.
  public init(
    id: String, label: String, credential: String?, mcpServers: [String], skills: [String],
    plugins: [String], notices: [String] = []
  ) {
    (self.id, self.label, self.credential, self.mcpServers) = (id, label, credential, mcpServers)
    (self.skills, self.plugins, self.notices) = (skills, plugins, notices)
  }
}
/// Where the import review stands.
nonisolated public enum ImportReviewPhase: Hashable, Sendable {
  case connecting, checking
  case loaded(hostName: String, harnesses: [ImportReviewHarnessState])
  case failed(String)
}
/// Read-only review of credentials, MCP servers, skills, and plugins carried over from a host.
public struct ImportReviewView: SettingsContent {
  private let phase: ImportReviewPhase
  private let seeMore: (() -> Void)?
  private let confirm: () -> Void
  /// Creates the host import review view.
  public init(phase: ImportReviewPhase, seeMore: (() -> Void)?, confirm: @escaping () -> Void) {
    (self.phase, self.seeMore, self.confirm) = (phase, seeMore, confirm)
  }
  /// Builds the review controls for the pending import.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    hostForm { input in
      let tab = NativeValue<String?>.local(nil)
      let column = NativeStack(spacing: 14, insets: ContentInsets(16))
      column.identify("import-review")
      column.append(context.formHeading("Your setup is ready"))
      column.append(
        ObservedContent({ input.value.phase }, { Self.content($0, tab: tab, in: context) }),
        share: 1)
      let more = ObservedContent(
        { input.value.seeMore != nil },
        { $0 ? ContentAction("See More", in: context) { input.value.seeMore?() } : nil })
      let close = context.submitButton("Confirm", id: "import-review-confirm", primary: true) {
        input.value.confirm()
      }
      column.append(context.bar([close], leading: more))
      return column
    }
  }
  /// Refreshes review decisions while retaining the selected tab.
  public func update(_ view: NativeView, in context: NativeViewContext) { refreshForm(view) }
  private static func content(
    _ phase: ImportReviewPhase, tab: NativeValue<String?>, in context: NativeViewContext
  ) -> NativeView {
    switch phase {
    case .connecting: return LoadingCaptionView(title: "Connecting this Mac…")
    case .checking: return LoadingCaptionView(title: "Checking your harnesses…")
    case .failed(let message):
      return vStack(
        10, [context.formHeading("Couldn’t Read Your Harnesses"), context.errorView(message)])
    case .loaded(let host, let harnesses):
      guard let first = harnesses.first else {
        return contentCaption("Nothing to import from your harnesses", symbol: "tray", in: context)
      }
      let shown = NativeValue(
        { harnesses.first { $0.id == tab.value } ?? first }, { tab.value = $0.id })
      let form = settingsForm(in: context) { col in
        var rows: [NativeView] = [
          context.formDetail(
            "Found in your harnesses\(host.isEmpty ? "" : " on \(host)"). These carry over automatically."
          )
        ]
        if harnesses.count > 1 {
          rows.append(
            col.choice(
              "Harness", identifier: "import-review-harness", selection: shown, segmented: true,
              choices: harnesses, title: \.label))
        }
        rows.append(ObservedContent({ shown.value }, { harness($0, in: context) }))
        return rows
      }
      return NativeScrollPane(content: form)
    }
  }
  private static func harness(_ harness: ImportReviewHarnessState, in context: NativeViewContext)
    -> NativeView
  {
    var views: [NativeView] = []
    if let credential = harness.credential {
      views.append(
        context.group(
          "Credential", [ContentPair(context.caption(credential), context.noticeView("Detected"))]))
    }
    if harness.mcpServers.isEmpty && harness.skills.isEmpty && harness.plugins.isEmpty {
      views.append(context.formDetail("No MCPs, skills, or plugins detected"))
    }
    for (title, items, symbol) in [
      ("MCPs", harness.mcpServers, "server.rack"), ("Skills", harness.skills, "wand.and.stars"),
      ("Plugins", harness.plugins, "puzzlepiece.extension"),
      (nil as String?, harness.notices, "exclamationmark.triangle"),
    ] where !items.isEmpty {
      views.append(
        context.group(
          title.map { "\($0) · \(items.count)" },
          items.map { contentCaption($0, symbol: symbol, in: context) }))
    }
    return vStack(16, views)
  }
}
