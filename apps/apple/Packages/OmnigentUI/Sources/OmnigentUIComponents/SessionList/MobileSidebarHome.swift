#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit
  final class MobileStringDragDrop: NSObject, UIDragInteractionDelegate, UIDropInteractionDelegate {
    private var dragProvider: (() -> NSItemProvider?)?
    private var canDrop: (() -> Bool)?
    private var highlight: ((Bool) -> Void)?
    private var prepareDrop: (() -> ((SidebarDragItem, CGPoint) -> Void)?)?
    func configure(
      on view: UIView, drag: Bool = false, drop: Bool = true,
      dragProvider: (() -> NSItemProvider?)? = nil, canDrop: (() -> Bool)? = nil,
      highlight: ((Bool) -> Void)? = nil,
      prepareDrop: (() -> ((SidebarDragItem, CGPoint) -> Void)?)? = nil
    ) {
      (self.dragProvider, self.canDrop) = (dragProvider, canDrop)
      (self.highlight, self.prepareDrop) = (highlight, prepareDrop)
      if drag { view.addInteraction(UIDragInteraction(delegate: self)) }
      if drop { view.addInteraction(UIDropInteraction(delegate: self)) }
    }
    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] { dragProvider?().map { [UIDragItem(itemProvider: $0)] } ?? [] }
    func dropInteraction(
      _ interaction: UIDropInteraction, canHandle session: any UIDropSession
    ) -> Bool { canDrop?() == true && session.canLoadObjects(ofClass: String.self) }
    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      let ok = canDrop?() == true
      highlight?(ok)
      return UIDropProposal(operation: ok ? .copy : .cancel)
    }
    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { highlight?(false) }
    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession
    ) { highlight?(false) }
    func dropInteraction(
      _ interaction: UIDropInteraction, performDrop session: any UIDropSession
    ) {
      highlight?(false)
      guard canDrop?() == true, let host = interaction.view, let deliver = prepareDrop?() else {
        return
      }
      let loc = session.location(in: host)
      _ = session.loadObjects(ofClass: String.self) { objs in
        if let raw = objs.first, let item = SidebarDragItem(payload: raw) { deliver(item, loc) }
      }
    }
  }
  struct MobileSidebarHome: NativeControlConfiguration {
    typealias Control = MobileSidebarHomeController
    typealias Coordinator = Void
    let sidebar: SidebarView
    @NativeValue var section: PhoneSidebarSection
    func makeControl(context: Context) -> MobileSidebarHomeController { .init(style: .plain) }
    func refresh(_ ctrl: MobileSidebarHomeController, context: Context) {
      ctrl.show(self, env: context.environment)
    }
  }
  class MobileSessionTableController: UITableViewController {
    private var currentCells: Set<ObjectIdentifier> = []
    func didConfigure(_ cell: UITableViewCell) { currentCells.insert(ObjectIdentifier(cell)) }
    func refresh(_ cell: UITableViewCell, at path: IndexPath) {}
    func openRow(at path: IndexPath) {}
    func updateTable(_ body: () -> Void) {
      loadViewIfNeeded()
      currentCells.removeAll(keepingCapacity: true)
      body()
      for cell in tableView.visibleCells where !currentCells.contains(ObjectIdentifier(cell)) {
        if let path = tableView.indexPath(for: cell) { refresh(cell, at: path) }
      }
    }
    func makeDataSource<Section: Hashable & Sendable, Item: Hashable & Sendable>(
      reuse: @escaping @MainActor (Item) -> String,
      configure: @escaping @MainActor (UITableViewCell, Item) -> Void
    ) -> UITableViewDiffableDataSource<Section, Item> {
      .init(tableView: tableView) { table, path, item in
        let cell = table.dequeueReusableCell(withIdentifier: reuse(item), for: path)
        configure(cell, item)
        return cell
      }
    }
    func registerCells(_ pairs: [(AnyClass, String)]) {
      for (cls, id) in pairs { tableView.register(cls, forCellReuseIdentifier: id) }
    }
    func registerProjectCells() {
      registerCells([
        (MobileProjectHeaderCell.self, "folder"), (MobileProjectMoreCell.self, "more"),
        (MobileSidebarHomeController.Cell.self, "note"),
      ])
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
    func applySnapshot<Section: Hashable & Sendable, Item: Hashable & Sendable>(
      to source: UITableViewDiffableDataSource<Section, Item>, sections: [(Section, [Item])]
    ) {
      var snap = NSDiffableDataSourceSnapshot<Section, Item>()
      for (sec, items) in sections {
        snap.appendSections([sec])
        snap.appendItems(items, toSection: sec)
      }
      source.apply(snap, animatingDifferences: false)
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: false)
      openRow(at: path)
    }
    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      let cell = tableView.cellForRow(at: path)
      return (cell as? MobileProjectHeaderCell)?.menuConfiguration()
        ?? (cell as? MobileRecentSessionCell)?.menuConfiguration()
    }
    override func tableView(
      _ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath
    ) { if !currentCells.contains(ObjectIdentifier(cell)) { refresh(cell, at: indexPath) } }
    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobileRecentSessionCell.self, forCellReuseIdentifier: "sidebar-recent")
      tableView.selfSizingInvalidation = .enabledIncludingConstraints
      (tableView.backgroundColor, tableView.separatorStyle) = (.clear, .none)
      (tableView.keyboardDismissMode, tableView.selectionFollowsFocus) = (.interactive, false)
      (tableView.rowHeight, tableView.estimatedRowHeight) = (UITableView.automaticDimension, 48)
      tableView.sectionHeaderTopPadding = 0
    }
    override func tableView(
      _ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? { swipeActions(at: indexPath, leading: true) }
    override func tableView(
      _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? { swipeActions(at: indexPath, leading: false) }
    private func swipeActions(at path: IndexPath, leading: Bool) -> UISwipeActionsConfiguration? {
      (tableView.cellForRow(at: path) as? MobileRecentSessionCell)?.swipeActions(leading: leading)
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
      (home: MobileSidebarHome, env: NativeViewContext, recent: [String: SessionSummary])?
    private var home: MobileSidebarHome? { content?.home }
    private var (sections, routes) = ([[Row]](), [String: SidebarNavigationItem]())
    private lazy var source: UITableViewDiffableDataSource<Group, Row> = makeDataSource(
      reuse: { if case .session = $0 { "sidebar-recent" } else { "sidebar-home-row" } },
      configure: { [weak self] cell, row in
        if let cell = cell as? Cell { self?.configure(cell, for: row) }
      })
    override func viewDidLoad() {
      super.viewDidLoad()
      registerCells([(Cell.self, "sidebar-home-row")])
      tableView.accessibilityIdentifier = "phone-sidebar-home"
    }
    func show(_ home: MobileSidebarHome, env: NativeViewContext) {
      updateTable {
        let (state, recents) = (home.sidebar.state, SidebarSections.recents(home.sidebar.state))
        content = (home, env, recents.keyed(by: \.id))
        let items = SidebarNavigationItem.rows(
          state, gadgets: home.sidebar.gadgets, filters: home.sidebar.actions.setQuickFilter != nil)
        let grids = state.grids.map(SidebarNavigationItem.grid)
        var groups: [Group] = [.top, .recents, .tools] + (grids.isEmpty ? [] : [.grids])
        var next: [[Row]] =
          [
            [.navigation("sidebar-new-session"), .projects],
            recents.map { .session($0.id) } + [.allSessions],
            items.filter { $0 != .newSession }.map { .navigation($0.homeKey) },
          ] + (grids.isEmpty ? [] : [grids.map { .navigation($0.homeKey) }])
        routes = (items + grids).keyed(by: \.homeKey)
        var seen: Set<Row> = []
        next = next.map { $0.filter { seen.insert($0).inserted } }
        if sections != next {
          sections = next
          applySnapshot(to: source, sections: Array(zip(groups, next)))
        }
      }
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
      cell.accessoryType = row == .projects ? .disclosureIndicator : .none
      cell.selectionStyle = .none
      var selected = false
      switch row {
      case .projects:
        cell.nativeLabel(title: sloc("Projects"), symbol: "folder", id: "phone-sidebar-projects")
      case .allSessions:
        cell.nativeLabel(
          title: sloc("View all sessions"), symbol: nil, id: "phone-sidebar-all-sessions")
      case .session(let id):
        guard let sess = content.recent[id], let rec = cell as? MobileRecentSessionCell else {
          return
        }
        selected = sidebar.rowIsSelected(sess)
        var env = content.env
        env.isPhoneRecentSession = true
        let place = SidebarRowPlace(family: .standalone, target: nil, detail: nil)
        rec.show(sidebar.tableSession(sess, place: place), env: env)
      case .navigation(let key):
        guard let item = routes[key] else { return }
        selected = item.isSelected(in: sidebar.state, selection: sidebar.selection)
        item.configure(cell, in: sidebar, env: content.env)
      }
      cell.open = { [weak self] in self?.open(row) ?? false }
      cell.markSelected(selected, env: content.env)
    }
    override func openRow(at path: IndexPath) {
      if let row = source.itemIdentifier(for: path) { _ = open(row) }
    }
    private func open(_ row: Row) -> Bool {
      guard let home, content?.env.isEnabled == true else { return false }
      switch row {
      case .projects: home.section = .projects
      case .allSessions: home.section = .allSessions
      case .session(let id):
        guard let sess = content?.recent[id] else { return false }
        home.sidebar.select(home.sidebar.state.destination(of: sess))
      case .navigation(let key): return routes[key]?.open(in: home.sidebar) ?? false
      }
      return true
    }
    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      if let menu = super.tableView(
        tableView, contextMenuConfigurationForRowAt: indexPath, point: point)
      {
        return menu
      }
      guard case .navigation(let key) = source.itemIdentifier(for: indexPath), let home else {
        return nil
      }
      return routes[key]?.menuConfiguration(in: home.sidebar)
    }
    override func tableView(
      _ tableView: UITableView, viewForHeaderInSection section: Int
    ) -> UIView? {
      guard
        let title =
          switch source.sectionIdentifier(for: section) {
          case .recents: sloc("Recents")
          case .grids: sloc("Grids")
          default: nil as String?
          }
      else { return nil }
      let header = UITableViewHeaderFooterView(reuseIdentifier: nil)
      var cfg = UIListContentConfiguration.header()
      cfg.text = title
      cfg.textProperties.font = .preferredFont(
        forTextStyle: .subheadline, compatibleWith: traitCollection)
      cfg.textProperties.color = PhoneSidebarStyle.caption
      cfg.directionalLayoutMargins.leading = 28
      (header.contentConfiguration, header.backgroundConfiguration, header.accessibilityTraits) = (
        cfg, .clear(), .header
      )
      return header
    }
    override func tableView(
      _ tableView: UITableView, heightForHeaderInSection section: Int
    ) -> CGFloat {
      switch source.sectionIdentifier(for: section) {
      case .recents, .grids: UITableView.automaticDimension
      default: .leastNormalMagnitude
      }
    }
    class Cell: UITableViewCell {
      private let observation = SidebarCellObservation()
      private var identity: Row?
      private var (navigation, lastBadge): (SidebarNavigationItem?, String?) = (nil, nil)
      var open: (() -> Bool)?
      func begin(_ row: Row) {
        observation.cancel()
        guard identity != row else { return }
        (identity, navigation, lastBadge) = (row, nil, nil)
        (accessoryView, accessibilityValue, accessibilityHint) = (nil, nil, nil)
        accessibilityTraits.remove(.staticText)
      }
      override func prepareForReuse() {
        super.prepareForReuse()
        observation.cancel()
        (identity, open) = (nil, nil)
      }
      override func accessibilityActivate() -> Bool { open?() ?? super.accessibilityActivate() }
      func showPagesFailure(_ failure: String, retry: (@MainActor () -> Void)?) {
        var cfg = UIListContentConfiguration.cell()
        cfg.image = .sym("exclamationmark.circle")
        cfg.imageProperties.tintColor = .secondaryLabel
        cfg.text = SidebarNavigationItem.pagesFailureText
        cfg.textProperties.color = .secondaryLabel
        cfg.textProperties.font = .preferredFont(forTextStyle: .caption1)
        cfg.textProperties.numberOfLines = 0
        cfg.directionalLayoutMargins = .init(top: 8, leading: 28, bottom: 8, trailing: 12)
        applyContentConfig(cfg)
        accessibilityIdentifier = "sidebar-pages-failure"
        (accessibilityHint, accessibilityTraits) = (failure, retry == nil ? .staticText : .button)
        guard retry != nil else {
          accessoryView = nil
          return
        }
        guard accessoryView == nil else { return }
        let btn = UIButton(
          configuration: .plain(),
          primaryAction: UIAction(title: sloc("Retry")) { [weak self] act in
            if let self, let sender = act.sender as? UIButton, accessoryView === sender {
              _ = open?()
            }
          })
        btn.accessibilityIdentifier = "sidebar-pages-retry"
        btn.sizeToFit()
        accessoryView = btn
      }
      func markSelected(_ selected: Bool, env: NativeViewContext) {
        var fill = UIBackgroundConfiguration.clear()
        if selected {
          fill.cornerRadius = Theme.Radius.large
          fill.backgroundInsets = .init(top: 1, leading: 20, bottom: 1, trailing: 20)
          fill.backgroundColor = UIColor.label.withAlphaComponent(env.isDark ? 0.16 : 0.05)
          if env.colorSchemeContrast == .increased {
            (fill.strokeColor, fill.strokeWidth) = (env.tint(.border), 1)
          }
        }
        applyBackground(fill, selected: selected)
      }
      func showNavigation(_ model: SidebarNavigationSource, env: NativeViewContext) {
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
        if isFilter { showCount(badge, in: env) }
        guard let live = model.liveBadge else { return }
        observation.observe(live) { [weak self] val in
          guard let self, lastBadge != val else { return }
          lastBadge = val
          if isFilter {
            showCount(val, in: env)
          } else if var cfg = contentConfiguration as? UIListContentConfiguration,
            cfg.secondaryText != val
          {
            cfg.secondaryText = val
            contentConfiguration = cfg
          }
        }
      }
      private func showCount(_ value: String?, in env: NativeViewContext) {
        accessibilityValue = value
        guard let value else {
          accessoryView = nil
          return
        }
        let badge = accessoryView as? UILabel ?? UILabel()
        let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        badge.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold)
        (badge.text, badge.textAlignment, badge.isAccessibilityElement) = (value, .center, false)
        let tint = navigation == .filter(.needsResponse) ? Theme.attention : Theme.secondary
        (badge.textColor, badge.backgroundColor) = (env.tint(tint), env.tint(.hover))
        badge.sizeToFit()
        let padW = badge.frame.width + 2 * Space.small
        badge.frame.size = CGSize(width: padW, height: badge.frame.height + 2 * Space.tiny)
        (badge.layer.cornerRadius, badge.clipsToBounds) = (badge.bounds.height / 2, true)
        if accessoryView !== badge { accessoryView = badge }
        setNeedsLayout()
      }
      func nativeLabel(
        title: String, symbol: String?, id: String, badge: String? = nil, indent: CGFloat = 0,
        medium: Bool = false
      ) {
        var cfg = UIListContentConfiguration.valueCell()
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        (cfg.text, cfg.secondaryText, cfg.image) = (title, badge, symbol.flatMap(NativeImage.sym))
        (cfg.imageProperties.tintColor, cfg.imageToTextPadding) = (PhoneSidebarStyle.ink, 16)
        cfg.imageProperties.reservedLayoutSize = CGSize(width: symbol == nil ? 0 : 24, height: 0)
        cfg.textProperties.color = PhoneSidebarStyle.ink
        cfg.textProperties.font =
          medium ? .systemFont(ofSize: font.pointSize, weight: .medium) : font
        cfg.directionalLayoutMargins = .init(
          top: 12, leading: 28 + indent, bottom: 12, trailing: 28)
        applyContentConfig(cfg)
        accessibilityIdentifier = id
        accessibilityTraits.insert(.button)
      }
    }
  }
  extension SidebarNavigationItem {
    private func navSource(in sidebar: SidebarView) -> SidebarNavigationSource? {
      SidebarNavigationSource(
        self, state: sidebar.state, selection: sidebar.selection, actions: sidebar.actions,
        gadgets: sidebar.gadgets)
    }
    func configure(
      _ cell: MobileSidebarHomeController.Cell, in sidebar: SidebarView, env: NativeViewContext
    ) {
      if self == .pagesFailure, let failure = sidebar.state.pagesFailure {
        cell.showPagesFailure(failure, retry: sidebar.actions.retryPages)
      } else if let model = navSource(in: sidebar) {
        cell.showNavigation(model, env: env)
      }
    }
    func open(in sidebar: SidebarView) -> Bool {
      if self == .pagesFailure {
        guard let retry = sidebar.actions.retryPages else { return false }
        retry()
      } else if let destination {
        sidebar.select(destination)
      } else if let toggle = navSource(in: sidebar)?.toggle {
        toggle()
      } else {
        return false
      }
      return true
    }
    func menuConfiguration(in sidebar: SidebarView) -> UIContextMenuConfiguration? {
      if self == .gadgets, let gadgets = sidebar.gadgets {
        let act = UIAction(title: SidebarGadgets.refreshTitle, image: .sym("arrow.clockwise")) {
          _ in
          gadgets.action.refresh()
        }
        return .menu { UIMenu(title: gadgets.snapshot.failure ?? "", children: [act]) }
      }
      guard case .grid(let grid) = self, let del = grid.deleteAction(in: sidebar.actions) else {
        return nil
      }
      let act = UIAction(
        title: SidebarGrid.deleteTitle, image: .sym("trash"), attributes: .destructive
      ) { _ in del() }
      return .menu { UIMenu(children: [act]) }
    }
    var homeKey: String { labelInfo?.identifier ?? "sidebar-pages-failure" }
  }
  extension UIControl {
    func onTap(_ run: @escaping @MainActor () -> Void) {
      addAction(UIAction { _ in run() }, for: .primaryActionTriggered)
    }
  }
  extension NSItemProvider {
    static func sidebarString(_ payload: String) -> NSItemProvider {
      let prov = NSItemProvider()
      prov.register(payload)
      return prov
    }
  }
  extension UIButton.Configuration {
    mutating func setFont(_ font: UIFont) {
      titleTextAttributesTransformer = .init {
        var attrs = $0
        attrs.font = font
        return attrs
      }
    }
    static func sidebarPlain(
      title: String? = nil, image: UIImage? = nil, padding: CGFloat = 0,
      insets: NSDirectionalEdgeInsets? = nil, color: UIColor? = nil, font: UIFont? = nil,
      lineBreak: NSLineBreakMode? = nil
    ) -> Self {
      var cfg = Self.plain()
      (cfg.title, cfg.image, cfg.imagePadding) = (title, image, padding)
      if let insets { cfg.contentInsets = insets }
      if let color { cfg.baseForegroundColor = color }
      if let lineBreak { cfg.titleLineBreakMode = lineBreak }
      if let font { cfg.setFont(font) }
      return cfg
    }
  }
  extension UIView {
    func applyDirection(_ env: NativeViewContext) {
      let dir: UISemanticContentAttribute =
        env.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
      if semanticContentAttribute != dir { semanticContentAttribute = dir }
    }
    func applyTextScale(_ env: NativeViewContext) {
      applyDirection(env)
      let size = env.dynamicTypeSize.category
      if traitCollection.preferredContentSizeCategory != size {
        traitOverrides.preferredContentSizeCategory = size
      }
    }
    func pinSize(
      _ wide: CGFloat? = nil, _ tall: CGFloat? = nil, priority: UILayoutPriority = .required
    ) {
      var cons: [NSLayoutConstraint] = []
      if let wide {
        let con = widthAnchor.constraint(equalToConstant: wide)
        con.priority = priority
        cons.append(con)
      }
      if let tall { cons.append(heightAnchor.constraint(equalToConstant: tall)) }
      NSLayoutConstraint.activate(cons)
    }
  }
  extension UIContextMenuConfiguration {
    static func menu(_ build: @escaping @MainActor () -> UIMenu?) -> UIContextMenuConfiguration {
      .init(identifier: nil, previewProvider: nil) { _ in build() }
    }
  }
  extension UIMenu {
    static func deferred(_ children: @escaping @MainActor () -> [UIMenuElement]) -> UIMenu {
      UIMenu(children: [UIDeferredMenuElement.uncached { $0(children()) }])
    }
  }
  extension UITableViewCell {
    fileprivate func applyContentConfig(_ cfg: UIListContentConfiguration) {
      if contentConfiguration as? UIListContentConfiguration != cfg { contentConfiguration = cfg }
    }
    fileprivate func applyBackground(_ fill: UIBackgroundConfiguration, selected: Bool) {
      if backgroundConfiguration != fill { backgroundConfiguration = fill }
      configureAccessibility(selected: selected)
    }
    func pinToContentView(
      _ view: UIView, leading: CGFloat, trailing: CGFloat, top: CGFloat = 0, bottom: CGFloat = 0,
      minHeight: CGFloat? = nil
    ) {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
      var cons = [
        view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: leading),
        view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -trailing),
        view.topAnchor.constraint(equalTo: contentView.topAnchor, constant: top),
        view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -bottom),
      ]
      if let minHeight {
        cons.append(view.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight))
      }
      NSLayoutConstraint.activate(cons)
    }
    func showProjectBox(_ part: SidebarBoxPart, selected: Bool) {
      var fill = UIBackgroundConfiguration.clear()
      let top = part.opens ? SidebarBoxMetrics.gap : 0
      let bot = part.closes ? SidebarBoxMetrics.gap : 0
      fill.backgroundInsets = .init(top: top, leading: 12, bottom: bot, trailing: 12)
      let box = backgroundConfiguration?.customView ?? UIView()
      box.backgroundColor = selected ? .tertiarySystemFill : .quaternarySystemFill
      var corners: CACornerMask = []
      if part.opens { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
      if part.closes { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
      box.layer.cornerRadius = SidebarBoxMetrics.radius
      (box.layer.cornerCurve, box.layer.maskedCorners) = (.continuous, corners)
      (fill.customView, fill.edgesAddingLayoutMarginsToBackgroundInsets) = (box, [])
      applyBackground(fill, selected: selected)
    }
    func showProjectNote(title: String?, composing: String? = nil) {
      var note = UIListContentConfiguration.cell()
      note.text = title
      let lead = 28 + SessionFamilyMetrics.folderNoteIndent
      note.directionalLayoutMargins = .init(top: 12, leading: lead, bottom: 12, trailing: 28)
      if let composing {
        note.image = .sym("plus.bubble")
        note.textProperties.font = .italicSystemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize)
        accessibilityIdentifier = "sidebar-project-new-session-\(composing)"
        accessibilityTraits = .button
      } else {
        accessibilityIdentifier = nil
        (note.textProperties.color, accessibilityTraits) = (.secondaryLabel, .staticText)
      }
      if let title {
        (accessoryView, accessibilityLabel) = (nil, title)
      } else {
        let spin =
          (accessoryView as? UIActivityIndicatorView) ?? UIActivityIndicatorView(style: .medium)
        spin.startAnimating()
        (accessoryView, accessibilityLabel) = (spin, sloc("Loading sessions"))
      }
      applyContentConfig(note)
    }
    fileprivate func updateFooter(_ env: NativeViewContext) {
      applyTextScale(env)
      let color = env.tint(Theme.accent)
      if tintColor != color { tintColor = color }
    }
  }
  final class MobileSidebarPagingCell: UITableViewCell {
    private let pagingView = SidebarPagingView()
    private var displaying = false
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      (isAccessibilityElement, selectionStyle, backgroundConfiguration) = (false, .none, .clear())
      pinToContentView(pagingView, leading: 0, trailing: 0)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ commands: SidebarPagingCommands, env: NativeViewContext) {
      updateFooter(env)
      if pagingView.show(commands, env: env) { invalidateIntrinsicContentSize() }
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
      (isAccessibilityElement, selectionStyle, backgroundConfiguration) = (false, .none, .clear())
      let font = UIFont.preferredFont(forTextStyle: .callout)
      (message.font, message.adjustsFontForContentSizeCategory) = (font, true)
      (message.numberOfLines, message.textColor) = (0, .secondaryLabel)
      (clear.isPointerInteractionEnabled, clear.contentHorizontalAlignment) = (true, .leading)
      clear.titleLabel?.adjustsFontForContentSizeCategory = true
      clear.configuration = .sidebarPlain(insets: .zero, font: font, lineBreak: .byWordWrapping)
      let target = clear.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
      (target.priority, target.isActive) = (.defaultHigh, true)
      clear.onTap { [weak self] in if let self, clear.isEnabled { clearFilter?(nil) } }
      let stack = UIStackView(arrangedSubviews: [placeholder, message, clear])
      (stack.axis, stack.spacing) = (.vertical, Space.small)
      stack.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(stack)
      let (guide, pad) = (contentView.layoutMarginsGuide, Space.extraSmall)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: pad),
        stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -pad),
      ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(
      _ empty: SidebarEmptyState.Content, setQuickFilter: (@MainActor (SessionFilter?) -> Void)?,
      env: NativeViewContext
    ) {
      updateFooter(env)
      let offered = clearFilter != nil
      clearFilter = if case .filteredOut = empty { setQuickFilter } else { nil }
      clear.isEnabled = env.isEnabled && clearFilter != nil
      guard displayed != empty || locale != env.locale || offered != (clearFilter != nil) else {
        return
      }
      (displayed, locale, message.text) = (empty, env.locale, nil)
      var cfg: UIContentUnavailableConfiguration?
      switch empty {
      case .loading:
        cfg = .loading()
        cfg?.text = env.loc("Loading sessions…")
      case .noMatches(let query):
        cfg = .search()
        cfg?.text = env.loc("No Results for “\(query)”")
      case .empty(let title):
        cfg = .empty()
        (cfg?.text, cfg?.image) = (title, .sym("bubble.left.and.bubble.right"))
      case .filteredOut(let title):
        (message.text, clear.configuration?.title) = (title, env.loc("Show All Sessions"))
      case .nothing: break
      }
      (placeholder.configuration, placeholder.isHidden) = (cfg ?? .empty(), cfg == nil)
      (message.isHidden, clear.isHidden) = (message.text == nil, clearFilter == nil)
      clear.accessibilityIdentifier = clear.isHidden ? nil : "sidebar-clear-filter"
      invalidateIntrinsicContentSize()
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      (clearFilter, displayed) = (nil, nil)
    }
  }
#endif
