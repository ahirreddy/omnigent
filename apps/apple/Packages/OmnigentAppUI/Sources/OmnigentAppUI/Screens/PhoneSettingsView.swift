#if os(iOS)
  import Foundation
  import OmnigentAuthUI
  import OmnigentPlatform
  import OmnigentStores
  import OmnigentTerminalUI
  import OmnigentUIComponents
  import UIKit

  /// One presentation per scene, shared by menus, links, and keyboard commands.
  final class PhoneSettingsHost {
    private let supervision: PhoneSupervision
    private var connection: ConnectionStore?
    @NativeValue private var selection: SidebarDestination?
    private let router = PhoneSettingsRouter()
    private let observation = NativeObservation()
    private var sheet: NativeSheet?
    private var context = NativeViewContext()
    #if DEBUG
      private var lastServer: String?
      private lazy var hooks = PerformanceHooks(
        Self.perfPages.map { "settings.\($0)" },
        action: { [weak self] in
          self?.openForMeasurement($0)
        })
    #endif

    init(
      supervision: PhoneSupervision, connection: ConnectionStore?,
      selection: NativeValue<SidebarDestination?>
    ) {
      self.supervision = supervision
      self.connection = connection
      _selection = selection
      router.sceneServer = { [weak self] in self?.connection?.supervisedServerURL }
    }

    func update(_ context: inout NativeViewContext, connection: ConnectionStore?) {
      self.connection = connection
      context.openSettingsAt = router.openAt
      context.openSettingsScreen = OpenSettingsScreenAction(presenter: router.screen)
      context.openAppearanceSettings = OpenAppearanceSettingsAction(presenter: router.appearance)
      context.openNotificationSettings = OpenNotificationSettingsAction(
        presenter: router.notifications)
      self.context = context
      observation.bind { [router] in
        router.isPresented
      } update: { [weak self] in
        self?.present($0)
      }
      #if DEBUG
        if let anchor = context.presentationAnchor, hooks.superview !== anchor {
          anchor.addSubview(hooks)
        }
        if connection?.supervisedServerURL != lastServer {
          lastServer = connection?.supervisedServerURL
          Task { [weak self] in self?.openFromLaunchArguments() }
        }
      #endif
    }

    private func present(_ shown: Bool) {
      guard shown else {
        sheet?.dismiss()
        return
      }
      guard sheet == nil else { return }
      let settings = PhoneSettingsView(
        router: router, supervision: supervision, connection: connection,
        theme: context.themePreferences,
        openSession: { [weak self] in self?.openSession($0, $1) })
      sheet = context.presentSheet(
        "Settings", size: CGSize(width: 610, height: 760), showsDone: false,
        onDismiss: { [weak self] in
          self?.sheet = nil
          self?.router.isPresented = false
          self?.router.isSearching = false
          self?.router.searchQuery = ""
          self?.router.path.removeAll()
        }, content: { settings.makeView(in: $0) })
    }

    #if DEBUG
      /// `-OmnigentOpenSettings <page>` opens the screen once the scene is signed in (`usage`
      /// opens the Usage page instead, to check it at this width).
      private func openFromLaunchArguments() {
        guard let server = connection?.supervisedServerURL,
          let name = UserDefaults.standard.string(forKey: "OmnigentOpenSettings")
        else { return }
        if name == "usage" {
          selection = .usage
          return
        }
        router.show(PhoneSettingsRoute.Page(launchName: name), server: server)
      }

      /// The pages `ai.omnigent.perf.settings.<page>` opens (docs/performance.md); `close`
      /// dismisses the screen.
      private static let perfPages =
        ["close", "usage", "root"] + PhoneSettingsPage.allCases.map(\.rawValue)
        + ServerSettingsPane.allCases.map(\.rawValue)

      private func openForMeasurement(_ hook: String) {
        let name = String(hook.dropFirst("settings.".count))
        switch name {
        case "close": router.isPresented = false
        case "usage": selection = .usage
        default:
          router.show(
            PhoneSettingsRoute.Page(launchName: name), server: connection?.supervisedServerURL)
        }
      }
    #endif

    /// Unarchive's open: the scene shows the session when it is on the scene's server.
    private func openSession(_ server: URL, _ sessionID: String) {
      guard let current = connection?.supervisedServerURL,
        SupervisionConnections.key(current) == SupervisionConnections.key(server.absoluteString)
      else { return }
      router.isPresented = false
      selection = .session(sessionID)
    }
  }

  /// Settings on iPhone and iPad: General, Appearance, Notifications and Terminal, then the
  /// server's panes, in one navigation stack (the Mac shows them in its Settings window).
  struct PhoneSettingsView {
    let router: PhoneSettingsRouter
    let supervision: PhoneSupervision
    let connection: ConnectionStore?
    let theme: ThemePreferences?
    let openSession: @MainActor (URL, String) -> Void
    let reveal = NativeValue<SettingsReveal?>.local(nil)

    func makeView(in context: NativeViewContext) -> NativeView {
      PhoneSettingsNavigation(settings: self, in: context)
    }

    func serverList(in context: NativeViewContext) -> NativeView {
      let rows = pages.map { page in
        let row = NativeStack(.horizontal, spacing: 10, alignment: .center)
        row.append(contentIcon(page.systemImage, color: .primaryText), fixed: 24)
        row.append(contentLabel(page.title, font: context.font(.body)), share: 1)
        row.append(contentIcon("chevron.forward", size: 13))
        let action = PressableContent(row, label: page.title, in: context) {
          router.path = [.app(page)]
        }
        return action.named("settings-page-\(page.rawValue)")
      }
      var container = ServerSettingsContainer(
        connections: { SupervisionConnections.shared.connections(including: connection) },
        navigator: router.navigator, openSession: openSession,
        leadingSections: context.formSection(views: rows))
      container.pushPane = { router.path = [.server($0)] }
      return container.makeView(in: context)
    }

    /// The pages this screen shows, in order.
    private var pages: [PhoneSettingsPage] {
      PhoneSettingsPage.allCases.filter { $0 != .appearance || theme != nil }
    }

    /// Settings search over the pages shown and the server panes offered.
    var searchEntries: [SettingsSearchEntry] {
      let connections = SupervisionConnections.shared.connections(including: connection)
      return SettingsSearchIndex.entries(
        SettingsSearchScope(
          categories: pages.map(\.title),
          serverPanes: ServerSettingsContainer.searchablePanes(
            navigator: router.navigator, connections: connections),
          isMac: false))
    }

    /// Pushes a result's page and scrolls to its row; a shortcut opens Keyboard Shortcuts.
    func pick(_ entry: SettingsSearchEntry, in context: NativeViewContext) {
      router.searchQuery = ""
      router.isSearching = false
      let server = connection?.supervisedServerURL
      switch entry.target {
      case .category(let title):
        guard let page = PhoneSettingsPage.allCases.first(where: { $0.title == title }) else {
          return
        }
        router.show(.app(page), server: server)
      case .serverPane(let pane):
        guard
          let selected = ServerSettingsContainer.searchServerURL(
            navigator: router.navigator,
            connections: SupervisionConnections.shared.connections(including: connection))
        else { return }
        router.show(.server(pane), server: selected)
      case .shortcut:
        KeyboardShortcutsSheet().present(in: context)
        return
      }
      reveal.value = entry.anchor.map { SettingsReveal(anchor: $0) }
    }

    func content(_ page: PhoneSettingsPage, in context: NativeViewContext) -> NativeView {
      switch page {
      case .general:
        let group = NativeStack(spacing: 16, insets: .init(16))
        group.append(
          ObservedContent {
            let paired = PairedMacsSection().makeView(options: context.phoneAuthOptions)
            return paired.intrinsicContentSize.height > 0 ? paired : nil
          })
        group.append(ComposerSettingsSection().makeView(in: context))
        group.append(ProjectBoardSettingsSection().makeView(in: context))
        group.append(SessionSettingsSection().makeView(in: context))
        group.append(LinksAndSessionsSettingsSection().makeView(in: context))
        return NativeScrollPane(content: group)
      case .appearance:
        guard let theme else { return UIView() }
        var values = context
        values.pickerVisibilitySource = PickerVisibilityAdapter.source(
          connection.map { [$0] } ?? SupervisionConnections.shared.connections)
        return AppearanceSettingsView(preferences: theme, includesData: true).makeView(in: values)
      case .notifications:
        return PhoneNotificationSettingsView(supervision: supervision).makeView(in: context)
      case .terminal:
        let settings = TerminalSettingsView()
        settings.update(in: context)
        return settings
      }
    }
  }
#endif
