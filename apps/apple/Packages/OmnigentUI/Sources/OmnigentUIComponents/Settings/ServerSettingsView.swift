import Foundation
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

  /// The host can prepend device settings and supply a pane backed by the app's own stores.
  public init(
    state: ServerSettingsViewState, selectedServer: NativeValue<String?>,
    selectedPane: NativeValue<ServerSettingsPane?>? = nil, actions: ServerSettingsActions,
    leadingSections: NativeView? = nil,
    pushPane: (@MainActor (ServerSettingsPane) -> Void)? = nil,
    hostedPane: @escaping @MainActor (ServerSettingsPane) -> NativeView? = { _ in nil }
  ) {
    self.state = state
    self.selectedServer = selectedServer
    self.selectedPane = selectedPane
    self.actions = actions
    self.leadingSections = leadingSections
    self.pushPane = pushPane
    self.hostedPane = hostedPane
  }

  #if os(macOS)
    static let paneListWidth: CGFloat = 200
    static let minimumSize = CGSize(width: 440, height: 400)
  #endif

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
  ) {
    (view as? ServerSettingsDetail)?.apply(self, pane: pane, in: context)
  }

  fileprivate func form(_ pane: ServerSettingsPane?) -> (any SettingsPane)? {
    switch pane {
    case .account: AccountSettingsPane(account: state.account, actions: actions)
    case .mcp:
      MCPPane(services: state.mcpServices, actions: actions, errorMessage: state.errorMessage)
    case .integrations: IntegrationsPane(connections: state.connections, actions: actions)
    case .git: GitSettingsPane(archiveWorktreeCleanup: state.archiveWorktreeCleanup)
    case .sessions:
      SessionTitleInstructionsPane(state: state.titleInstructions, actions: actions)
    case .advisor: AdvisorSettingsPane(state: state.advisor, actions: actions.advisor)
    case .importSessions:
      ImportSessionsPane(hosts: state.importHosts, sources: state.importSources, actions: actions)
    case .archived:
      ArchivedSessionsPane(
        sessions: state.archived, info: state.archivedInfo, projects: state.archivedProjects,
        hasMore: state.hasMoreArchived, actions: actions,
        selectedProject: state.selectedArchiveProject,
        revision: state.archiveProjectRevision, projectFailure: state.archiveProjectFailure)
    default: administration(pane)
    }
  }

  private func administration(_ pane: ServerSettingsPane?) -> (any SettingsPane)? {
    switch pane {
    case .adminGeneral:
      AdminGeneralPane(sharing: state.sharing, advisor: state.advisor, actions: actions)
    case .members:
      MembersPane(
        members: state.members, accountsEnabled: state.account?.canChangePassword ?? false,
        currentUserID: state.account?.userID, actions: actions, errorMessage: state.errorMessage)
    case .policies:
      PoliciesPane(
        policies: state.policies, templates: state.policyTemplates,
        actions: actions, errorMessage: state.errorMessage)
    case .sharing: SharingPane(sharing: state.sharing, actions: actions)
    default: nil
    }
  }

  fileprivate func fallback(_ pane: ServerSettingsPane?, in context: NativeViewContext)
    -> NativeView
  {
    guard pane == .harnesses else {
      return context.formDetail(
        pane == nil
          ? "Sign in to a server to see its settings."
          : "Custom agents are not available here.")
    }
    let rows = state.harnesses.map { harness in
      let values = context.setting(
        \.isEnabled,
        context.isEnabled && !state.isSaving && actions.setHarnessEnabled != nil)
      let toggle = SettingsSwitchRow(
        title: "\(harness.name)", detail: "\(harness.note ?? "")",
        identifier: "settings.harness-\(harness.id)",
        isOn: NativeValue(
          get: { harness.isEnabled }, set: { actions.setHarnessEnabled?(harness, $0) }))
      let line = NativeStack(.horizontal, spacing: 8)
      line.append(HarnessGlyph(harness: harness.harness, size: 18).makeView(in: context))
      line.append(toggle.makeView(in: values), share: 1)
      return line
    }
    return settingsGroup(in: context, rows: rows)
  }
}

