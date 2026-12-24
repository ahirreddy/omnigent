#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  /// The full directory is shared by the phone's All Sessions page and the tablet sidebar.
  struct MobileAllSessions: NativeControlConfiguration {
    nonisolated enum Group: Hashable, Sendable {
      case navigation, gridsHeading, grids
      case heading(String)
      case members(String)
      case footer
    }

    nonisolated enum Row: Hashable, Sendable {
      case navigation(String)
      case gridsHeading
      case heading(String)
      case project(MobileProjectDirectory.Key)
      case session(section: String, id: String)
      case noProjects, paging, empty

      var reuseID: String {
        switch self {
        case .navigation: "navigation"
        case .gridsHeading, .heading: "heading"
        case .project(let key): key.reuseID
        case .session: "sidebar-recent"
        case .noProjects: "no-projects"
        case .paging: "paging"
        case .empty: "empty"
        }
      }
    }

    nonisolated struct Block: Equatable {
      let group: Group
      let rows: [Row]
    }

    let sidebar: SidebarView
    let paging: SidebarPagingCommands
    let empty: SidebarEmptyState.Content
    private(set) var blocks: [Block] = []
    private(set) var routes: [String: SidebarNavigationItem] = [:]
    private(set) var projects: MobileProjectDirectory?
    private(set) var headings: [String: SidebarSections.Section] = [:]
    private var families: [String: SidebarFamilyLayout] = [:]
    private var positions: [Row: Int] = [:]

    init(sidebar: SidebarView, behavior: SidebarBehavior, layouts: SidebarSectionLayouts) {
      self.sidebar = sidebar
      let state = sidebar.state
      let groups = layouts.groups.snapshot(state, behavior: behavior)
      layouts.update(state, setCollapsed: sidebar.actions.setFamilyCollapsed)
      paging = sidebar.pagingControls(groups.sections).commands(palette: sidebar.openCommandPalette)
      empty = SidebarEmptyState.content(state: state, searchText: sidebar.searchText)
      appendRoutes(
        SidebarNavigationItem.rows(
          state, gadgets: sidebar.gadgets, filters: sidebar.actions.setQuickFilter != nil),
        to: .navigation)
      if !state.grids.isEmpty {
        blocks.append(Block(group: .gridsHeading, rows: [.gridsHeading]))
        if sidebar.expansion(of: "Grids").wrappedValue {
          appendRoutes(state.grids.map(SidebarNavigationItem.grid), to: .grids)
        }
      }
      for section in groups.sections where headings[section.title] == nil {
        headings[section.title] = section
        guard appendHeading(section.title) else { continue }
        if section.isProjects {
          let directory = MobileProjectDirectory(sidebar: sidebar, index: groups.projectIndex)
          projects = directory
          let rows = directory.matching("").map(Row.project)
          blocks.append(
            Block(group: .members(section.title), rows: rows.isEmpty ? [.noProjects] : rows))
        } else {
          appendSessions(section, layout: layouts.layout(section, state: state))
        }
      }
      var footer: [Row] = []
      if paging.search != nil || paging.nextPage != nil { footer.append(.paging) }
      if empty != .nothing { footer.append(.empty) }
      if !footer.isEmpty { blocks.append(Block(group: .footer, rows: footer)) }
    }

    private mutating func appendHeading(_ title: String) -> Bool {
      blocks.append(Block(group: .heading(title), rows: [.heading(title)]))
      return sidebar.expansion(of: title).wrappedValue
    }

    private mutating func appendRoutes(_ items: [SidebarNavigationItem], to group: Group) {
      var rows: [Row] = []
      for item in items where routes[item.homeKey] == nil {
        routes[item.homeKey] = item
        rows.append(.navigation(item.homeKey))
      }
      blocks.append(Block(group: group, rows: rows))
    }

    private mutating func appendSessions(
      _ section: SidebarSections.Section, layout: SidebarFamilyLayout
    ) {
      families[section.title] = layout
      var rows: [Row] = []
      rows.reserveCapacity(layout.visible.count)
      for (index, session) in layout.visible.enumerated() {
        let key = Row.session(section: section.title, id: session.id)
        guard positions[key] == nil else { continue }
        positions[key] = index
        rows.append(key)
      }
      blocks.append(Block(group: .members(section.title), rows: rows))
    }

    func session(_ key: Row) -> (SessionSummary, SidebarRowPlace)? {
      guard case .session(let title, _) = key, let position = positions[key],
        let layout = families[title], let section = headings[title]
      else { return nil }
      let summary = layout.visible[position]
      return (summary, sidebar.rowPlace(summary, in: section, layout: layout))
    }

    typealias Coordinator = Void
    typealias Control = MobileAllSessionsController
    func makeControl(context: Context) -> MobileAllSessionsController {
      MobileAllSessionsController(style: .plain)
    }

    func refresh(_ controller: MobileAllSessionsController, context: Context) {
      controller.show(self, environment: context.environment)
    }
  }

  // MARK: - MobileAllSessionsController

  final class MobileAllSessionsController: MobileSessionTableController {
    private typealias Group = MobileAllSessions.Group
    private typealias Row = MobileAllSessions.Row
    private typealias Cell = MobileSidebarHomeController.Cell
    private var list: MobileAllSessions?
    private var environment = NativeViewContext()
    private lazy var source = UITableViewDiffableDataSource<Group, Row>(
      tableView: tableView
    ) { [weak self] table, path, key in
      let cell = table.dequeueReusableCell(withIdentifier: key.reuseID, for: path)
      self?.configure(cell, key: key)
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      registerProjectCells()
      tableView.register(Cell.self, forCellReuseIdentifier: "navigation")
      tableView.register(MobileSidebarHeadingCell.self, forCellReuseIdentifier: "heading")
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "no-projects")
      tableView.register(MobileSidebarPagingCell.self, forCellReuseIdentifier: "paging")
      tableView.register(MobileSidebarEmptyCell.self, forCellReuseIdentifier: "empty")
      tableView.accessibilityIdentifier = "sidebar"
    }

    func show(_ model: MobileAllSessions, environment: NativeViewContext) {
      loadViewIfNeeded()
      beginCellUpdates()
      let changed = list?.blocks != model.blocks
      self.environment = environment
      list = model
      if changed {
        var snapshot = NSDiffableDataSourceSnapshot<Group, Row>()
        for block in model.blocks {
          snapshot.appendSections([block.group])
          snapshot.appendItems(block.rows, toSection: block.group)
        }
        source.apply(snapshot, animatingDifferences: false)
      }
      refreshVisibleCells()
    }

    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      guard let key = source.itemIdentifier(for: path) else { return }
      configure(cell, key: key)
    }

    private func configure(_ cell: UITableViewCell, key: Row) {
      didConfigure(cell)
      guard let list else { return }
      let sidebar = list.sidebar
      cell.selectionStyle = .none
      switch key {
      case .gridsHeading:
        (cell as? MobileSidebarHeadingCell)?.showGrids(sidebar: sidebar, environment: environment)
      case .heading(let title):
        guard let section = list.headings[title] else { return }
        (cell as? MobileSidebarHeadingCell)?.show(
          section, sidebar: sidebar, environment: environment)
      case .project(let project):
        list.projects?.configure(cell, key: project, environment: environment)
      case .navigation(let route):
        configureRoute(route, in: cell, list: list)
      case .session:
        configureSession(key, in: cell, list: list)
      case .paging:
        (cell as? MobileSidebarPagingCell)?.show(list.paging, environment: environment)
      case .empty:
        (cell as? MobileSidebarEmptyCell)?.show(
          list.empty, setQuickFilter: sidebar.actions.setQuickFilter, environment: environment)
      case .noProjects:
        cell.backgroundColor = .clear
        cell.showProjectNote(title: String(localized: "No projects"))
      }
      configureAction(cell, key: key)
    }

    private func configureAction(_ cell: UITableViewCell, key: Row) {
      (cell as? Cell)?.open = { [weak self, weak cell] in
        guard let self, let cell, let path = tableView.indexPath(for: cell),
          source.itemIdentifier(for: path) == key
        else { return false }
        return open(cell, key: key)
      }
    }

    private func configureSession(_ key: Row, in cell: UITableViewCell, list: MobileAllSessions) {
      let sidebar = list.sidebar
      guard let (summary, place) = list.session(key), let cell = cell as? MobileRecentSessionCell
      else { return }
      cell.begin(.session(summary.id))
      cell.show(sidebar.tableSession(summary, place: place), environment: environment)
      cell.markSelected(sidebar.rowIsSelected(summary), environment: environment)
    }

    private func configureRoute(_ route: String, in cell: UITableViewCell, list: MobileAllSessions)
    {
      let sidebar = list.sidebar
      guard let item = list.routes[route], let cell = cell as? Cell else { return }
      cell.begin(.navigation(route))
      item.configure(cell, in: sidebar, environment: environment)
      cell.markSelected(
        item.isSelected(in: sidebar.state, selection: sidebar.selection), environment: environment
      )
    }

    @discardableResult
    private func open(_ cell: UITableViewCell, key: Row) -> Bool {
      guard let list, environment.isEnabled else { return false }
      switch key {
      case .navigation(let route): return list.routes[route]?.open(in: list.sidebar) ?? false
      case .project(let project):
        return list.projects?.open(cell, key: project, environment: environment) ?? false
      case .gridsHeading: list.sidebar.expansion(of: "Grids").wrappedValue.toggle()
      case .heading(let title): list.sidebar.expansion(of: title).wrappedValue.toggle()
      case .session:
        guard let (session, _) = list.session(key) else { return false }
        list.sidebar.select(list.sidebar.state.destination(of: session))
      case .noProjects, .empty, .paging: return false
      }
      return true
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: false)
      guard let key = source.itemIdentifier(for: path), let cell = tableView.cellForRow(at: path)
      else { return }
      open(cell, key: key)
    }

    override func tableView(
      _ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath
    ) {
      super.tableView(tableView, willDisplay: cell, forRowAt: indexPath)
      (cell as? MobileSidebarPagingCell)?.willDisplay()
    }

    override func tableView(
      _ tableView: UITableView, didEndDisplaying cell: UITableViewCell,
      forRowAt indexPath: IndexPath
    ) {
      (cell as? MobileSidebarPagingCell)?.didEndDisplaying()
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let list, environment.isEnabled else { return nil }
      if case .navigation(let route) = source.itemIdentifier(for: path) {
        return list.routes[route]?.menuConfiguration(in: list.sidebar)
      }
      let cell = tableView.cellForRow(at: path)
      return (cell as? MobileProjectHeaderCell)?.menuConfiguration()
        ?? (cell as? MobileRecentSessionCell)?.menuConfiguration()
    }
  }

  // MARK: - MobileRecentSessionCell

  final class MobileRecentSessionCell: MobileSidebarHomeController.Cell {
    private let feed = SidebarSessionFeed()
    private let standalone: MobileStandaloneSessionRow?
    private let face = MobileSessionFaceView()
    private let check = UIImageView()
    private let line = UIStackView()
    private var disclosure: TouchPrimaryActionButton?
    private var row: SessionRow?
    private(set) var source: SidebarSessionSource?
    private var environment = NativeViewContext()
    private var edit = SidebarInlineEdit()
    private var field: UITextField? { face.titleEditor }
    private var actionSurface: UIView { standalone == nil ? self : face }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      standalone = nil
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      configure()
    }

    init(standalone: MobileStandaloneSessionRow) {
      self.standalone = standalone
      super.init(style: .default, reuseIdentifier: nil)
      configure()
      standalone.attach(to: self)
    }

    private func configure() {
      line.addArrangedSubview(check)
      line.addArrangedSubview(face)
      line.spacing = Theme.Spacing.small
      line.alignment = .center
      line.translatesAutoresizingMaskIntoConstraints = false
      check.isHidden = true
      check.setContentHuggingPriority(.required, for: .horizontal)
      face.isAccessibilityElement = standalone != nil
      contentView.addSubview(line)
      let side: CGFloat = standalone == nil ? 28 : 0
      let vertical: CGFloat = standalone == nil ? 4 : 0
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: side),
        line.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -side),
        line.topAnchor.constraint(equalTo: contentView.topAnchor, constant: vertical),
        line.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -vertical),
      ])
      if standalone == nil {
        line.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
      }
      isAccessibilityElement = standalone == nil
      accessibilityTraits = .button
      accessibilityLabelBlock = { [weak self] in self?.face.accessibilityLabel }
      configureActions()
      let rename = UITapGestureRecognizer(target: self, action: #selector(startEditing))
      rename.numberOfTapsRequired = 2
      contentView.addGestureRecognizer(rename)
      if standalone == nil {
        addInteraction(UIDragInteraction(delegate: self))
        addInteraction(UIDropInteraction(delegate: self))
      } else {
        line.isLayoutMarginsRelativeArrangement = true
      }
    }

    private func configureActions() {
      actionSurface.accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let row, let identity = source?.identity, canPerformAction(for: identity)
        else { return [] }
        var actions = row.menu.accessibleActions.filter(\.enabled).map { action in
          UIAccessibilityCustomAction(name: action.title) { [weak self] _ in
            guard self?.canPerformAction(for: identity) == true else { return false }
            action.perform()
            return true
          }
        }
        if standalone == nil, let label = disclosure?.accessibilityLabel {
          actions.append(
            UIAccessibilityCustomAction(name: label) { [weak self] _ in
              guard let self, canPerformAction(for: identity) else { return false }
              return disclosure?.accessibilityActivate() ?? false
            })
        }
        return actions
      }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ source: SidebarSessionSource, environment: NativeViewContext) {
      if self.source?.identity != source.identity {
        finishEditing(commit: self.source?.account == source.account)
      }
      self.source = source
      self.environment = environment
      feed.follow(source) { [weak self] row in self?.display(row) }
    }

    override func prepareForReuse() {
      finishEditing()
      feed.cancel()
      source = nil
      row = nil
      super.prepareForReuse()
    }

    private func display(_ row: SessionRow) {
      self.row = row
      updateFamilyControl(row)
      actionSurface.accessibilityIdentifier = "session-row-\(row.session.id)"
      check.isHidden = !row.isSelecting
      if row.isSelecting {
        check.image = UIImage(systemName: row.isChecked ? "checkmark.circle.fill" : "circle")
      }
      face.show(
        row, labels: row.nativeText(row.visibleDetails), now: row.now ?? Date(),
        environment: environment)
      if let standalone {
        check.tintColor = row.isChecked ? tintColor : .secondaryLabel
        let gutter =
          !row.family.isNested && disclosure == nil && environment.hingePosture == .unavailable
        line.directionalLayoutMargins = .init(
          top: 0, leading: gutter ? SessionFamilyMetrics.lead : 0, bottom: 0, trailing: 0)
        line.semanticContentAttribute = face.semanticContentAttribute
        standalone.show(row, face: face, enabled: environment.isEnabled)
      }
    }

    var standaloneSize: CGSize {
      var size = face.idealSize
      size.width +=
        disclosure == nil ? line.directionalLayoutMargins.leading : SessionFamilyMetrics.lead
      if !check.isHidden {
        size.width += check.intrinsicContentSize.width + line.spacing
        size.height = max(size.height, check.intrinsicContentSize.height)
      }
      return size
    }

    private func updateFamilyControl(_ row: SessionRow) {
      guard case .head(let expanded, let toggle) = row.family else {
        disclosure?.removeFromSuperview()
        disclosure = nil
        return
      }
      let button: TouchPrimaryActionButton
      if let disclosure {
        button = disclosure
      } else {
        button = TouchPrimaryActionButton(type: .system)
        button.addAction(
          UIAction { [weak self] _ in
            guard let self, field == nil, case .head(_, let toggle) = self.row?.family else {
              return
            }
            toggle()
          }, for: .primaryActionTriggered)
        line.insertArrangedSubview(button, at: 0)
        line.setCustomSpacing(SessionFamilyMetrics.gutterSpacing, after: button)
        button.widthAnchor.constraint(equalToConstant: SessionFamilyMetrics.gutter).isActive = true
        button.heightAnchor.constraint(
          equalToConstant: standalone == nil ? 40 : SessionFamilyMetrics.gutter
        ).isActive = true
        disclosure = button
      }
      MobileSessionFamilyDisclosure(sessionID: row.session.id, isExpanded: expanded, toggle: toggle)
        .configure(button, environment: environment)
    }

    func menuConfiguration() -> UIContextMenuConfiguration? {
      guard let identity = source?.identity, field == nil, environment.isEnabled else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        guard let self, let row, source?.identity == identity else { return nil }
        return row.menu.nativeMenu(in: environment) { [weak self] in
          self?.canPerformAction(for: identity) == true
        }
      }
    }

    private func canPerformAction(for identity: SidebarSessionSource.Identity) -> Bool {
      source?.identity == identity && field == nil && environment.isEnabled
    }

    func swipeActions(leading: Bool) -> UISwipeActionsConfiguration? {
      guard let identity = source?.identity, canPerformAction(for: identity), let row else {
        return nil
      }
      let actions = row.menu.swipes(leading: leading).map { item in
        let handler: UIContextualAction.Handler = { [weak self] _, _, complete in
          guard let self, canPerformAction(for: identity), let current = self.row,
            let swipe = current.menu.swipes(leading: leading).first(where: {
              $0.symbol == item.symbol && $0.title == item.title
            })
          else { return complete(false) }
          swipe.perform()
          complete(true)
        }
        let action = UIContextualAction(style: .normal, title: item.title, handler: handler)
        action.image = UIImage(systemName: item.symbol)
        action.backgroundColor = item.tint.resolve(in: environment)
        return action
      }
      return actions.isEmpty ? nil : UISwipeActionsConfiguration(actions: actions)
    }
  }

  extension MobileRecentSessionCell: UITextFieldDelegate {
    @objc func startEditing() {
      guard field == nil, let row, row.beginInlineRename != nil, environment.isEnabled else {
        return
      }
      if standalone != nil {
        row.beginInlineRename?()
        return
      }
      edit.begin(row.session)
      isAccessibilityElement = false
      let editor = face.installTitleEditor(delegate: self)
      editor.text = edit.text
      editor.becomeFirstResponder()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      textField.resignFirstResponder()
      return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
      if field === textField { finishEditing() }
    }

    private func finishEditing(commit: Bool = true) {
      guard standalone == nil, let field else { return }
      field.delegate = nil
      face.titleEditor = nil
      isAccessibilityElement = true
      edit.text = field.text ?? ""
      if let (session, title) = edit.finish(), commit, row?.session.id == session.id,
        row?.beginInlineRename != nil, environment.isEnabled
      {
        row?.menu.actions.rename?(session, title)
      }
    }
  }

  // MARK: - MobileRecentSessionDrag

  extension MobileRecentSessionCell: UIDragInteractionDelegate, UIDropInteractionDelegate {
    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let drag = source?.drag, let payload = drag.payload else { return [] }
      let provider = NSItemProvider()
      if let account = drag.gridAccount {
        provider.register(GridSessionDrag(id: drag.id, account: account))
      } else {
        provider.register(payload)
      }
      return [UIDragItem(itemProvider: provider)]
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, canHandle session: any UIDropSession
    ) -> Bool {
      source != nil && session.canLoadObjects(ofClass: String.self)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      isHighlighted = source?.drag.joinsNest == true
      return UIDropProposal(operation: .copy)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) {
      isHighlighted = false
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, performDrop session: any UIDropSession
    ) {
      isHighlighted = false
      guard let source else { return }
      let identity = source.identity
      let drag = source.drag
      let zone =
        drag.joinsNest
        ? SidebarRowDropZone.at(session.location(in: self).y, height: bounds.height) : .row
      _ = session.loadObjects(ofClass: String.self) { [weak self] objects in
        guard let source = self?.source, source.identity == identity,
          source.drag.gridAccount == drag.gridAccount, let payload = objects.first,
          let item = SidebarDragItem(payload: payload)
        else { return }
        _ = source.drop(item, zone)
      }
    }
  }

  // MARK: - MobileRecentSessionMenu

  extension SessionRowMenu {
    func nativeMenu(
      in environment: NativeViewContext, includesGadgets: Bool = true,
      isCurrent: @escaping @MainActor () -> Bool
    )
      -> UIMenu
    {
      let entries = entries(
        locale: environment.locale, copy: environment.copyWithConfirmation,
        gadgets: includesGadgets ? environment.openGadgets : nil)
      return UIMenu(
        children: Self.groups(entries, enabled: environment.isEnabled, isCurrent: isCurrent))
    }

    private static func groups(
      _ entries: [Entry], enabled: Bool, isCurrent: @escaping @MainActor () -> Bool
    ) -> [UIMenuElement] {
      var groups: [UIMenuElement] = []
      var section: [UIMenuElement] = []
      func flush() {
        guard !section.isEmpty else { return }
        groups.append(UIMenu(options: .displayInline, children: section))
        section.removeAll(keepingCapacity: true)
      }
      for entry in entries {
        switch entry {
        case .divider: flush()
        case .label(let title):
          section.append(UIAction(title: title, attributes: .disabled) { _ in })
        case .submenu(let title, let symbol, let children):
          section.append(
            UIMenu(
              title: title, image: symbol.flatMap { UIImage(systemName: $0) },
              children: Self.groups(children(), enabled: enabled, isCurrent: isCurrent)))
        case .action(
          let title, let symbol, let available, let reason, let help, let destructive, let perform):
          var attributes: UIMenuElement.Attributes = destructive ? .destructive : []
          if !enabled || !available { attributes.insert(.disabled) }
          let action = UIAction(
            title: title, image: symbol.flatMap { UIImage(systemName: $0) }, attributes: attributes
          ) { _ in if isCurrent() { perform() } }
          action.subtitle = reason ?? help
          section.append(action)
        }
      }
      flush()
      return groups
    }
  }

  // MARK: - MobileStandaloneSessionRow

  /// Single rows in the component catalog use the same cell as the sidebar table.
  extension SessionRow: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileRecentSessionCell
    func makeControl(context: Context) -> MobileRecentSessionCell {
      MobileRecentSessionCell(standalone: MobileStandaloneSessionRow())
    }

    func refresh(_ cell: MobileRecentSessionCell, context: Context) {
      cell.show(standaloneSource, environment: context.environment)
      cell.markSelected(standaloneSelection, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control cell: MobileRecentSessionCell, context: Context
    ) -> CGSize? {
      let ideal = cell.standaloneSize
      let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal.width
      return CGSize(width: width, height: ideal.height)
    }
  }

  /// Standalone rows receive a bound rename draft and have no table delegate to supply a menu.
  final class MobileStandaloneSessionRow: NSObject, UIContextMenuInteractionDelegate,
    UITextFieldDelegate
  {
    private weak var cell: MobileRecentSessionCell?
    private weak var face: MobileSessionFaceView?
    private let help = UIToolTipInteraction()
    private var hovered = false
    private var lookup: SidebarCreatorTooltip?
    private var creatorTitle: String?
    private var row: SessionRow?

    func attach(to cell: MobileRecentSessionCell) {
      self.cell = cell
      cell.backgroundConfiguration = .clear()
      cell.addInteraction(UIContextMenuInteraction(delegate: self))
      cell.addInteraction(help)
      cell.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      cell?.menuConfiguration()
    }

    func show(_ row: SessionRow, face: MobileSessionFaceView, enabled: Bool) {
      if row.session.id != self.row?.session.id || row.inlineRename == nil {
        removeEditor()
      }
      self.row = row
      self.face = face
      updateHelp()
      face.isAccessibilityElement = row.inlineRename == nil
      face.accessibilityTraits =
        row.isSelecting && row.isChecked ? [.staticText, .selected] : .staticText
      guard let rename = row.inlineRename else { return }
      let editor = face.titleEditor ?? makeEditor(in: face)
      editor.font = face.title.font
      editor.isEnabled = enabled
      if editor.text != rename.text.wrappedValue { editor.text = rename.text.wrappedValue }
    }

    private func makeEditor(in face: MobileSessionFaceView) -> UITextField {
      let editor = face.installTitleEditor(delegate: self)
      editor.addTarget(self, action: #selector(textChanged), for: .editingChanged)
      Task { [weak face, weak editor] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(100)))
        guard let editor, face?.titleEditor === editor, editor.window != nil else { return }
        editor.becomeFirstResponder()
      }
      return editor
    }

    private func removeEditor() {
      guard let face, let editor = face.titleEditor else { return }
      editor.delegate = nil
      face.titleEditor = nil
      face.isAccessibilityElement = true
    }

    @objc private func textChanged(_ field: UITextField) {
      guard face?.titleEditor === field else { return }
      row?.inlineRename?.text.wrappedValue = field.text ?? ""
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      textField.resignFirstResponder()
      return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
      guard face?.titleEditor === textField, let rename = row?.inlineRename else { return }
      textChanged(textField)
      removeEditor()
      rename.commit()
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      let active = gesture.state == .began || gesture.state == .changed
      guard active != hovered else { return }
      hovered = active
      updateHelp()
    }

    private func updateHelp() {
      guard let row else { return }
      let request = row.creatorLookup?.request(
        for: row.session.id, creator: row.info.creatorSessionID, hovered: hovered)
      if lookup?.request != request {
        lookup = nil
        creatorTitle = nil
        if let request, let source = row.creatorLookup {
          creatorTitle = "…"
          lookup = SidebarCreatorTooltip(request, lookup: source) { [weak self] title in
            self?.creatorTitle = title
            self?.updateHelp()
          }
        }
      }
      help.defaultToolTip = SessionRowTooltip.text(
        row.session, info: row.info, now: row.now ?? Date(), family: row.familyDetail,
        creatorTitle: creatorTitle)
    }
  }
#endif
