#if os(iOS)
  import OmnigentPlatform
  import OmnigentStores
  import OmnigentUIComponents
  import UIKit

  /// Uses the sheet's own navigation controller for back gestures and deep-link replacement.
  final class PhoneSettingsNavigation: NativeLayoutView, UINavigationControllerDelegate {
    private let settings: PhoneSettingsView
    private let router: PhoneSettingsRouter
    private let context: NativeViewContext
    private let list: UIView
    private let search = UISearchBar()
    private let results = UITableView(frame: .zero, style: .plain)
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
      var values = context
      values.settingsRevealRequest = settings.reveal
      self.context = values
      list = settings.serverList(in: values)
      super.init(frame: .zero)
      accessibilityIdentifier = "settings-screen"
      search.placeholder = "Search Settings"
      search.delegate = self
      search.searchTextField.accessibilityIdentifier = "settings-search"
      addSubview(search)
      addSubview(list)
      results.dataSource = self
      results.delegate = self
      results.rowHeight = UITableView.automaticDimension
      results.estimatedRowHeight = 56
      results.keyboardDismissMode = .onDrag
      results.register(UITableViewCell.self, forCellReuseIdentifier: "result")
      addSubview(results)
      filter.observe { [weak self] in self?.searchChanged() }
      attachmentDidChange = { [weak self] attached in
        if attached { self?.attach() }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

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
        guard let self, window != nil else { return }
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
      var values = context
      values.presentationAnchor = screen.body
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

  extension PhoneSettingsNavigation: UISearchBarDelegate, UITableViewDataSource, UITableViewDelegate
  {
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
      results.reloadData()
    }

    func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
      router.isSearching = true
      searchBar.setShowsCancelButton(true, animated: !context.accessibilityReduceMotion)
    }

    func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
      router.isSearching = false
      searchBar.setShowsCancelButton(false, animated: !context.accessibilityReduceMotion)
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
      router.searchQuery = ""
      searchBar.resignFirstResponder()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
      router.searchQuery = searchText
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
      guard let match = matches.first else { return }
      settings.pick(match, in: context)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      matches.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let entry = matches[indexPath.row]
      let cell = tableView.dequeueReusableCell(withIdentifier: "result", for: indexPath)
      var line = cell.defaultContentConfiguration()
      line.text = entry.title
      line.secondaryText = entry.location
      cell.contentConfiguration = line
      cell.accessibilityIdentifier = "settings-search-result-\(entry.id)"
      cell.accessibilityLabel = [entry.title, entry.location, entry.keys].compactMap { $0 }.joined(
        separator: ", ")
      cell.accessoryView = entry.keys.map {
        let field = contentLabel($0, font: context.font(.caption1), lines: 1)
        field.sizeToFit()
        return field
      }
      return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: false)
      settings.pick(matches[indexPath.row], in: context)
    }
  }
#endif