private final class ServerSettingsList: NativeSlot {
  private struct Destination: Equatable {
    var server: String?
    var pane: ServerSettingsPane?
  }

  private let selection = NativeObservation()
  #if os(macOS)
    private let localPane = NativeValue<ServerSettingsPane?>.local(nil)
    private let detail = ServerSettingsDetail(frame: .zero)
    private var navigation: BoundControl<MacServerSettingsNavigation>?
  #else
    private let leading = NativeSlot(frame: .zero)
    private let rows = NativeSlot(frame: .zero)
    private weak var presented: NativeView?
    private var presentedPane: ServerSettingsPane?
    private var loadedServer: String?
    private var didLoad = false
  #endif

  func apply(_ source: ServerSettingsView, in context: NativeViewContext) {
    identify("server-settings")
    var values = context
    values.presentationAnchor = self
    #if os(macOS)
      let selected = source.selectedPane ?? localPane
      selection.bind {
        Destination(server: source.selectedServer.value, pane: selected.value)
      } update: { [weak self] _ in
        guard let self else { return }
        let panes = source.state.panes
        let shown = selected.value.flatMap { panes.contains($0) ? $0 : nil } ?? panes.first
        let config = MacServerSettingsNavigation(
          panes: panes, selectedPane: shown,
          selectPane: { selected.value = $0 }, servers: source.state.servers,
          selectedServer: source.selectedServer)
        if let navigation {
          navigation.apply(config, in: values)
        } else {
          let column = BoundControl(config, in: values)
          navigation = column
          let split = NativeStack(.horizontal, alignment: .fill)
          split.append(column, fixed: ServerSettingsView.paneListWidth)
          split.append(contentDivider(vertical: true), fixed: 1)
          split.append(detail, share: 1)
          content = split
        }
        detail.apply(source, pane: shown, in: values)
      }
    #else
      showPhoneList(source, in: values)
    #endif
  }

  #if os(iOS)
    private func showPhoneList(_ source: ServerSettingsView, in values: NativeViewContext) {
      if content == nil {
        let document = NativeStack(spacing: 18, insets: ContentInsets(16), views: [leading, rows])
        content = NativeScrollPane(content: document)
      }
      leading.content = source.leadingSections
      selection.bind {
        source.selectedServer.value
      } update: { [weak self] _ in
        guard let self else { return }
        rows.content = phoneRows(source, in: values)
        if let presented, let presentedPane {
          source.updatePane(presentedPane, view: presented, in: values)
        }
        let server = source.selectedServer.value
        guard !didLoad || loadedServer != server else { return }
        didLoad = true
        loadedServer = server
        Task { [weak self] in
          if self?.loadedServer == server { source.actions.loadServer?() }
        }
      }
    }

    private func phoneRows(_ source: ServerSettingsView, in context: NativeViewContext)
      -> NativeView
    {
      let form = SettingsColumn(in: context)
      let servers = source.state.servers
      if servers.count > 1 {
        let picker = form.choice(
          "Server", identifier: "server-settings-picker",
          selection: source.selectedServer, choices: servers.map { Optional($0.id) }
        ) { id in
          servers.first { $0.id == id }?.name ?? "Server"
        }
        form.stack.append(settingsGroup(in: context, rows: [picker]))
      }
      if let error = source.state.errorMessage { form.stack.append(context.settingsError(error)) }
      let groups = ServerPaneSections(source.state.panes)
      let name = servers.first { $0.id == source.selectedServer.value }?.name ?? "Server"
      append(groups.general, title: name, to: form, source: source, in: context)
      append(groups.customize, title: "Customize", to: form, source: source, in: context)
      append(groups.admin, title: "Admin", to: form, source: source, in: context)
      if groups.hasArchived {
        append([.archived], title: nil, to: form, source: source, in: context)
      }
      form.apply(context)
      return form
    }

