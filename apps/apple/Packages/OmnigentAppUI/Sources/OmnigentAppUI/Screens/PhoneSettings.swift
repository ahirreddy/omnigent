import Foundation
import Observation
import OmnigentUIComponents

#if os(iOS)
  import OmnigentAuthUI
  import OmnigentPlatform
  import OmnigentStores
  import OmnigentTerminalUI
  import UIKit
#endif

// MARK: - Phone Settings Router

enum PhoneSettingsPage: String, Hashable, CaseIterable, Identifiable {
  case general
  case appearance
  case notifications
  case terminal

  var id: Self { self }
  var title: String { rawValue.capitalized }

  init?(tab: String) {
    guard let match = Self.allCases.first(where: { $0.title == tab }) else { return nil }
    self = match
  }

  var systemImage: String {
    switch self {
    case .general: "gearshape"
    case .appearance: "paintpalette"
    case .notifications: "bell.badge"
    case .terminal: "apple.terminal"
    }
  }
}

struct PhoneSettingsRoute: Equatable {
  enum Page: Equatable {
    case app(PhoneSettingsPage)
    case server(ServerSettingsPane)

    init?(launchName name: String) {
      if let page = PhoneSettingsPage(rawValue: name) {
        self = .app(page)
      } else if let pane = ServerSettingsPane(rawValue: name) {
        self = .server(pane)
      } else {
        return nil
      }
    }
  }

  let serverURL: String?
  let page: Page?

  init(_ destination: SettingsDestination, sceneServer: String?) {
    switch destination {
    case .tab(let id):
      serverURL = sceneServer
      page = PhoneSettingsPage(tab: id).flatMap { $0 == .general ? nil : .app($0) }
    case .server(let url, let pane):
      serverURL = url ?? sceneServer
      page = pane.map(Page.server)
    case .harness(let url, _):
      serverURL = url ?? sceneServer
      page = .server(.harnesses)
    case .search:
      serverURL = sceneServer
      page = nil
    }
  }
}

@MainActor
@Observable
final class PhoneSettingsRouter {
  var isPresented = false
  var path: [PhoneSettingsRoute.Page] = []
  var searchQuery = ""
  var isSearching = false
  let navigator = SettingsNavigator()
  @ObservationIgnored var sceneServer: @MainActor () -> String? = { nil }
  @ObservationIgnored private(set) var openAt: OpenSettingsDestinationAction?
  @ObservationIgnored let screen = SettingsScreenPresenter()
  @ObservationIgnored let appearance = AppearanceSettingsPresenter()
  @ObservationIgnored let notifications = NotificationSettingsPresenter()
  @ObservationIgnored private var pendingPage: PhoneSettingsRoute.Page?

  init() {
    openAt = OpenSettingsDestinationAction { [weak self] in self?.open($0) }
    screen.open = { [weak self] in self?.open(.tab(SettingsNavigator.generalTab)) }
    appearance.open = { [weak self] in self?.open(.tab(SettingsNavigator.appearanceTab)) }
    notifications.open = { [weak self] in self?.open(.tab(SettingsNavigator.notificationsTab)) }
  }

  func open(_ destination: SettingsDestination) {
    let route = PhoneSettingsRoute(destination, sceneServer: sceneServer())
    show(route.page, server: route.serverURL)
    if case .harness(_, let focus) = destination { navigator.focusHarness(focus) }
    if case .search = destination { isSearching = true }
  }

  func show(_ page: PhoneSettingsRoute.Page?, server: String?) {
    navigator.show(.server(url: server, pane: nil))
    if isPresented {
      path = page.map { [$0] } ?? []
    } else {
      // Push once the root list is on screen (`screenAppeared()`).
      path = []
      pendingPage = page
      isPresented = true
    }
  }

  func screenAppeared() {
    guard let page = pendingPage else { return }
    pendingPage = nil
    path = [page]
  }
}

// MARK: - Phone Settings Navigation & Host

