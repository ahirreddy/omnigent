#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  /// Home navigation on the folding phone. Projects and All Sessions keep their own directories.
  struct MobileSidebarHome: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileSidebarHomeController
    let sidebar: SidebarView
    @NativeValue var section: PhoneSidebarSection

    func makeControl(context: Context) -> MobileSidebarHomeController {
      MobileSidebarHomeController(style: .plain)
    }

    func refresh(_ controller: MobileSidebarHomeController, context: Context) {
      controller.show(self, environment: context.environment)
    }
  }

  class MobileSessionTableController: UITableViewController {
    // UIKit may prepare a cell before it appears, then keep it through a model update.
    private var currentCells: Set<ObjectIdentifier> = []

    func beginCellUpdates() {
      currentCells.removeAll(keepingCapacity: true)
    }

    func didConfigure(_ cell: UITableViewCell) {
      currentCells.insert(ObjectIdentifier(cell))
    }

    func refreshVisibleCells() {
      for cell in tableView.visibleCells where !currentCells.contains(ObjectIdentifier(cell)) {
        if let path = tableView.indexPath(for: cell) { refresh(cell, at: path) }
      }
    }

    func refresh(_ cell: UITableViewCell, at path: IndexPath) {}

    override func tableView(
      _ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath
    ) {
      if !currentCells.contains(ObjectIdentifier(cell)) { refresh(cell, at: indexPath) }
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobileRecentSessionCell.self, forCellReuseIdentifier: "sidebar-recent")
      tableView.selfSizingInvalidation = .enabledIncludingConstraints
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.keyboardDismissMode = .interactive
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 48
      tableView.sectionHeaderTopPadding = 0
      tableView.selectionFollowsFocus = false
    }

    override func tableView(
      _ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
      (tableView.cellForRow(at: indexPath) as? MobileRecentSessionCell)?.swipeActions(leading: true)
    }

    override func tableView(
      _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
      (tableView.cellForRow(at: indexPath) as? MobileRecentSessionCell)?.swipeActions(
        leading: false)
    }
  }

  final class MobileSidebarHomeController: MobileSessionTableController {
    nonisolated enum Group: Hashable, Sendable { case top, recents, tools, grids }
    nonisolated enum Row: Hashable, Sendable {
      case projects, allSessions
      case session(String)
      case navigation(String)
    }

    private struct Content {
      let home: MobileSidebarHome
      let environment: NativeViewContext
      let recent: [String: SessionSummary]
    }

    private var content: Content?
    private var home: MobileSidebarHome? { content?.home }

    private var sections: [[Row]] = []
    private var routes: [String: SidebarNavigationItem] = [:]
    private lazy var source = UITableViewDiffableDataSource<Group, Row>(
      tableView: tableView
    ) { [weak self] table, path, row in
      let reuse = if case .session = row { "sidebar-recent" } else { "sidebar-home-row" }
      let cell = table.dequeueReusableCell(withIdentifier: reuse, for: path)
      if let cell = cell as? Cell { self?.configure(cell, for: row) }
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(Cell.self, forCellReuseIdentifier: "sidebar-home-row")
      tableView.accessibilityIdentifier = "phone-sidebar-home"
    }

    func show(_ home: MobileSidebarHome, environment: NativeViewContext) {
      loadViewIfNeeded()
      beginCellUpdates()
      let state = home.sidebar.state
      let recents = SidebarSections.recents(state)
      let recent = Dictionary(recents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      content = Content(home: home, environment: environment, recent: recent)
      let items = SidebarNavigationItem.rows(
        state, gadgets: home.sidebar.gadgets,
        filters: home.sidebar.actions.setQuickFilter != nil)
      var groups: [Group] = [.top, .recents, .tools]
      var next: [[Row]] = [
        [.navigation("sidebar-new-session"), .projects],
        recents.map { .session($0.id) } + [.allSessions],
        items.filter { $0 != .newSession }.map { .navigation($0.homeKey) },
      ]
      let grids = state.grids.map(SidebarNavigationItem.grid)
      if !grids.isEmpty {
        groups.append(.grids)
        next.append(grids.map { .navigation($0.homeKey) })
      }
      routes = Dictionary(
        (items + grids).map { ($0.homeKey, $0) }, uniquingKeysWith: { first, _ in first })
      var seen: Set<Row> = []
      next = next.map { $0.filter { seen.insert($0).inserted } }
      if sections != next {
        sections = next
        var snapshot = NSDiffableDataSourceSnapshot<Group, Row>()
        snapshot.appendSections(groups)
        for (group, rows) in zip(groups, next) { snapshot.appendItems(rows, toSection: group) }
        source.apply(snapshot, animatingDifferences: false)
      }
      refreshVisibleCells()
    }

    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      guard let cell = cell as? Cell, let row = source.itemIdentifier(for: path) else { return }
      configure(cell, for: row)
    }

    private func configure(_ cell: Cell, for row: Row) {
      didConfigure(cell)
      guard let content else { return }
      let sidebar = content.home.sidebar
      cell.begin(row)
      let accessory: UITableViewCell.AccessoryType = row == .projects ? .disclosureIndicator : .none
      cell.accessoryType = accessory
      cell.selectionStyle = .none
      var selected = false
      switch row {
      case .projects:
        cell.nativeLabel(
          title: String(localized: "Projects"), symbol: "folder", id: "phone-sidebar-projects"
        )
      case .allSessions:
        cell.nativeLabel(
          title: String(localized: "View all sessions"), symbol: nil,
          id: "phone-sidebar-all-sessions")
      case .session(let id):
        guard let session = content.recent[id], let recent = cell as? MobileRecentSessionCell
        else { return }
        selected = sidebar.rowIsSelected(session)
        let place = SidebarRowPlace(family: .standalone, target: nil, detail: nil)
        var environment = content.environment
        environment.isPhoneRecentSession = true
        recent.show(sidebar.tableSession(session, place: place), environment: environment)
      case .navigation(let key):
        guard let item = routes[key] else { return }
        selected = item.isSelected(in: sidebar.state, selection: sidebar.selection)
        item.configure(cell, in: sidebar, environment: content.environment)
      }
      cell.open = { [weak self] in self?.open(row) ?? false }
      cell.markSelected(selected, environment: content.environment)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: false)
      if let row = source.itemIdentifier(for: indexPath) { _ = open(row) }
    }

    private func open(_ row: Row) -> Bool {
      guard let home, content?.environment.isEnabled == true else { return false }
      switch row {
      case .projects: home.section = .projects
      case .allSessions: home.section = .allSessions
      case .session(let id):
        guard let session = content?.recent[id] else { return false }
        home.sidebar.select(home.sidebar.state.destination(of: session))
      case .navigation(let key):
        guard let item = routes[key] else { return false }
        return item.open(in: home.sidebar)
      }
      return true
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      if let recent = tableView.cellForRow(at: indexPath) as? MobileRecentSessionCell {
        return recent.menuConfiguration()
      }
      guard case .navigation(let key) = source.itemIdentifier(for: indexPath),
        let home, let item = routes[key]
      else { return nil }
      return item.menuConfiguration(in: home.sidebar)
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int)
      -> UIView?
    {
      let title: String
      switch source.sectionIdentifier(for: section) {
      case .recents: title = String(localized: "Recents")
      case .grids: title = String(localized: "Grids")
      default: return nil
      }
      let header = UITableViewHeaderFooterView(reuseIdentifier: nil)
      var label = UIListContentConfiguration.header()
      label.text = title
      label.textProperties.font = .preferredFont(
        forTextStyle: .subheadline, compatibleWith: traitCollection)
      label.textProperties.color = PhoneSidebarStyle.caption
      label.directionalLayoutMargins.leading = 28
      header.contentConfiguration = label
      header.backgroundConfiguration = .clear()
      header.accessibilityTraits = .header
      return header
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int)
      -> CGFloat
    {
      switch source.sectionIdentifier(for: section) {
      case .recents, .grids: UITableView.automaticDimension
      default: .leastNormalMagnitude
      }
    }
  }

  extension SidebarNavigationItem {
    func configure(
      _ cell: MobileSidebarHomeController.Cell, in sidebar: SidebarView,
      environment: NativeViewContext
    ) {
      let item = self
      if item == .pagesFailure, let failure = sidebar.state.pagesFailure {
        cell.showPagesFailure(failure, retry: sidebar.actions.retryPages)
      } else if let model = SidebarNavigationSource(
        item, state: sidebar.state, selection: sidebar.selection, actions: sidebar.actions,
        gadgets: sidebar.gadgets)
      {
        cell.showNavigation(model, environment: environment)
      }
    }

    func open(in sidebar: SidebarView) -> Bool {
      let item = self
      if item == .pagesFailure {
        guard let retry = sidebar.actions.retryPages else { return false }
        retry()
      } else if let destination = item.destination {
        sidebar.select(destination)
      } else {
        guard
          let toggle = SidebarNavigationSource(
            item, state: sidebar.state, selection: sidebar.selection, actions: sidebar.actions,
            gadgets: sidebar.gadgets)?
            .toggle
        else { return false }
        toggle()
      }
      return true
    }

    func menuConfiguration(in sidebar: SidebarView) -> UIContextMenuConfiguration? {
      let item = self
      if item == .gadgets, let gadgets = sidebar.gadgets {
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
          let refresh = UIAction(
            title: SidebarGadgets.refreshTitle,
            image: UIImage(systemName: "arrow.clockwise")
          ) { _ in gadgets.action.refresh() }
          return UIMenu(title: gadgets.snapshot.failure ?? "", children: [refresh])
        }
      }
      guard case .grid(let grid) = item, let remove = grid.deleteAction(in: sidebar.actions)
      else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        UIMenu(children: [
          UIAction(
            title: SidebarGrid.deleteTitle, image: UIImage(systemName: "trash"),
            attributes: .destructive
          ) { _ in remove() }
        ])
      }
    }

    var homeKey: String {
      labelInfo?.identifier ?? "sidebar-pages-failure"
    }
  }

  // MARK: - MobileSidebarHomeCell

  extension MobileSidebarHomeController {
    class Cell: UITableViewCell {
      private let observation = SidebarCellObservation()
      private var identity: Row?
      private var navigation: SidebarNavigationItem?
      private var lastBadge: String?
      var open: (() -> Bool)?

      func begin(_ row: Row) {
        observation.cancel()
        guard identity != row else { return }
        identity = row
        navigation = nil
        lastBadge = nil
        accessoryView = nil
        accessibilityTraits.remove(.staticText)
        accessibilityValue = nil
        accessibilityHint = nil
      }

      override func prepareForReuse() {
        super.prepareForReuse()
        observation.cancel()
        identity = nil
        open = nil
      }

      override func accessibilityActivate() -> Bool {
        open?() ?? super.accessibilityActivate()
      }
    }
  }

  extension MobileSidebarHomeController.Cell {
    func showPagesFailure(_ failure: String, retry: (@MainActor () -> Void)?) {
      var label = UIListContentConfiguration.cell()
      label.image = UIImage(systemName: "exclamationmark.circle")
      label.imageProperties.tintColor = .secondaryLabel
      label.text = SidebarNavigationItem.pagesFailureText
      label.textProperties.color = .secondaryLabel
      label.textProperties.font = .preferredFont(forTextStyle: .caption1)
      label.textProperties.numberOfLines = 0
      label.directionalLayoutMargins = .init(top: 8, leading: 28, bottom: 8, trailing: 12)
      if contentConfiguration as? UIListContentConfiguration != label {
        contentConfiguration = label
      }
      accessibilityIdentifier = "sidebar-pages-failure"
      accessibilityHint = failure
      accessibilityTraits = retry == nil ? .staticText : .button
      guard retry != nil else {
        accessoryView = nil
        return
      }
      guard accessoryView == nil else { return }
      let action = UIAction(title: String(localized: "Retry")) { [weak self] action in
        guard let self, let button = action.sender as? UIButton, accessoryView === button else {
          return
        }
        _ = open?()
      }
      let button = UIButton(configuration: .plain(), primaryAction: action)
      button.accessibilityIdentifier = "sidebar-pages-retry"
      button.sizeToFit()
      accessoryView = button
    }

    func markSelected(_ selected: Bool, environment: NativeViewContext) {
      var fill = UIBackgroundConfiguration.clear()
      if selected {
        fill.cornerRadius = Theme.Radius.large
        fill.backgroundInsets = NSDirectionalEdgeInsets(
          top: 1, leading: 20, bottom: 1, trailing: 20)
        fill.backgroundColor = UIColor.label.withAlphaComponent(
          environment.colorScheme == .dark ? 0.16 : 0.05)
        if environment.colorSchemeContrast == .increased {
          fill.strokeColor = ThemeColor.border.resolve(in: environment)
          fill.strokeWidth = 1
        }
      }
      if self.backgroundConfiguration != fill { self.backgroundConfiguration = fill }
      configureAccessibility(selected: selected)
    }

    func showNavigation(_ model: SidebarNavigationSource, environment: NativeViewContext) {
      let label = model.label
      let isFilter = if case .filter = model.item { true } else { false }
      let reuse = model.liveBadge != nil && navigation == model.item
      let badge = reuse ? lastBadge : model.snapshotBadge
      lastBadge = badge
      navigation = model.item
      nativeLabel(
        title: label.title, symbol: label.symbol, id: label.identifier,
        badge: isFilter ? nil : badge, indent: model.item.indent,
        medium: model.item == .newSession || (isFilter && model.selected))
      accessibilityHint = model.hint
      if isFilter { showCount(badge, in: environment) }
      if let live = model.liveBadge {
        observation.observe(live) { [weak self] badge in
          guard let self else { return }
          guard lastBadge != badge else { return }
          lastBadge = badge
          if isFilter {
            showCount(badge, in: environment)
          } else if var config = contentConfiguration as? UIListContentConfiguration,
            config.secondaryText != badge
          {
            config.secondaryText = badge
            contentConfiguration = config
          }
        }
      }
    }

    private func showCount(_ value: String?, in environment: NativeViewContext) {
      accessibilityValue = value
      guard let value else {
        accessoryView = nil
        return
      }
      let badge = accessoryView as? UILabel ?? UILabel()
      let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      badge.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold)
      badge.text = value
      badge.textAlignment = .center
      badge.isAccessibilityElement = false
      let tint = navigation == .filter(.needsResponse) ? Theme.attention : Theme.secondary
      badge.textColor = tint.resolve(in: environment)
      badge.backgroundColor = ThemeColor.hover.resolve(in: environment)
      badge.sizeToFit()
      badge.frame.size.width += 2 * Theme.Spacing.small
      badge.frame.size.height += 2 * Theme.Spacing.tiny
      badge.layer.cornerRadius = badge.bounds.height / 2
      badge.clipsToBounds = true
      if accessoryView !== badge { accessoryView = badge }
      setNeedsLayout()
    }

    func nativeLabel(
      title: String, symbol: String?, id: String, badge: String? = nil,
      indent: CGFloat = 0, medium: Bool = false
    ) {
      var label = UIListContentConfiguration.valueCell()
      label.text = title
      label.secondaryText = badge
      label.image = symbol.flatMap { UIImage(systemName: $0) }
      label.imageProperties.tintColor = PhoneSidebarStyle.ink
      label.imageProperties.reservedLayoutSize = CGSize(width: symbol == nil ? 0 : 24, height: 0)
      label.imageToTextPadding = 16
      label.textProperties.color = PhoneSidebarStyle.ink
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      label.textProperties.font =
        medium ? .systemFont(ofSize: font.pointSize, weight: .medium) : font
      label.directionalLayoutMargins = .init(
        top: 12, leading: 28 + indent, bottom: 12, trailing: 28)
      if self.contentConfiguration as? UIListContentConfiguration != label {
        self.contentConfiguration = label
      }
      self.accessibilityIdentifier = id
      self.accessibilityTraits.insert(.button)
    }
  }

  // MARK: - MobileSidebarFooterCells

  extension UITableViewCell {
    fileprivate func installFooter(_ views: [UIView], spacing: CGFloat = 0) {
      isAccessibilityElement = false
      selectionStyle = .none
      backgroundConfiguration = .clear()
      for case let button as UIButton in views {
        button.isPointerInteractionEnabled = true
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        let target = button.heightAnchor.constraint(
          greaterThanOrEqualToConstant: Theme.Control.target)
        target.priority = .defaultHigh
        target.isActive = true
      }
      let stack = UIStackView(arrangedSubviews: views)
      stack.axis = .vertical
      stack.spacing = spacing
      stack.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(stack)
      let guide = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        stack.topAnchor.constraint(
          equalTo: contentView.topAnchor, constant: Theme.Spacing.extraSmall),
        stack.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.extraSmall),
      ])
    }

    fileprivate func updateFooter(_ environment: NativeViewContext) {
      applyDirection(environment)
      let size = environment.dynamicTypeSize.category
      if traitCollection.preferredContentSizeCategory != size {
        traitOverrides.preferredContentSizeCategory = size
      }
      let color = Theme.accent.resolve(in: environment)
      if tintColor != color { tintColor = color }
    }
  }

  extension UIView {
    func applyDirection(_ environment: NativeViewContext) {
      let direction: UISemanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      if semanticContentAttribute != direction { semanticContentAttribute = direction }
    }
  }

  extension UIMenu {
    static func deferred(_ children: @escaping @MainActor () -> [UIMenuElement]) -> UIMenu {
      UIMenu(children: [UIDeferredMenuElement.uncached { complete in complete(children()) }])
    }
  }

  extension UITableViewCell {
    func pinToContentView(
      _ view: UIView, leading: CGFloat, trailing: CGFloat, top: CGFloat = 0, bottom: CGFloat = 0,
      minHeight: CGFloat? = nil
    ) {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
      var constraints = [
        view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: leading),
        view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -trailing),
        view.topAnchor.constraint(equalTo: contentView.topAnchor, constant: top),
        view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -bottom),
      ]
      if let minHeight {
        constraints.append(view.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight))
      }
      NSLayoutConstraint.activate(constraints)
    }
  }

  final class MobileSidebarPagingCell: UITableViewCell {
    private let search = TouchPrimaryActionButton(configuration: .plain())
    private let more = TouchPrimaryActionButton(configuration: .plain())
    private var commands = SidebarPagingCommands()
    private var displaying = false
    private let paging = SidebarPagingTracker()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      installFooter([search, more])
      search.contentHorizontalAlignment = .leading
      search.configuration?.image = UIImage(systemName: "magnifyingglass")
      search.configuration?.imagePadding = Theme.Spacing.small
      more.configuration?.baseForegroundColor = .secondaryLabel
      search.configuration?.titleLineBreakMode = .byWordWrapping
      more.configuration?.titleLineBreakMode = .byWordWrapping
      search.addAction(
        UIAction { [weak self] _ in
          guard let self, search.isEnabled else { return }
          commands.search?()
        }, for: .primaryActionTriggered)
      more.addAction(UIAction { [weak self] _ in self?.loadMore() }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ commands: SidebarPagingCommands, environment: NativeViewContext) {
      let previous = self.commands.nextPage
      let searchChanged = (self.commands.search == nil) != (commands.search == nil)
      self.commands = commands
      let page = commands.nextPage
      paging.transition(from: previous, to: page)
      updateFooter(environment)
      search.isHidden = commands.search == nil
      search.isEnabled = environment.isEnabled && !search.isHidden
      search.accessibilityIdentifier = search.isHidden ? nil : "sidebar-search-all"
      let title = String(localized: "Search all sessions", locale: environment.locale)
      if search.configuration?.title != title { search.configuration?.title = title }
      more.isHidden = page == nil
      more.isEnabled = environment.isEnabled && page?.isLoading == false
      more.accessibilityIdentifier = more.isHidden ? nil : "sidebar-load-more"
      more.accessibilityLabel = page?.accessibilityLabel
      more.accessibilityValue = page?.accessibilityValue
      let loading = page?.isLoading == true
      let label = loading ? String(localized: "Loading…", locale: environment.locale) : page?.title
      if searchChanged || more.configuration?.title != label
        || more.configuration?.showsActivityIndicator != loading
      {
        var config = more.configuration
        config?.title = label
        config?.showsActivityIndicator = loading
        more.configuration = config
        invalidateIntrinsicContentSize()
      }
      scheduleRead()
    }

    func willDisplay() {
      displaying = true
      scheduleRead()
    }

    func didEndDisplaying() {
      displaying = false
      paging.reset()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { paging.reset() } else { scheduleRead() }
    }

    // UIKit may configure this cell during prefetch or rebind it while a snapshot is being applied.
    private func scheduleRead() {
      guard displaying, window != nil else { return }
      paging.triggerAutoLoad(
        for: commands.nextPage,
        isReady: { [weak self] in self?.displaying == true && self?.window != nil },
        latest: { [weak self] in self?.commands.nextPage })
    }

    private func loadMore() {
      guard more.isEnabled else { return }
      paging.loadManually(commands.nextPage)
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      didEndDisplaying()
      commands = SidebarPagingCommands()
    }
  }

  final class MobileSidebarEmptyCell: UITableViewCell {
    private let placeholder = UIContentUnavailableView(configuration: .empty())
    private let message = UILabel()
    private let clear = TouchPrimaryActionButton(configuration: .plain())
    private var clearFilter: (@MainActor (SessionFilter?) -> Void)?
    private var displayed: SidebarEmptyState.Content?
    private var locale: Locale?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      installFooter([placeholder, message, clear], spacing: Theme.Spacing.small)
      message.font = .preferredFont(forTextStyle: .callout)
      message.adjustsFontForContentSizeCategory = true
      message.numberOfLines = 0
      message.textColor = .secondaryLabel
      clear.contentHorizontalAlignment = .leading
      clear.configuration?.contentInsets = .zero
      clear.configuration?.titleLineBreakMode = .byWordWrapping
      clear.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer
      {
        var attributes = $0
        attributes.font = .preferredFont(forTextStyle: .callout)
        return attributes
      }
      clear.addAction(
        UIAction { [weak self] _ in
          guard let self, clear.isEnabled else { return }
          clearFilter?(nil)
        }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ empty: SidebarEmptyState.Content,
      setQuickFilter: (@MainActor (SessionFilter?) -> Void)?,
      environment: NativeViewContext
    ) {
      updateFooter(environment)
      let offered = clearFilter != nil
      clearFilter = if case .filteredOut = empty { setQuickFilter } else { nil }
      clear.isEnabled = environment.isEnabled && clearFilter != nil
      guard displayed != empty || locale != environment.locale || offered != (clearFilter != nil)
      else { return }
      displayed = empty
      locale = environment.locale
      var configuration: UIContentUnavailableConfiguration?
      message.text = nil
      switch empty {
      case .loading:
        configuration = .loading()
        configuration?.text = String(localized: "Loading sessions…", locale: environment.locale)
      case .noMatches(let query):
        configuration = .search()
        configuration?.text = String(
          localized: "No Results for “\(query)”", locale: environment.locale)
      case .empty(let title):
        configuration = .empty()
        configuration?.text = title
        configuration?.image = UIImage(systemName: "bubble.left.and.bubble.right")
      case .filteredOut(let title):
        message.text = title
        clear.configuration?.title = String(
          localized: "Show All Sessions", locale: environment.locale)
      case .nothing: break
      }
      placeholder.configuration = configuration ?? UIContentUnavailableConfiguration.empty()
      placeholder.isHidden = configuration == nil
      message.isHidden = message.text == nil
      clear.isHidden = clearFilter == nil
      clear.accessibilityIdentifier = clear.isHidden ? nil : "sidebar-clear-filter"
      invalidateIntrinsicContentSize()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      clearFilter = nil
      displayed = nil
    }
  }
#endif