    private func append(
      _ panes: [ServerSettingsPane], title: String?, to form: SettingsColumn,
      source: ServerSettingsView, in context: NativeViewContext
    ) {
      guard !panes.isEmpty else { return }
      let links = panes.map { pane in
        let line = NativeStack(.horizontal, spacing: 10, alignment: .center)
        line.append(contentIcon(pane.systemImage, color: .primaryText), fixed: 24)
        line.append(context.settingsCaption(pane.title), share: 1)
        line.append(contentIcon("chevron.forward", size: 13))
        let button = PressableContent(line, label: pane.title, in: context) { [weak self] in
          if let push = source.pushPane {
            push(pane)
          } else {
            context.presentSheet(pane.title) { sheet in
              let view = source.makePane(pane, in: sheet)
              self?.presentedPane = pane
              self?.presented = view
              return view
            }
          }
        }
        button.button.identify("server-settings-pane-\(pane.rawValue)")
        return button
      }
      form.stack.append(settingsGroup(title, in: context, rows: links))
    }
  #endif
}
/// Pane identity includes the account so a server switch never reuses a password or a token.
private final class ServerSettingsDetail: NativeSlot {
  private struct Key: Equatable {
    let server: String?
    let user: String?
    let pane: ServerSettingsPane?
  }

  private var key: Key?
  private var load: Task<Void, Never>?
  private var hosted = false
  private var reveal: NativeSettingsReveal?
  private let page = NativeSlot(frame: .zero)
  private let error = NativeSlot(frame: .zero)
  private let loading = LoadingCaptionView(title: "Loading…")
  private let shield = NativeView(frame: .zero)

  deinit { load?.cancel() }

  func apply(_ source: ServerSettingsView, pane: ServerSettingsPane?, in context: NativeViewContext)
  {
    let next = Key(
      server: source.selectedServer.value, user: source.state.account?.userID, pane: pane)
    let changed = next != key
    let reload = next.pane != key?.pane || next.server != key?.server || key == nil
    key = next
    var values = context
    values.presentationAnchor = self
    #if os(iOS)
      if reveal == nil, let request = context.settingsRevealRequest {
        reveal = NativeSettingsReveal(request: request)
        reveal?.changed = { [weak self] in self?.revealSelection() }
      }
      reveal?.update(&values)
    #endif
    if changed {
      identify(pane.map { "server-settings-\($0.rawValue)" } ?? "server-settings-none")
      page.content = pane.flatMap(source.hostedPane)
      hosted = page.content != nil
      mount(pane, hosted: hosted)
    }
    let state = source.state
    if !hosted {
      if let form = source.form(pane) {
        if page.content.map(form.refresh) != true { page.content = form.makeView(in: values) }
      } else {
        page.content = source.fallback(pane, in: values)
      }
    }
    error.content = state.errorMessage.map(values.settingsError)
    error.isHidden = state.errorMessage == nil
    loading.isHidden = !state.isLoading
    lockControls(state.isSaving && !hosted)
    invalidateMeasurement()
    if reload { schedule(source.actions, for: next) }
    #if os(iOS)
      revealSelection()
    #endif
  }

  private func mount(_ pane: ServerSettingsPane?, hosted: Bool) {
    let column = NativeStack(spacing: 10, insets: hosted ? .zero : ContentInsets(12))
    column.append(error)
    column.append(loading)
    #if os(macOS)
      let scrolls = pane == .policies || pane == .archived || hosted
    #else
      let scrolls = pane == .archived || hosted
    #endif
    if scrolls {
      column.append(page, share: 1)
      content = column
    } else {
      column.append(page)
      content = NativeScrollPane(content: column)
    }
  }

  private func schedule(_ actions: ServerSettingsActions, for next: Key) {
    load?.cancel()
    guard let pane = next.pane else { return }
    load = Task { [weak self] in
      guard self != nil, !Task.isCancelled else { return }
      actions.load?(pane)
    }
  }

