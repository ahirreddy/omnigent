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
      MembersPane(members: state.members, actions: actions, errorMessage: state.errorMessage)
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
