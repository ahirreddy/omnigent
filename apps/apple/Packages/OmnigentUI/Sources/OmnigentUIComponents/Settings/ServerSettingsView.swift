public import SwiftUI

/// Server settings as native panes: a server picker, then the panes the server and caller offer
/// (Account, Harnesses, MCP, Integrations, Git, Import, the Admin panes and Archived sessions).
/// Each pane loads when shown. The Mac's Settings page shows them as a list and a detail;
/// iPhone and iPad as a list inside the host's `NavigationStack`, under the host's own rows,
/// each pane pushed by its ``ServerSettingsPane`` value.
public struct ServerSettingsView: View {
  private let state: ServerSettingsViewState
  @Binding private var selectedServer: String?
  private let actions: ServerSettingsActions
  private let hostedPane: (ServerSettingsPane) -> AnyView?
  @Binding private var hostPane: ServerSettingsPane?
  private let usesHostPane: Bool
  private let leadingSections: AnyView?
  @State private var localPane: ServerSettingsPane?

  /// Creates the settings.
  /// - Parameters:
  ///   - state: The selected server's settings.
  ///   - selectedServer: The server whose settings show.
  ///   - selectedPane: The shown pane, so the host can open one; the view keeps its own when
  ///     `nil`. The Mac layout only: iPhone and iPad push panes on the host's path.
  ///   - actions: Loads and changes.
  ///   - leadingSections: The host's own list sections above the server's panes (iPhone and
  ///     iPad), for example General and Appearance.
  ///   - hostedPane: A pane the host draws itself (for example Harnesses over the app's stores),
  ///     or `nil` for the built-in one.
  public init(
    state: ServerSettingsViewState, selectedServer: Binding<String?>,
    selectedPane: Binding<ServerSettingsPane?>? = nil, actions: ServerSettingsActions,
    leadingSections: AnyView? = nil,
    hostedPane: @escaping (ServerSettingsPane) -> AnyView? = { _ in nil }
  ) {
    self.state = state
    _selectedServer = selectedServer
    _hostPane = selectedPane ?? .constant(nil)
    usesHostPane = selectedPane != nil
    self.actions = actions
    self.leadingSections = leadingSections
    self.hostedPane = hostedPane
  }

  private var pane: Binding<ServerSettingsPane?> { usesHostPane ? $hostPane : $localPane }

  #if os(macOS)
    /// The pane list's width on the Mac's Settings page.
    static let paneListWidth: CGFloat = 200
    /// The least the two columns need: they fit beside the page's sidebar in the smallest window.
    static let minimumSize = CGSize(width: 440, height: 400)
  #endif

  private var shownPane: ServerSettingsPane? {
    let selected = usesHostPane ? hostPane : localPane
    return selected.flatMap { state.panes.contains($0) ? $0 : nil } ?? state.panes.first
  }

  /// The settings.
  public var body: some View {
    #if os(macOS)
      splitLayout
    #else
      stackLayout
    #endif
  }