  /// Preserve a draft and its scroll position while the server processes a write.
  private func lockControls(_ busy: Bool) {
    #if os(macOS)
      if busy {
        if let window = unsafe window, let focused = window.firstResponder as? NSView,
          focused.isDescendant(of: page)
        {
          window.makeFirstResponder(nil)
        }
        if unsafe shield.superview == nil { addSubview(shield) }
      } else {
        shield.removeFromSuperview()
      }
      page.alphaValue = busy ? 0.55 : 1
    #else
      if busy { page.endEditing(true) }
      page.isUserInteractionEnabled = !busy
      page.alpha = busy ? 0.55 : 1
    #endif
  }

  #if os(iOS)
    private func revealSelection() {
      var context = NativeViewContext(view: self)
      reveal?.update(&context)
      reveal?.reveal(in: page)
    }
  #endif
}

/// The ordered groups offered by the current server and account.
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

// MARK: - AccountSettingsPane

/// Password and SSO accounts share the identity row and sign-out action.
struct AccountSettingsPane: SettingsPane {
  let account: ServerAccountState?
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let identity = ObservedContent {
      input.value.account.map { input.value.identity($0, in: context) }
    }
    let administration = ObservedContent {
      guard let account = input.value.account, account.offersAdminView else { return nil }
      let control = SettingsSwitchRow(
        title: "Admin view",
        detail: "Turn off to use your normal session access.",
        identifier: "settings.account.admin-view",
        isOn: NativeValue(
          get: { account.adminViewOn }, set: { input.value.actions.setAdminView?($0) }))
      var environment = context
      environment.isEnabled = context.isEnabled && input.value.actions.setAdminView != nil
      return settingsGroup("Administration", in: context, rows: [control.makeView(in: environment)])
    }
    let password = ObservedContent(
      reading: { input.value.account?.canChangePassword ?? true },
      render: { allowed in
        guard allowed else { return nil }
        return ChangePasswordPane.controls(
          NativeValue(get: { ChangePasswordPane(actions: input.value.actions) }, set: { _ in }),
          in: context)
      })
    return NativeStack(spacing: 16, views: [identity, administration, password])
  }

  private func identity(_ account: ServerAccountState, in context: NativeViewContext) -> NativeView
  {
    let name = NativeStack(
      spacing: 2,
      views: [
        contentLabel(account.userID, font: context.font(.body), selectable: true)
      ])
    if account.isAdmin { name.append(context.formDetail("Administrator")) }
    let row = NativeStack(.horizontal, spacing: 8, alignment: .center)
    row.append(contentIcon("person.crop.circle"))
    row.append(name, share: 1)
    if let signOut = actions.signOut {
      row.append(
        ContentAction("Sign Out…", in: context) {
          context.confirm(
            "Sign out of this server?",
            message: "Windows on this server return to the sign-in screen.", accept: "Sign Out",
            action: signOut)
        })
    }
    row.identify("settings.account.identity")
    return settingsGroup("Signed in as", in: context, rows: [row])
  }
}

/// Password fields survive failed submissions and refreshes of the surrounding account.
struct ChangePasswordPane: SettingsPane {
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let current = NativeValue.local("")
    let next = NativeValue.local("")
    let confirmation = NativeValue.local("")
    let changed = NativeValue.local(false)
    let busy = NativeValue.local(false)
    let status = ObservedContent {
      if changed.value, current.value.isEmpty, next.value.isEmpty, confirmation.value.isEmpty {
        return contentCaption("Password changed", symbol: "checkmark.circle", in: context)
      }
      guard !confirmation.value.isEmpty, confirmation.value != next.value else { return nil }
      return context.formDetail("The new passwords don't match.", color: .systemRed)
    }
    let submit = SettingsSubmit("Change Password", in: context) {
      !current.value.isEmpty && !next.value.isEmpty && next.value == confirmation.value
        && !busy.value
        && input.value.actions.changePassword != nil
    } action: {
      guard let change = input.value.actions.changePassword else { return }
      busy.value = true
      Task { [old = current.value, password = next.value] in
        changed.value = await change(old, password)
        if changed.value { (current.value, next.value, confirmation.value) = ("", "", "") }
        busy.value = false
      }
    }
    return settingsGroup(
      "Change password",
      footer: "Your other sessions and command-line sign-ins are signed out.", in: context,
      rows: [
        ContentField("Current password", text: current, secure: true, in: context),
        ContentField("New password", text: next, secure: true, in: context),
        ContentField("Confirm new password", text: confirmation, secure: true, in: context),
        context.settingsActions([submit], leading: status),
      ])
  }
}