#if os(iOS)
  final class PhoneSettingsNavigation: NativeLayoutView, UINavigationControllerDelegate {
    private let settings: PhoneSettingsView
    private let router: PhoneSettingsRouter
    private let context: NativeViewContext
    private let list: UIView
    private let search = UISearchBar()
    private let results = NativeListView<Int, SettingsSearchEntry>(
      style: .plain, rowHeight: .automatic(estimated: 56))
    private var matches: [SettingsSearchEntry] = []
    private var loading: Task<Void, Never>?
    private let selection = NativeObservation()
    private let filter = NativeObservation()
    private let focus = NativeObservation()
    private weak var navigation: UINavigationController?
    private weak var root: UIViewController?
    private var pushed: PhoneSettingsRoute.Page?

    init(settings: PhoneSettingsView, in context: NativeViewContext) {
      self.settings = settings
      router = settings.router
      let values = context.setting(\.settingsRevealRequest, settings.reveal)
      self.context = values
      list = settings.serverList(in: values)
      super.init(frame: .zero)
      accessibilityIdentifier = "settings-screen"
      search.placeholder = "Search Settings"
      search.delegate = self
      search.searchTextField.accessibilityIdentifier = "settings-search"
      results.showsSeparators = true
      results.activationPolicy = .singleClick
      results.tableView.keyboardDismissMode = .onDrag
      results.configureUIKitCell = { cell, entry, _ in
        var line = cell.defaultContentConfiguration()
        line.text = entry.title
        line.secondaryText = entry.location
        cell.contentConfiguration = line
        cell.accessibilityIdentifier = "settings-search-result-\(entry.id)"
        cell.accessibilityLabel = [entry.title, entry.location, entry.keys].compactMap(\.self)
          .joined(separator: ", ")
        cell.accessoryView = entry.keys.map {
          let field = contentLabel($0, font: values.font(.caption1), lines: 1)
          field.sizeToFit()
          return field
        }
      }
      results.onActivate = { [weak self] entry, _ in
        if let self { self.settings.pick(entry, in: self.context) }
      }
      for subview in [search, list, results] as [UIView] { addSubview(subview) }
      filter.observe { [weak self] in self?.searchChanged() }
      attachmentDidChange = { [weak self] attached in if attached { self?.attach() } }
    }

    deinit { loading?.cancel() }

    override func arrange(in rect: CGRect) {
      let height = min(rect.height, search.sizeThatFits(rect.size).height)
      search.place(in: CGRect(x: 0, y: 0, width: rect.width, height: height))
      let body = CGRect(x: 0, y: height, width: rect.width, height: max(0, rect.height - height))
      list.place(in: body)
      results.place(in: body)
    }

    private func attach() {
      guard root == nil, let root = containingController, let navigation = root.navigationController
      else { return }
      self.root = root
      self.navigation = navigation
      navigation.delegate = self
      configure(root, title: "Settings")
      Task { [weak self] in
        guard let self, isAttachedToWindow else { return }
        router.screenAppeared()
        selection.bind { [router] in
          router.path.last
        } update: { [weak self] in
          self?.show($0)
        }
        focus.bind { [router] in
          router.isSearching
        } update: { [weak self] active in
          if active {
            self?.search.becomeFirstResponder()
          } else {
            self?.search.resignFirstResponder()
          }
        }
      }
    }

    private func configure(_ controller: UIViewController, title: String) {
      controller.title = title
      controller.navigationItem.largeTitleDisplayMode = .never
      let item = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak router] _ in router?.isPresented = false })
      item.accessibilityIdentifier = "settings-done"
      controller.navigationItem.rightBarButtonItem = item
    }

    private func show(_ next: PhoneSettingsRoute.Page?) {
      guard let navigation, let root, pushed != next else { return }
      let animate = !context.accessibilityReduceMotion && navigation.transitionCoordinator == nil
      guard let next else {
        pushed = nil
        navigation.popToRootViewController(animated: animate)
        return
      }
      let screen = Detail()
      var values = context.setting(\.presentationAnchor, screen.body)
      switch next {
      case .app(let page):
        configure(screen, title: page.title)
        let reveal = NativeSettingsReveal(request: settings.reveal)
        reveal.update(&values)
        screen.reveal = reveal
        screen.body.content = settings.content(page, in: values)
      case .server(let pane):
        configure(screen, title: pane.title)
        screen.body.content = ServerSettingsContainer.pushed(pane, from: list, in: values)
      }
      pushed = next
      navigation.setViewControllers([root, screen], animated: animate)
    }

    func navigationController(
      _ navigationController: UINavigationController, didShow viewController: UIViewController,
      animated: Bool
    ) {
      if viewController === root, navigationController.topViewController === root, pushed != nil {
        pushed = nil
        router.path.removeAll()
      }
    }

    private final class Detail: UIViewController {
      let body = NativeSlot(frame: .zero)
      var reveal: NativeSettingsReveal?

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.addSubview(body)
      }

      override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        var frame = view.safeAreaLayoutGuide.layoutFrame
        frame.size.height = max(
          0, min(frame.maxY, view.keyboardLayoutGuide.layoutFrame.minY) - frame.minY)
        body.place(in: frame)
      }

      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reveal?.reveal(in: body)
      }
    }
  }

  extension PhoneSettingsNavigation: UISearchBarDelegate {
    private func searchChanged() {
      let query = router.searchQuery
      if search.text != query { search.text = query }
      results.isHidden = query.isEmpty
      list.isHidden = !query.isEmpty
      if query.isEmpty {
        loading?.cancel()
        loading = nil
        matches.removeAll()
      } else {
        if loading == nil {
          settings.reveal.value = nil
          loading = Task { [settings] in
            await ServerSettingsContainer.loadSearchPanes(
              navigator: settings.router.navigator,
              connections: SupervisionConnections.shared.connections(including: settings.connection)
            )
          }
        }
        matches = SettingsSearchIndex.results(query, in: settings.searchEntries)
      }
      results.apply(rows: matches)
    }

    private func setSearching(_ active: Bool, on searchBar: UISearchBar) {
      router.isSearching = active
      searchBar.setShowsCancelButton(active, animated: !context.accessibilityReduceMotion)
    }

    func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
      setSearching(true, on: searchBar)
    }
    func searchBarTextDidEndEditing(_ searchBar: UISearchBar) { setSearching(false, on: searchBar) }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
      router.searchQuery = ""
      searchBar.resignFirstResponder()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
      router.searchQuery = searchText
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
      if let match = matches.first { settings.pick(match, in: context) }
    }
  }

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
        action: { [weak self] in self?.openForMeasurement($0) })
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
        if let anchor = context.presentationAnchor, hooks.parentView !== anchor {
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
        theme: context.themePreferences, openSession: { [weak self] in self?.openSession($0, $1) })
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
      private static let perfPages =
        ["close", "usage", "root"] + PhoneSettingsPage.allCases.map(\.rawValue)
        + ServerSettingsPane.allCases.map(\.rawValue)

      private func openFromLaunchArguments() {
        if let server = connection?.supervisedServerURL,
          let name = UserDefaults.standard.string(forKey: "OmnigentOpenSettings")
        {
          openPage(named: name, server: server)
        }
      }

      private func openForMeasurement(_ hook: String) {
        openPage(
          named: String(hook.dropFirst("settings.".count)),
          server: connection?.supervisedServerURL)
      }

      private func openPage(named name: String, server: String?) {
        switch name {
        case "close": router.isPresented = false
        case "usage": selection = .usage
        default: router.show(PhoneSettingsRoute.Page(launchName: name), server: server)
        }
      }
    #endif

    private func openSession(_ server: URL, _ sessionID: String) {
      guard let current = connection?.supervisedServerURL,
        SupervisionConnections.key(current) == SupervisionConnections.key(server.absoluteString)
      else { return }
      router.isPresented = false
      selection = .session(sessionID)
    }
  }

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
        return PressableContent(row, label: page.title, in: context) {
          router.path = [.app(page)]
        }.named("settings-page-\(page.rawValue)")
      }
      var container = ServerSettingsContainer(
        connections: { SupervisionConnections.shared.connections(including: connection) },
        navigator: router.navigator, openSession: openSession,
        leadingSections: context.formSection(views: rows))
      container.pushPane = { router.path = [.server($0)] }
      return container.makeView(in: context)
    }

    private var pages: [PhoneSettingsPage] {
      PhoneSettingsPage.allCases.filter { $0 != .appearance || theme != nil }
    }

    private var serverConnections: [ConnectionStore] {
      SupervisionConnections.shared.connections(including: connection)
    }

    var searchEntries: [SettingsSearchEntry] {
      SettingsSearchIndex.entries(
        SettingsSearchScope(
          categories: pages.map(\.title),
          serverPanes: ServerSettingsContainer.searchablePanes(
            navigator: router.navigator, connections: serverConnections),
          isMac: false))
    }

    func pick(_ entry: SettingsSearchEntry, in context: NativeViewContext) {
      router.searchQuery = ""
      router.isSearching = false
      switch entry.target {
      case .category(let title):
        guard let page = PhoneSettingsPage(tab: title) else { return }
        router.show(.app(page), server: connection?.supervisedServerURL)
      case .serverPane(let pane):
        guard
          let selected = ServerSettingsContainer.searchServerURL(
            navigator: router.navigator, connections: serverConnections)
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
        let group = NativeStack(
          spacing: 16, insets: .init(16),
          views: [
            ObservedContent {
              let paired = PairedMacsSection().makeView(options: context.phoneAuthOptions)
              return paired.intrinsicContentSize.height > 0 ? paired : nil
            },
            ComposerSettingsSection().makeView(in: context),
            ProjectBoardSettingsSection().makeView(in: context),
            SessionSettingsSection().makeView(in: context),
            LinksAndSessionsSettingsSection().makeView(in: context),
          ])
        return NativeScrollPane(content: group)
      case .appearance:
        guard let theme else { return UIView() }
        let values = context.setting(
          \.pickerVisibilitySource,
          PickerVisibilityAdapter.source(
            connection.map { [$0] } ?? SupervisionConnections.shared.connections))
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