  #if os(macOS)
    /// Two columns side by side, not a `NavigationSplitView`: that one puts its own items in
    /// the window's toolbar, which the Settings page hides.
    private var splitLayout: some View {
      HStack(spacing: 0) {
        MacServerSettingsNavigation(
          panes: state.panes, selectedPane: shownPane, selectPane: { pane.wrappedValue = $0 },
          servers: state.servers, selectedServer: $selectedServer
        )
        .frame(width: Self.paneListWidth)
        Divider()
        paneForm(shownPane).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("server-settings")
    }
  #else
    private var stackLayout: some View {
      List {
        leadingSections
        if state.servers.count > 1 {
          Section { serverPicker }
        }
        if let error = state.errorMessage {
          Section { errorLabel(error) }
        }
        paneSections { pane in
          NavigationLink(value: pane) {
            // Theme ink, as the sidebar's rows, not the system blue.
            Label(pane.title, systemImage: pane.systemImage)
              .foregroundStyle(ThemeColor.primary)
          }
          .accessibilityIdentifier("server-settings-pane-\(pane.rawValue)")
        }
      }
      .navigationDestination(for: ServerSettingsPane.self) { paneForm($0) }
      .task(id: selectedServer) { actions.loadServer?() }
      .accessibilityIdentifier("server-settings")
    }
  #endif

  #if os(iOS)
    @ViewBuilder
    private func paneSections<Row: View>(row: @escaping (ServerSettingsPane) -> Row) -> some View {
      let groups = ServerPaneSections(state.panes)
      Section {
        ForEach(groups.general, content: row)
      } header: {
        Text(serverName)
      }
      if !groups.customize.isEmpty {
        Section("Customize") { ForEach(groups.customize, content: row) }
      }
      if !groups.admin.isEmpty {
        Section("Admin") { ForEach(groups.admin, content: row) }
      }
      if groups.hasArchived {
        Section { row(.archived) }
      }
    }

    private var serverName: String {
      state.servers.first { $0.id == selectedServer }?.name ?? "Server"
    }

    private var serverPicker: some View {
      Picker("Server", selection: $selectedServer) {
        ForEach(state.servers) { server in
          Text(server.name).tag(Optional(server.id))
        }
      }
      .accessibilityIdentifier("server-settings-picker")
    }

  #endif

  private func errorLabel(_ error: String) -> some View {
    Label(error, systemImage: "exclamationmark.triangle.fill")
      .foregroundStyle(Theme.failure)
      .textSelection(.enabled)
  }

  /// One pane's form, loading its data when the server or the pane changes.
  private func paneForm(_ pane: ServerSettingsPane?) -> some View {
    paneBody(pane)
      #if os(iOS)
        .modifier(PushedPaneReveal())
        .navigationTitle(pane?.title ?? "Server Settings")
        .navigationBarTitleDisplayMode(.inline)
      #endif
      .task(id: LoadKey(server: selectedServer, pane: pane)) {
        if let pane { actions.load?(pane) }
      }
      .accessibilityIdentifier(
        pane.map { "server-settings-\($0.rawValue)" } ?? "server-settings-none")
  }

  @ViewBuilder private func paneBody(_ pane: ServerSettingsPane?) -> some View {
    let hosted = pane.flatMap(hostedPane)
    #if os(macOS)
      let ownsScrollView = pane == .archived || pane == .policies
    #else
      let ownsScrollView = pane == .archived
    #endif
    if let pane, ownsScrollView, hosted == nil {
      VStack(alignment: .leading, spacing: 0) {
        if let error = state.errorMessage { errorLabel(error) }
        if state.isLoading { ProgressView().frame(maxWidth: .infinity) }
        sessionPane(pane)
      }
      .disabled(state.isSaving)
    } else {
      #if os(iOS)
        if let hosted { hosted } else { builtInForm(pane, hosted: nil) }
      #else
        builtInForm(pane, hosted: hosted)
      #endif
    }
  }

  private func builtInForm(_ pane: ServerSettingsPane?, hosted: AnyView?) -> some View {
    Form {
      if let error = state.errorMessage {
        Section { errorLabel(error) }
      }
      if state.isLoading {
        ProgressView().frame(maxWidth: .infinity)
      }
      if let hosted {
        // A hosted pane is a form of its own; only the outer form draws on the page.
        hosted.scrollContentBackground(.hidden)
      } else {
        builtInPane(pane)
      }
    }
    .formStyle(.grouped)
    .disabled(state.isSaving)
  }

  @ViewBuilder private func builtInPane(_ pane: ServerSettingsPane?) -> some View {
    switch pane {
    case .account: AccountSettingsPane(account: state.account, actions: actions)
    case .harnesses: harnesses
    case .customAgents: Text("Custom agents are not available here.").foregroundStyle(.secondary)
    case .mcp:
      MCPPane(services: state.mcpServices, actions: actions, errorMessage: state.errorMessage)
    case .integrations: IntegrationsPane(connections: state.connections, actions: actions)
    case .git: GitSettingsPane(archiveWorktreeCleanup: state.archiveWorktreeCleanup)
    case .some(let other): sessionPane(other)
    case nil: Text("Sign in to a server to see its settings.").foregroundStyle(.secondary)
    }
  }

  /// Sessions, Import Sessions and Archived Sessions; the Admin panes otherwise.
  @ViewBuilder private func sessionPane(_ pane: ServerSettingsPane) -> some View {
    switch pane {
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
        revision: state.archiveProjectRevision, projectFailure: state.archiveProjectFailure
      )
      .id([selectedServer, state.account?.userID])
    default: adminPane(pane)
    }
  }

  /// General, Members, Policies and Sharing.
  @ViewBuilder private func adminPane(_ pane: ServerSettingsPane) -> some View {
    switch pane {
    case .adminGeneral:
      AdminGeneralPane(sharing: state.sharing, advisor: state.advisor, actions: actions)
    case .members:
      MembersPane(members: state.members, actions: actions, errorMessage: state.errorMessage)
    case .policies:
      PoliciesPane(
        policies: state.policies, templates: state.policyTemplates, actions: actions,
        errorMessage: state.errorMessage)
    case .sharing: SharingPane(sharing: state.sharing, actions: actions)
    default: EmptyView()
    }
  }

  private var harnesses: some View {
    Section {
      ForEach(state.harnesses) { harness in
        Toggle(
          isOn: Binding(
            get: { harness.isEnabled }, set: { actions.setHarnessEnabled?(harness, $0) })
        ) {
          HStack(spacing: Theme.Spacing.small) {
            HarnessGlyph(harness: harness.harness, size: 18)
            VStack(alignment: .leading) {
              Text(harness.name)
              if let note = harness.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
          }
        }
        .disabled(actions.setHarnessEnabled == nil)
      }
    }
  }
}

/// Reloads a pane when the server or the pane changes.
private struct LoadKey: Hashable {
  let server: String?
  let pane: ServerSettingsPane?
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