// MARK: - AdvisorSettingsPanes

/// The workspace setting also governs the caller's ability to opt in.
struct AdvisorSettingsPane: SettingsPane {
  let state: AdvisorViewState?
  let actions: AdvisorActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    ObservedContent { input.value.switchSection(for: .me, in: context) }
  }

  func switchSection(for scope: AdvisorScopeRecord, in context: NativeViewContext) -> NativeView {
    var rows: [NativeView] = []
    let admin = scope == .workspace
    switch state?.settings ?? .loading {
    case .loading: rows.append(LoadingCaptionView(title: "Loading…"))
    case .failed:
      rows.append(
        advisorFailure("Couldn’t load Omni Advisor settings.", retry: actions.retry, in: context))
    case .ready(let settings):
      let explanation: LocalizedStringResource
      if admin {
        explanation =
          "Let Omni Advisor post follow-ups, related information, and reminders to each user’s Inbox. Users can turn it off for themselves."
      } else if settings.workspaceEnabled {
        explanation =
          "Omni Advisor reads your recent sessions on a schedule and posts follow-ups, related information, and reminders to your Inbox."
      } else {
        explanation = "An admin turned Omni Advisor off for this workspace."
      }
      var values = context
      values.isEnabled =
        context.isEnabled && (admin || settings.workspaceEnabled)
        && state?.isSavingSwitch != true && actions.setEnabled != nil
      let row = SettingsSwitchRow(
        title: "Omni Advisor", detail: explanation,
        identifier: admin ? "settings.advisor-workspace-switch" : "settings.advisor-switch",
        isOn: NativeValue(
          get: { admin ? settings.workspaceEnabled : settings.showsOn },
          set: { actions.setEnabled?(scope, $0) }))
      rows.append(row.makeView(in: values))
    }
    if let error = state?.switchError { rows.append(context.settingsError(error)) }
    return settingsGroup(admin ? "Omni Advisor" : nil, in: context, rows: rows)
  }
}

private func advisorFailure(
  _ error: String, retry: (@MainActor () -> Void)?,
  in context: NativeViewContext
) -> NativeView {
  let message = context.settingsError(error)
  guard let retry else { return message }
  return ContentPair(message, ContentAction("Retry", in: context, action: retry))
}

