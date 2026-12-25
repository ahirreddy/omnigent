#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit
  final class MobileStringDragDrop: NSObject, UIDragInteractionDelegate, UIDropInteractionDelegate {
    var dragProvider: (() -> NSItemProvider?)?
    var canDrop: (() -> Bool)?
    var highlight: ((Bool) -> Void)?
    var prepareDrop: (() -> ((SidebarDragItem, CGPoint) -> Void)?)?
    func configure(
      on view: UIView, drag: Bool = false, drop: Bool = true,
      dragProvider: (() -> NSItemProvider?)? = nil, canDrop: (() -> Bool)? = nil,
      highlight: ((Bool) -> Void)? = nil,
      prepareDrop: (() -> ((SidebarDragItem, CGPoint) -> Void)?)? = nil
    ) {
      (self.dragProvider, self.canDrop, self.highlight, self.prepareDrop) = (
        dragProvider, canDrop, highlight, prepareDrop
      )
      if drag { view.addInteraction(UIDragInteraction(delegate: self)) }
      if drop { view.addInteraction(UIDropInteraction(delegate: self)) }
    }
    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] { dragProvider?().map { [UIDragItem(itemProvider: $0)] } ?? [] }
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    { canDrop?() == true && session.canLoadObjects(ofClass: String.self) }
    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      let allowed = canDrop?() == true
      highlight?(allowed)
      return UIDropProposal(operation: allowed ? .copy : .cancel)
    }
    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { highlight?(false) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession)
    { highlight?(false) }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      highlight?(false)
      guard canDrop?() == true, let host = interaction.view, let deliver = prepareDrop?() else {
        return
      }
      let location = session.location(in: host)
      _ = session.loadObjects(ofClass: String.self) { objects in
        if let payload = objects.first, let item = SidebarDragItem(payload: payload) {
          deliver(item, location)
        }
      }
    }
  }
  struct MobileSidebarHome: NativeControlConfiguration {
    typealias Control = MobileSidebarHomeController
    typealias Coordinator = Void
    let sidebar: SidebarView
    @NativeValue var section: PhoneSidebarSection
    func makeControl(context: Context) -> MobileSidebarHomeController { .init(style: .plain) }
    func refresh(_ controller: MobileSidebarHomeController, context: Context) {
      controller.show(self, environment: context.environment)
    }
  }
  class MobileSessionTableController: UITableViewController {
    private var currentCells: Set<ObjectIdentifier> = []
    func beginCellUpdates() { currentCells.removeAll(keepingCapacity: true) }
    func didConfigure(_ cell: UITableViewCell) { currentCells.insert(ObjectIdentifier(cell)) }
    func refresh(_ cell: UITableViewCell, at path: IndexPath) {}
    func refreshVisibleCells() {
      for cell in tableView.visibleCells where !currentCells.contains(ObjectIdentifier(cell)) {
        if let path = tableView.indexPath(for: cell) { refresh(cell, at: path) }
      }
    }
    func registerProjectCells() {
      for (cellClass, id): (AnyClass, String) in [
        (MobileProjectHeaderCell.self, "folder"), (MobileProjectMoreCell.self, "more"),
        (MobileSidebarHomeController.Cell.self, "note"),
      ] { tableView.register(cellClass, forCellReuseIdentifier: id) }
    }
    func bindOpen<Item: Equatable>(
      _ cell: UITableViewCell, key: Item, lookup: @escaping @MainActor (IndexPath) -> Item?,
      open: @escaping @MainActor (UITableViewCell, Item) -> Bool
    ) {
      (cell as? MobileSidebarHomeController.Cell)?.open = { [weak self, weak cell] in
        guard let self, let cell, let path = tableView.indexPath(for: cell), lookup(path) == key
        else { return false }
        return open(cell, key)
      }
    }
    func defaultContextMenu(at path: IndexPath) -> UIContextMenuConfiguration? {
      let cell = tableView.cellForRow(at: path)
      return (cell as? MobileProjectHeaderCell)?.menuConfiguration()
        ?? (cell as? MobileRecentSessionCell)?.menuConfiguration()
    }
    func applySnapshot<Section: Hashable & Sendable, Item: Hashable & Sendable>(
      to source: UITableViewDiffableDataSource<Section, Item>, sections: [(Section, [Item])]
    ) {
      var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
      for (section, items) in sections {
        snapshot.appendSections([section])
        snapshot.appendItems(items, toSection: section)
      }
      source.apply(snapshot, animatingDifferences: false)
    }
    override func tableView(
      _ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath
    ) { if !currentCells.contains(ObjectIdentifier(cell)) { refresh(cell, at: indexPath) } }
    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobileRecentSessionCell.self, forCellReuseIdentifier: "sidebar-recent")
      (
        tableView.selfSizingInvalidation, tableView.backgroundColor, tableView.separatorStyle,
        tableView.keyboardDismissMode, tableView.rowHeight, tableView.estimatedRowHeight,
        tableView.sectionHeaderTopPadding, tableView.selectionFollowsFocus
      ) = (
        .enabledIncludingConstraints, .clear, .none, .interactive, UITableView.automaticDimension,
        48, 0, false
      )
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
    private var content:
      (home: MobileSidebarHome, environment: NativeViewContext, recent: [String: SessionSummary])?
    private var home: MobileSidebarHome? { content?.home }
    private var (sections, routes): ([[Row]], [String: SidebarNavigationItem]) = ([], [:])
    private lazy var source = UITableViewDiffableDataSource<Group, Row>(tableView: tableView) {
      [weak self] table, path, row in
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
      content = (home, environment, recent)
      let items = SidebarNavigationItem.rows(
        state, gadgets: home.sidebar.gadgets, filters: home.sidebar.actions.setQuickFilter != nil)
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
        applySnapshot(to: source, sections: Array(zip(groups, next)))
      }
      refreshVisibleCells()
    }
    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      if let cell = cell as? Cell, let row = source.itemIdentifier(for: path) {
        configure(cell, for: row)
      }
    }
    private func configure(_ cell: Cell, for row: Row) {
      didConfigure(cell)
      guard let content else { return }
      let sidebar = content.home.sidebar
      cell.begin(row)
      (cell.accessoryType, cell.selectionStyle) = (
        row == .projects ? .disclosureIndicator : .none, .none
      )
      var selected = false
      switch row {
      case .projects:
        cell.nativeLabel(
          title: String(localized: "Projects"), symbol: "folder", id: "phone-sidebar-projects")
      case .allSessions:
        cell.nativeLabel(
          title: String(localized: "View all sessions"), symbol: nil,
          id: "phone-sidebar-all-sessions")
      case .session(let id):
        guard let session = content.recent[id], let recent = cell as? MobileRecentSessionCell else {
          return
        }
        selected = sidebar.rowIsSelected(session)
        var environment = content.environment
        environment.isPhoneRecentSession = true
        recent.show(
          sidebar.tableSession(
            session, place: SidebarRowPlace(family: .standalone, target: nil, detail: nil)),
          environment: environment)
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
      case .navigation(let key): return routes[key]?.open(in: home.sidebar) ?? false
      }
      return true
    }
    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      if let menu = defaultContextMenu(at: indexPath) { return menu }
      guard case .navigation(let key) = source.itemIdentifier(for: indexPath), let home else {
        return nil
      }
      return routes[key]?.menuConfiguration(in: home.sidebar)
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
      (
        label.text, label.textProperties.font, label.textProperties.color,
        label.directionalLayoutMargins.leading
      ) = (
        title, .preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection),
        PhoneSidebarStyle.caption, 28
      )
      (header.contentConfiguration, header.backgroundConfiguration, header.accessibilityTraits) = (
        label, .clear(), .header
      )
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
    class Cell: UITableViewCell {
      private let observation = SidebarCellObservation()
      private var (identity, navigation): (Row?, SidebarNavigationItem?) = (nil, nil)
      private var lastBadge: String?
      var open: (() -> Bool)?
      func begin(_ row: Row) {
        observation.cancel()
        guard identity != row else { return }
        (identity, navigation, lastBadge, accessoryView, accessibilityValue, accessibilityHint) = (
          row, nil, nil, nil, nil, nil
        )
        accessibilityTraits.remove(.staticText)
      }
      override func prepareForReuse() {
        super.prepareForReuse()
        observation.cancel()
        (identity, open) = (nil, nil)
      }
      override func accessibilityActivate() -> Bool { open?() ?? super.accessibilityActivate() }
      func showPagesFailure(_ failure: String, retry: (@MainActor () -> Void)?) {
        var label = UIListContentConfiguration.cell()
        (
          label.image, label.imageProperties.tintColor, label.text, label.textProperties.color,
          label.textProperties.font, label.textProperties.numberOfLines,
          label.directionalLayoutMargins
        ) = (
          UIImage(systemName: "exclamationmark.circle"), .secondaryLabel,
          SidebarNavigationItem.pagesFailureText, .secondaryLabel,
          .preferredFont(forTextStyle: .caption1), 0,
          .init(top: 8, leading: 28, bottom: 8, trailing: 12)
        )
        if contentConfiguration as? UIListContentConfiguration != label {
          contentConfiguration = label
        }
        (accessibilityIdentifier, accessibilityHint, accessibilityTraits) = (
          "sidebar-pages-failure", failure, retry == nil ? .staticText : .button
        )
        guard retry != nil else {
          accessoryView = nil
          return
        }
        guard accessoryView == nil else { return }
        let button = UIButton(
          configuration: .plain(),
          primaryAction: UIAction(title: String(localized: "Retry")) { [weak self] action in
            if let self, let button = action.sender as? UIButton, accessoryView === button {
              _ = open?()
            }
          })
        button.accessibilityIdentifier = "sidebar-pages-retry"
        button.sizeToFit()
        accessoryView = button
      }
      func markSelected(_ selected: Bool, environment: NativeViewContext) {
        var fill = UIBackgroundConfiguration.clear()
        if selected {
          (fill.cornerRadius, fill.backgroundInsets, fill.backgroundColor) = (
            Theme.Radius.large, .init(top: 1, leading: 20, bottom: 1, trailing: 20),
            UIColor.label.withAlphaComponent(environment.colorScheme == .dark ? 0.16 : 0.05)
          )
          if environment.colorSchemeContrast == .increased {
            (fill.strokeColor, fill.strokeWidth) = (ThemeColor.border.resolve(in: environment), 1)
          }
        }
        if backgroundConfiguration != fill { backgroundConfiguration = fill }
        configureAccessibility(selected: selected)
      }
      func showNavigation(_ model: SidebarNavigationSource, environment: NativeViewContext) {
        let label = model.label
        let isFilter = if case .filter = model.item { true } else { false }
        let badge =
          model.liveBadge != nil && navigation == model.item ? lastBadge : model.snapshotBadge
        (lastBadge, navigation) = (badge, model.item)
        nativeLabel(
          title: label.title, symbol: label.symbol, id: label.identifier,
          badge: isFilter ? nil : badge, indent: model.item.indent,
          medium: model.item == .newSession || (isFilter && model.selected))
        accessibilityHint = model.hint
        if isFilter { showCount(badge, in: environment) }
        if let live = model.liveBadge {
          observation.observe(live) { [weak self] badge in
            guard let self, lastBadge != badge else { return }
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
        (
          badge.font, badge.text, badge.textAlignment, badge.isAccessibilityElement,
          badge.textColor, badge.backgroundColor
        ) = (
          .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold), value, .center,
          false,
          (navigation == .filter(.needsResponse) ? Theme.attention : Theme.secondary).resolve(
            in: environment), ThemeColor.hover.resolve(in: environment)
        )
        badge.sizeToFit()
        badge.frame.size.width += 2 * Theme.Spacing.small
        badge.frame.size.height += 2 * Theme.Spacing.tiny
        (badge.layer.cornerRadius, badge.clipsToBounds) = (badge.bounds.height / 2, true)
        if accessoryView !== badge { accessoryView = badge }
        setNeedsLayout()
      }
      func nativeLabel(
        title: String, symbol: String?, id: String, badge: String? = nil, indent: CGFloat = 0,
        medium: Bool = false
      ) {
        var label = UIListContentConfiguration.valueCell()
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        (
          label.text, label.secondaryText, label.image, label.imageProperties.tintColor,
          label.imageProperties.reservedLayoutSize, label.imageToTextPadding,
          label.textProperties.color, label.textProperties.font, label.directionalLayoutMargins
        ) = (
          title, badge, symbol.flatMap { UIImage(systemName: $0) }, PhoneSidebarStyle.ink,
          CGSize(width: symbol == nil ? 0 : 24, height: 0), 16, PhoneSidebarStyle.ink,
          medium ? .systemFont(ofSize: font.pointSize, weight: .medium) : font,
          .init(top: 12, leading: 28 + indent, bottom: 12, trailing: 28)
        )
        if contentConfiguration as? UIListContentConfiguration != label {
          contentConfiguration = label
        }
        accessibilityIdentifier = id
        accessibilityTraits.insert(.button)
      }
    }
  }
  extension SidebarNavigationItem {
    func configure(
      _ cell: MobileSidebarHomeController.Cell, in sidebar: SidebarView,
      environment: NativeViewContext
    ) {
      if self == .pagesFailure, let failure = sidebar.state.pagesFailure {
        cell.showPagesFailure(failure, retry: sidebar.actions.retryPages)
      } else if let model = SidebarNavigationSource(
        self, state: sidebar.state, selection: sidebar.selection, actions: sidebar.actions,
        gadgets: sidebar.gadgets)
      {
        cell.showNavigation(model, environment: environment)
      }
    }
    func open(in sidebar: SidebarView) -> Bool {
      if self == .pagesFailure {
        guard let retry = sidebar.actions.retryPages else { return false }
        retry()
      } else if let destination {
        sidebar.select(destination)
      } else if let toggle = SidebarNavigationSource(
        self, state: sidebar.state, selection: sidebar.selection, actions: sidebar.actions,
        gadgets: sidebar.gadgets)?.toggle
      {
        toggle()
      } else {
        return false
      }
      return true
    }
    func menuConfiguration(in sidebar: SidebarView) -> UIContextMenuConfiguration? {
      if self == .gadgets, let gadgets = sidebar.gadgets {
        return .menu {
          UIMenu(
            title: gadgets.snapshot.failure ?? "",
            children: [
              UIAction(
                title: SidebarGadgets.refreshTitle, image: UIImage(systemName: "arrow.clockwise")
              ) { _ in gadgets.action.refresh() }
            ])
        }
      }
      guard case .grid(let grid) = self, let remove = grid.deleteAction(in: sidebar.actions) else {
        return nil
      }
      return .menu {
        UIMenu(children: [
          UIAction(
            title: SidebarGrid.deleteTitle, image: UIImage(systemName: "trash"),
            attributes: .destructive
          ) { _ in remove() }
        ])
      }
    }
    var homeKey: String { labelInfo?.identifier ?? "sidebar-pages-failure" }
  }
  extension UIButton.Configuration {
    mutating func setFont(_ font: UIFont) {
      titleTextAttributesTransformer = .init {
        var attrs = $0
        attrs.font = font
        return attrs
      }
    }
  }
  extension UIView {
    func applyDirection(_ environment: NativeViewContext) {
      let direction: UISemanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      if semanticContentAttribute != direction { semanticContentAttribute = direction }
    }
  }
  extension UIContextMenuConfiguration {
    static func menu(_ build: @escaping @MainActor () -> UIMenu?) -> UIContextMenuConfiguration {
      UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in build() }
    }
  }
  extension UIMenu {
    static func deferred(_ children: @escaping @MainActor () -> [UIMenuElement]) -> UIMenu {
      UIMenu(children: [UIDeferredMenuElement.uncached { $0(children()) }])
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
    func showProjectBox(_ part: SidebarBoxPart, selected: Bool) {
      var fill = UIBackgroundConfiguration.clear()
      fill.backgroundInsets = .init(
        top: part.opens ? SidebarBoxMetrics.gap : 0, leading: 12,
        bottom: part.closes ? SidebarBoxMetrics.gap : 0, trailing: 12)
      let box = backgroundConfiguration?.customView ?? UIView()
      box.backgroundColor = selected ? .tertiarySystemFill : .quaternarySystemFill
      var corners: CACornerMask = []
      if part.opens { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
      if part.closes { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
      (
        box.layer.cornerRadius, box.layer.cornerCurve, box.layer.maskedCorners, fill.customView,
        fill.edgesAddingLayoutMarginsToBackgroundInsets
      ) = (SidebarBoxMetrics.radius, .continuous, corners, box, [])
      if backgroundConfiguration != fill { backgroundConfiguration = fill }
      configureAccessibility(selected: selected)
    }
    func showProjectNote(title: String?, composing: String? = nil) {
      var note = UIListContentConfiguration.cell()
      note.text = title
      note.directionalLayoutMargins = .init(
        top: 12, leading: 28 + SessionFamilyMetrics.folderNoteIndent, bottom: 12, trailing: 28)
      if let composing {
        note.image = UIImage(systemName: "plus.bubble")
        note.textProperties.font = .italicSystemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize)
        (accessibilityIdentifier, accessibilityTraits) = (
          "sidebar-project-new-session-\(composing)", .button
        )
      } else {
        (accessibilityIdentifier, note.textProperties.color, accessibilityTraits) = (
          nil, .secondaryLabel, .staticText
        )
      }
      if let title {
        (accessoryView, accessibilityLabel) = (nil, title)
      } else {
        let spinner =
          (accessoryView as? UIActivityIndicatorView) ?? UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        (accessoryView, accessibilityLabel) = (spinner, String(localized: "Loading sessions"))
      }
      if contentConfiguration as? UIListContentConfiguration != note { contentConfiguration = note }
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
  final class MobileSidebarPagingCell: UITableViewCell {
    private let pagingView = SidebarPagingView(frame: .zero)
    private var displaying = false
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      (isAccessibilityElement, selectionStyle, backgroundConfiguration) = (false, .none, .clear())
      pinToContentView(pagingView, leading: 0, trailing: 0)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ commands: SidebarPagingCommands, environment: NativeViewContext) {
      updateFooter(environment)
      if pagingView.show(commands, environment: environment) { invalidateIntrinsicContentSize() }
      scheduleRead()
    }
    func willDisplay() {
      displaying = true
      scheduleRead()
    }
    func didEndDisplaying() {
      displaying = false
      pagingView.reset()
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil { pagingView.reset() } else { scheduleRead() }
    }
    private func scheduleRead() {
      guard displaying, window != nil else { return }
      pagingView.triggerAutoLoad { [weak self] in self?.displaying == true && self?.window != nil }
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      displaying = false
      pagingView.reset(clearState: true)
    }
  }
  final class MobileSidebarEmptyCell: UITableViewCell {
    private let placeholder = UIContentUnavailableView(configuration: .empty())
    private let (message, clear) = (UILabel(), TouchPrimaryActionButton(configuration: .plain()))
    private var clearFilter: (@MainActor (SessionFilter?) -> Void)?
    private var (displayed, locale): (SidebarEmptyState.Content?, Locale?) = (nil, nil)
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      (
        isAccessibilityElement, selectionStyle, backgroundConfiguration, message.font,
        message.adjustsFontForContentSizeCategory, message.numberOfLines, message.textColor,
        clear.isPointerInteractionEnabled, clear.contentHorizontalAlignment
      ) = (
        false, .none, .clear(), .preferredFont(forTextStyle: .callout), true, 0, .secondaryLabel,
        true, .leading
      )
      clear.titleLabel?.adjustsFontForContentSizeCategory = true
      clear.configuration?.contentInsets = .zero
      clear.configuration?.titleLineBreakMode = .byWordWrapping
      clear.configuration?.setFont(.preferredFont(forTextStyle: .callout))
      let target = clear.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
      (target.priority, target.isActive) = (.defaultHigh, true)
      clear.addAction(
        UIAction { [weak self] _ in if let self, clear.isEnabled { clearFilter?(nil) } },
        for: .primaryActionTriggered)
      let stack = UIStackView(arrangedSubviews: [placeholder, message, clear])
      (stack.axis, stack.spacing, stack.translatesAutoresizingMaskIntoConstraints) = (
        .vertical, Theme.Spacing.small, false
      )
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
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(
      _ empty: SidebarEmptyState.Content, setQuickFilter: (@MainActor (SessionFilter?) -> Void)?,
      environment: NativeViewContext
    ) {
      updateFooter(environment)
      let offered = clearFilter != nil
      clearFilter = if case .filteredOut = empty { setQuickFilter } else { nil }
      clear.isEnabled = environment.isEnabled && clearFilter != nil
      guard displayed != empty || locale != environment.locale || offered != (clearFilter != nil)
      else { return }
      (displayed, locale, message.text) = (empty, environment.locale, nil)
      var config: UIContentUnavailableConfiguration?
      switch empty {
      case .loading:
        config = .loading()
        config?.text = String(localized: "Loading sessions…", locale: environment.locale)
      case .noMatches(let query):
        config = .search()
        config?.text = String(localized: "No Results for “\(query)”", locale: environment.locale)
      case .empty(let title):
        config = .empty()
        config?.text = title
        config?.image = UIImage(systemName: "bubble.left.and.bubble.right")
      case .filteredOut(let title):
        message.text = title
        clear.configuration?.title = String(
          localized: "Show All Sessions", locale: environment.locale)
      case .nothing: break
      }
      placeholder.configuration = config ?? .empty()
      (placeholder.isHidden, message.isHidden, clear.isHidden) = (
        config == nil, message.text == nil, clearFilter == nil
      )
      clear.accessibilityIdentifier = clear.isHidden ? nil : "sidebar-clear-filter"
      invalidateIntrinsicContentSize()
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      (clearFilter, displayed) = (nil, nil)
    }
  }
#endif