/// Workspace switch, shared instructions, and immediate runs for selected users.
struct AdvisorAdminSections: SettingsPane {
  let state: AdvisorViewState
  let actions: AdvisorActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let workspace = ObservedContent {
      AdvisorSettingsPane(state: input.value.state, actions: input.value.actions)
        .switchSection(for: .workspace, in: context)
    }
    return NativeStack(
      spacing: 16,
      views: [
        workspace, promptSection(input, in: context), runSection(input, in: context),
      ])
  }

  private static func promptSection(_ input: NativeValue<Self>, in context: NativeViewContext)
    -> NativeView
  {
    let draft = NativeValue<String?>.local(nil)
    let editor = ObservedContent(
      reading: { input.value.state.prompt ?? .loading },
      render: { status in
        switch status {
        case .loading: return LoadingCaptionView(title: "Loading…")
        case .failed(let message):
          return advisorFailure(message, retry: input.value.actions.retryPrompt, in: context)
        case .ready(let record):
          return promptEditor(
            record.prompt, overridden: record.overridden, draft: draft, input: input, in: context)
        }
      })
    let error = ObservedContent { input.value.state.promptError.map(context.settingsError) }
    return settingsGroup(
      "Prompt",
      footer:
        "Replaces Omni Advisor’s built-in instructions for every user, starting with the next run. "
        + "Restoring the default follows the built-in prompt again as releases update it.",
      in: context, rows: [NativeStack(spacing: 8, views: [editor, error])])
  }

  private static func promptEditor(
    _ prompt: String, overridden: Bool, draft: NativeValue<String?>,
    input: NativeValue<Self>, in context: NativeViewContext
  ) -> NativeView {
    let form = SettingsColumn(in: context)
    let field = ContentField(
      "Prompt",
      text: NativeValue(
        get: { draft.value ?? prompt }, set: { draft.value = $0 }), lines: 11...24, in: context)
    field.identify("settings.advisor-prompt")
    field.describeContent("Prompt")
    field.setFont(.monospacedSystemFont(ofSize: context.font(.callout).pointSize, weight: .regular))
    form.onUpdate { context in
      field.setEditable(context.isEnabled && !input.value.state.isSavingPrompt)
    }
    func save(_ value: String?) {
      guard let perform = input.value.actions.savePrompt else { return }
      Task { if let saved = await perform(value) { draft.value = saved } }
    }
    let restore = SettingsSubmit(
      "Restore Default", identifier: "settings.advisor-prompt-restore", in: context
    ) {
      !input.value.state.isSavingPrompt && overridden && input.value.actions.savePrompt != nil
    } action: {
      save(nil)
    }
    let submit = SettingsSubmit(
      "Save Prompt", identifier: "settings.advisor-prompt-save", in: context
    ) {
      guard let text = draft.value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        return false
      }
      return !input.value.state.isSavingPrompt && text != prompt
        && input.value.actions.savePrompt != nil
    } action: {
      save(draft.value)
    }
    let caption = context.formDetail(
      overridden ? "Using a custom prompt" : "Using the built-in prompt")
    form.stack.append(field)
    #if os(macOS)
      form.stack.append(context.settingsActions([restore, submit], leading: caption))
    #else
      for control in [caption, submit, restore] { form.stack.append(control) }
    #endif
    form.apply(context)
    return form
  }

  private static func runSection(_ input: NativeValue<Self>, in context: NativeViewContext)
    -> NativeView
  {
    let users = NativeValue.local("")
    let field = ContentField("alice@example.com, bob@example.com or *", text: users, in: context)
    field.field.describeContent("Users to run for")
    field.field.identify("settings.advisor-run-users")
    #if os(iOS)
      field.field.autocapitalizationType = .none
      field.field.autocorrectionType = .no
      field.field.keyboardType = .emailAddress
    #endif
    let run = SettingsSubmit("Run Now", identifier: "settings.advisor-run", in: context) {
      !input.value.state.isRunning && !isBlank(users.value) && input.value.actions.run != nil
    } action: {
      input.value.actions.run?(users.value)
    }
    let summary = ObservedContent {
      guard let message = input.value.state.runSummary else { return nil }
      let label = context.formDetail(message)
      label.identify("settings.advisor-run-summary")
      return label
    }
    let error = ObservedContent { input.value.state.runError.map(context.settingsError) }
    return settingsGroup(
      "Run now",
      footer:
        "Start runs right away for these users, separated by commas or spaces, or * for everyone who has "
        + "Omni Advisor on. Users who have not started a session since it was enabled have no run to start yet.",
      in: context,
      rows: [NativeStack(spacing: 8, views: [ContentPair(field, run), summary, error])])
  }

  static func isBlank(_ users: String) -> Bool {
    users.split(whereSeparator: { $0 == "," || $0.isWhitespace }).isEmpty
  }
}

// MARK: - SessionTitleInstructionsPane

/// The caller's saved guidance for automatic session titles, as the server reports it.
nonisolated public enum TitleInstructionsState: Hashable, Sendable {
  /// Being read.
  case loading
  /// The read failed.
  case failed
  /// Read: the saved guidance (empty when none) and the server's limit in characters.
  case ready(saved: String, maxChars: Int)

  /// How many characters the server counts in `draft`: Unicode scalars once trimmed, so an
  /// emoji counts as one.
  public static func length(of draft: String) -> Int {
    draft.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
  }
}

/// Settings > Sessions: title instructions the server adds when it names the caller's sessions,
/// as the web's General > Sessions control.
struct SessionTitleInstructionsPane: SettingsPane {
  let state: TitleInstructionsState
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let draft = NativeValue.local("")
    let saving = NativeValue.local(false)
    let notice = NativeValue<String?>.local(nil)
    let form = SettingsColumn(in: context)
    let editor = titleEditor(input, draft: draft, saving: saving, form: form, in: context)
    let buttons = ObservedContent {
      let pane = input.value
      return pane.commands(draft.value, saving: saving.value, in: context) { instructions in
        guard !saving.value, let save = pane.actions.saveTitleInstructions else { return }
        saving.value = true
        notice.value = nil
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
    let controls = NativeStack(
      spacing: 8,
      views: [
        buttons,
        ObservedContent {
          notice.value.map { context.formDetail($0) }
        },
      ])
    form.stack.append(
      settingsGroup(
        "Title instructions",
        footer:
          "Guidance for automatic session titles, such as a format, language or prefix. Leave "
          + "blank to use the server's title instructions, or the default prompt.",
        in: context, rows: [editor, controls]))
    form.apply(context)
    return form
  }

  private static func titleEditor(
    _ input: NativeValue<Self>, draft: NativeValue<String>, saving: NativeValue<Bool>,
    form: SettingsColumn, in context: NativeViewContext
  ) -> NativeView {
    let editor = ContentField(
      "e.g. Start every title with the ticket id, like OMNI-123.",
      text: draft, lines: 6...14, in: context)
    editor.describeContent("Title instructions")
    editor.identify("settings.session-title-instructions")
    var loaded: TitleInstructionsState?
    form.onUpdate { context in
      let state = input.value.state
      if case .ready(let saved, _) = state {
        if loaded != state { draft.value = saved }
        editor.setEditable(context.isEnabled && !saving.value)
      } else {
        editor.setEditable(false)
      }
      loaded = state
    }
    return editor
  }

  private func commands(
    _ draft: String, saving: Bool, in context: NativeViewContext,
    persist: @escaping (String?) -> Void
  ) -> NativeView {
    let prefix = "settings.session-title-instructions."
    var buttons: [NativeView] = []
    let status: String
    var tooLong = false
    switch state {
    case .failed:
      status = "Couldn't load your title instructions."
      if let retry = actions.load {
        let button = ContentAction("Retry", in: context) { retry(.sessions) }
        button.identify(prefix + "retry")
        buttons.append(button)
      }
    case .loading:
      status = "Loading…"
    case .ready(let saved, let limit):
      let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      let count = TitleInstructionsState.length(of: draft)
      let dirty = saved != trimmed
      tooLong = count > limit
      status = "\(count) / \(limit) characters" + (tooLong ? " — shorten to save" : "")
      if !saved.isEmpty {
        let clear = ContentAction("Clear", in: context) { persist(nil) }
        clear.identify(prefix + "clear")
        clear.isEnabled =
          context.isEnabled && !saving && !dirty && actions.saveTitleInstructions != nil
        buttons.append(clear)
      }
      let save = ContentAction(saving ? "Saving…" : "Save", in: context) {
        persist(trimmed.isEmpty ? nil : trimmed)
      }
      save.identify(prefix + "save")
      save.isEnabled =
        context.isEnabled && dirty && !tooLong && !saving && actions.saveTitleInstructions != nil
      buttons.append(save)
    }
    let label = context.formDetail(status, color: tooLong ? .systemRed : .secondaryText)
    label.identify(prefix + "status")
    return context.settingsActions(buttons, leading: label)
  }
}
