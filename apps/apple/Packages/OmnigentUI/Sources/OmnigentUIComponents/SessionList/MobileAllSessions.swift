#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  struct MobileAllSessions: NativeControlConfiguration {
    nonisolated enum Group: Hashable, Sendable {
      case navigation, gridsHeading, grids, footer
      case heading(String)
      case members(String)
    }
    nonisolated enum Row: Hashable, Sendable {
      case navigation(String)
      case heading(String)
      case project(MobileProjectDirectory.Key)
      case session(section: String, id: String)
      case gridsHeading, noProjects, paging, empty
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
        blocks.append(Block(group: .heading(section.title), rows: [.heading(section.title)]))
        guard sidebar.expansion(of: section.title).wrappedValue else { continue }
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
      let footer: [Row] =
        (paging.search != nil || paging.nextPage != nil ? [.paging] : [])
        + (empty != .nothing ? [.empty] : [])
      if !footer.isEmpty { blocks.append(Block(group: .footer, rows: footer)) }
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
    func makeControl(context: Context) -> MobileAllSessionsController { .init(style: .plain) }
    func refresh(_ controller: MobileAllSessionsController, context: Context) {
      controller.show(self, environment: context.environment)
    }
  }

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
      for (type, id): (AnyClass, String) in [
        (Cell.self, "navigation"), (MobileSidebarHeadingCell.self, "heading"),
        (UITableViewCell.self, "no-projects"), (MobileSidebarPagingCell.self, "paging"),
        (MobileSidebarEmptyCell.self, "empty"),
      ] { tableView.register(type, forCellReuseIdentifier: id) }
      tableView.accessibilityIdentifier = "sidebar"
    }

    func show(_ model: MobileAllSessions, environment: NativeViewContext) {
      loadViewIfNeeded()
      beginCellUpdates()
      let changed = list?.blocks != model.blocks
      (self.environment, list) = (environment, model)
      if changed { applySnapshot(to: source, sections: model.blocks.map { ($0.group, $0.rows) }) }
      refreshVisibleCells()
    }

    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      if let key = source.itemIdentifier(for: path) { configure(cell, key: key) }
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
        if let section = list.headings[title] {
          (cell as? MobileSidebarHeadingCell)?.show(
            section, sidebar: sidebar, environment: environment)
        }
      case .project(let project):
        list.projects?.configure(cell, key: project, environment: environment)
      case .navigation(let route):
        if let item = list.routes[route], let cell = cell as? Cell {
          cell.begin(.navigation(route))
          item.configure(cell, in: sidebar, environment: environment)
          cell.markSelected(
            item.isSelected(in: sidebar.state, selection: sidebar.selection),
            environment: environment)
        }
      case .session:
        if let (summary, place) = list.session(key), let cell = cell as? MobileRecentSessionCell {
          cell.begin(.session(summary.id))
          cell.show(sidebar.tableSession(summary, place: place), environment: environment)
          cell.markSelected(sidebar.rowIsSelected(summary), environment: environment)
        }
      case .paging:
        (cell as? MobileSidebarPagingCell)?.show(list.paging, environment: environment)
      case .empty:
        (cell as? MobileSidebarEmptyCell)?.show(
          list.empty, setQuickFilter: sidebar.actions.setQuickFilter, environment: environment)
      case .noProjects:
        cell.backgroundColor = .clear
        cell.showProjectNote(title: String(localized: "No projects"))
      }
      bindOpen(
        cell, key: key, lookup: { [weak self] in self?.source.itemIdentifier(for: $0) },
        open: { [weak self] cell, key in self?.open(cell, key: key) ?? false })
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
      if let key = source.itemIdentifier(for: path), let cell = tableView.cellForRow(at: path) {
        open(cell, key: key)
      }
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
    ) { (cell as? MobileSidebarPagingCell)?.didEndDisplaying() }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let list, environment.isEnabled else { return nil }
      if case .navigation(let route) = source.itemIdentifier(for: path) {
        return list.routes[route]?.menuConfiguration(in: list.sidebar)
      }
      return defaultContextMenu(at: path)
    }
  }

  final class MobileRecentSessionCell: MobileSidebarHomeController.Cell {
    private let feed = SidebarSessionFeed()
    private let standalone: MobileStandaloneSessionRow?
    private let face = MobileSessionFaceView()
    private let check = UIImageView()
    private let line = UIStackView()
    private var disclosure: TouchPrimaryActionButton?
    private let dragDrop = MobileStringDragDrop()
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
    required init?(coder: NSCoder) { nil }

    private func configure() {
      line.addArrangedSubview(check)
      line.addArrangedSubview(face)
      (line.spacing, line.alignment, check.isHidden) = (Theme.Spacing.small, .center, true)
      check.setContentHuggingPriority(.required, for: .horizontal)
      face.isAccessibilityElement = standalone != nil
      let (side, vertical): (CGFloat, CGFloat) = (standalone == nil ? 28 : 0, standalone == nil ? 4 : 0)
      pinToContentView(
        line, leading: side, trailing: side, top: vertical, bottom: vertical,
        minHeight: standalone == nil ? 40 : nil)
      (isAccessibilityElement, accessibilityTraits) = (standalone == nil, .button)
      accessibilityLabelBlock = { [weak self] in self?.face.accessibilityLabel }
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
      let rename = UITapGestureRecognizer(target: self, action: #selector(startEditing))
      rename.numberOfTapsRequired = 2
      contentView.addGestureRecognizer(rename)
      if standalone == nil { configureDragDrop() } else { line.isLayoutMarginsRelativeArrangement = true }
    }

    private func configureDragDrop() {
      dragDrop.configure(
        on: self, drag: true, drop: true,
        dragProvider: { [weak self] in
          guard let drag = self?.source?.drag, let payload = drag.payload else { return nil }
          let provider = NSItemProvider()
          if let account = drag.gridAccount {
            provider.register(GridSessionDrag(id: drag.id, account: account))
          } else {
            provider.register(payload)
          }
          return provider
        },
        canDrop: { [weak self] in self?.source != nil },
        highlight: { [weak self] active in
          self?.isHighlighted = active && self?.source?.drag.joinsNest == true
        },
        prepareDrop: { [weak self] in
          guard let self, let source else { return nil }
          let (identity, drag, height) = (source.identity, source.drag, bounds.height)
          return { [weak self] item, location in
            guard let current = self?.source, current.identity == identity,
              current.drag.gridAccount == drag.gridAccount
            else { return }
            _ = current.drop(
              item, drag.joinsNest ? SidebarRowDropZone.at(location.y, height: height) : .row)
          }
        })
    }

    func show(_ source: SidebarSessionSource, environment: NativeViewContext) {
      if self.source?.identity != source.identity {
        finishEditing(commit: self.source?.account == source.account)
      }
      (self.source, self.environment) = (source, environment)
      feed.follow(source) { [weak self] row in self?.display(row) }
    }

    override func prepareForReuse() {
      finishEditing()
      feed.cancel()
      (source, row) = (nil, nil)
      super.prepareForReuse()
    }

    private func display(_ row: SessionRow) {
      self.row = row
      updateFamilyControl(row)
      (actionSurface.accessibilityIdentifier, check.isHidden) = (
        "session-row-\(row.session.id)", !row.isSelecting
      )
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
      guard case .head(let expanded, _) = row.family else {
        disclosure?.removeFromSuperview()
        disclosure = nil
        return
      }
      let button =
        disclosure
        ?? {
          let control = TouchPrimaryActionButton(type: .system)
          control.addAction(
            UIAction { [weak self] _ in
              if let self, field == nil, case .head(_, let toggle) = self.row?.family { toggle() }
            }, for: .primaryActionTriggered)
          line.insertArrangedSubview(control, at: 0)
          line.setCustomSpacing(SessionFamilyMetrics.gutterSpacing, after: control)
          NSLayoutConstraint.activate([
            control.widthAnchor.constraint(equalToConstant: SessionFamilyMetrics.gutter),
            control.heightAnchor.constraint(
              equalToConstant: standalone == nil ? 40 : SessionFamilyMetrics.gutter),
          ])
          disclosure = control
          return control
        }()
      (
        button.isEnabled, button.contentHorizontalAlignment, button.isPointerInteractionEnabled,
        button.tintColor
      ) = (environment.isEnabled, .leading, true, Theme.mutedText.resolve(in: environment))
      SessionRow.configureFamilyDisclosure(button, sessionID: row.session.id, expanded: expanded)
      button.applyDirection(environment)
      button.setImage(
        NativeImage.symbol(
          expanded ? "chevron.down" : "chevron.forward", pointSize: 9, weight: .semibold),
        for: .normal)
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
        let action = UIContextualAction(style: .normal, title: item.title) {
          [weak self] _, _, complete in
          guard let self, canPerformAction(for: identity), let current = self.row,
            let swipe = current.menu.swipes(leading: leading).first(where: {
              $0.symbol == item.symbol && $0.title == item.title
            })
          else {
            complete(false)
            return
          }
          swipe.perform()
          complete(true)
        }
        (action.image, action.backgroundColor) = (
          UIImage(systemName: item.symbol), item.tint.resolve(in: environment)
        )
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
      (field.delegate, face.titleEditor, isAccessibilityElement, edit.text) = (
        nil, nil, true, field.text ?? ""
      )
      if let (session, title) = edit.finish(), commit, row?.session.id == session.id,
        row?.beginInlineRename != nil, environment.isEnabled
      { row?.menu.actions.rename?(session, title) }
    }
  }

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
      return CGSize(
        width: proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal.width,
        height: ideal.height)
    }
  }

  final class MobileStandaloneSessionRow: NSObject, UIContextMenuInteractionDelegate,
    UITextFieldDelegate
  {
    private weak var cell: MobileRecentSessionCell?
    private weak var face: MobileSessionFaceView?
    private let help = UIToolTipInteraction()
    private var hovered = false
    private let creator = SidebarCreatorTracker()
    private var row: SessionRow?

    func attach(to cell: MobileRecentSessionCell) {
      (self.cell, cell.backgroundConfiguration) = (cell, .clear())
      cell.addInteraction(UIContextMenuInteraction(delegate: self))
      cell.addInteraction(help)
      cell.onHover { [weak self] active in
        guard let self, active != hovered else { return }
        hovered = active
        updateHelp()
      }
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? { cell?.menuConfiguration() }

    func show(_ row: SessionRow, face: MobileSessionFaceView, enabled: Bool) {
      if row.session.id != self.row?.session.id || row.inlineRename == nil { removeEditor() }
      (self.row, self.face) = (row, face)
      updateHelp()
      (face.isAccessibilityElement, face.accessibilityTraits) = (
        row.inlineRename == nil,
        row.isSelecting && row.isChecked ? [.staticText, .selected] : .staticText
      )
      guard let rename = row.inlineRename else { return }
      let editor = face.titleEditor ?? makeEditor(in: face)
      (editor.font, editor.isEnabled) = (face.title.font, enabled)
      if editor.text != rename.text.wrappedValue { editor.text = rename.text.wrappedValue }
    }

    private func makeEditor(in face: MobileSessionFaceView) -> UITextField {
      let editor = face.installTitleEditor(delegate: self)
      editor.addTarget(self, action: #selector(textChanged), for: .editingChanged)
      Task { [weak face, weak editor] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(100)))
        if let editor, face?.titleEditor === editor, editor.window != nil {
          editor.becomeFirstResponder()
        }
      }
      return editor
    }

    private func removeEditor() {
      guard let face, let editor = face.titleEditor else { return }
      (editor.delegate, face.titleEditor, face.isAccessibilityElement) = (nil, nil, true)
    }

    @objc private func textChanged(_ field: UITextField) {
      if face?.titleEditor === field { row?.inlineRename?.text.wrappedValue = field.text ?? "" }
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

    private func updateHelp() {
      guard let row else { return }
      creator.update(for: row, hovered: hovered) { [weak self] in self?.refreshTooltip() }
      refreshTooltip()
    }

    private func refreshTooltip() {
      guard let row else { return }
      help.defaultToolTip = SessionRowTooltip.text(
        row.session, info: row.info, now: row.now ?? Date(), family: row.familyDetail,
        creatorTitle: creator.title)
    }
  }

  final class MobileSessionFaceView: UIView {
    private struct Display: Equatable {
      let labels: SessionRowLabels
      var indicator: SessionActivityContent
      let shared: Bool
      let harness: AgentHarnessImageKey?
      let size: InterfaceTextSize
      let bold: Bool
      let phoneSidebar: Bool
      let trailingHarness: Bool
      let direction: InterfaceDirection
      let branch: Branch?
    }
    private struct Branch: Equatable {
      let continues: Bool
      let rowHeight: CGFloat
      let color: NativeColor
      init?(_ family: SessionRowFamily, in environment: NativeViewContext) {
        guard case .nested(let continues) = family else { return nil }
        (self.continues, rowHeight, color) = (
          continues, max(44, environment.font(.body).lineHeight + 18),
          Theme.mutedText.resolve(in: environment).applyingOpacity(0.4)
        )
      }
    }
    private var connector: CAShapeLayer?
    private let harness = UIImageView()
    let title = UILabel()
    var titleEditor: UITextField? {
      didSet {
        oldValue?.removeFromSuperview()
        (isUserInteractionEnabled, title.isHidden) = (titleEditor != nil, titleEditor != nil)
        if let titleEditor {
          addSubview(titleEditor)
          titleEditor.frame = title.frame
        }
      }
    }
    private var goal: MobileSessionCaption?
    private var metadata: MobileSessionCaption?
    private let shared = NativeIcon()
    let indicator = SidebarActivityView()
    private var sizes = Sizes()
    private var accessibilityDescription: SessionRowAccessibilityText?
    private var fixedDate: Date?
    private var liveAge: Date?
    private var tracksAge = false
    private var display: Display?
    private(set) var idealSize = CGSize.zero

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      configureAccessibility(role: .staticText, isElement: true)
      (title.lineBreakMode, harness.contentMode) = (.byTruncatingTail, .scaleAspectFit)
      addSubview(title)
      addSubview(indicator)
    }
    required init?(coder: NSCoder) { nil }

    func show(
      _ row: SessionRow, labels: SessionRowLabels, now: Date, environment: NativeViewContext
    ) {
      let next = Display(
        labels: labels, indicator: SessionActivityContent(row, now: now, in: environment),
        shared: row.info.isShared, harness: row.harnessImageKey(in: environment),
        size: environment.dynamicTypeSize, bold: environment.legibilityWeight == .bold,
        phoneSidebar: environment.hingePosture != .unavailable,
        trailingHarness: environment.isPhoneRecentSession,
        direction: environment.layoutDirection, branch: Branch(row.family, in: environment))
      (accessibilityDescription, fixedDate) = (
        row.accessibilityDescription(for: row.visibleDetails), row.now
      )
      liveAge =
        if case .age = next.indicator, fixedDate == nil, environment.windowIsActive {
          row.session.updatedDate
        } else { nil }
      updateClockRegistration()
      indicator.symbol.identify(
        row.activityMarker == nil && row.quietIndicator == .muted
          ? "session-row-muted-\(row.session.id)" : nil)
      guard display != next else { return }
      display = next
      let (bodyStyle, caption): (UIFont.TextStyle, UIFont) = (
        next.phoneSidebar ? .body : .callout, environment.font(.caption1)
      )
      (title.font, title.text, title.textColor) = (
        next.labels.unread
          ? environment.font(bodyStyle, weight: .semibold) : environment.font(bodyStyle),
        labels.title,
        labels.muted ? .secondaryLabel : (next.phoneSidebar ? PhoneSidebarStyle.ink : .label)
      )
      goal = captionView(goal, showing: labels.goal, font: caption)
      metadata = captionView(metadata, showing: labels.metadata, font: caption)
      applyDirection(environment)
      harness.image = next.harness?.image()
      display(harness, when: harness.image != nil)
      shared.show(
        symbol: next.shared ? "person.2" : nil, pointSize: environment.font(.caption2).pointSize)
      display(shared, when: next.shared)
      indicator.show(next.indicator, marker: row.activityMarker)
      indicator.isHidden = next.indicator.isEmpty
      updateMeasuredSize(for: next.branch)
      setNeedsLayout()
    }

    override var accessibilityLabel: String? {
      get { accessibilityDescription?.label(at: fixedDate ?? Date()) ?? super.accessibilityLabel }
      set { super.accessibilityLabel = newValue }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateClockRegistration()
      if tracksAge { refreshAge(at: Date()) }
    }

    private func updateClockRegistration() {
      let active = liveAge != nil && window != nil
      guard active != tracksAge else { return }
      tracksAge = active
      MobileSessionAgeClock.shared.set(self, active: active)
    }

    fileprivate func refreshAge(at date: Date) {
      guard let liveAge, let display,
        case .age(let previous, let fontSize, let bold) = display.indicator
      else { return }
      let age = RelativeTime.short(liveAge, now: date)
      guard age != previous else { return }
      self.display?.indicator = .age(age, fontSize: fontSize, bold: bold)
      indicator.updateAgeText(age)
      updateMeasuredSize(for: display.branch)
      setNeedsLayout()
    }

    private func captionView(
      _ existing: MobileSessionCaption?, showing caption: SessionRowLabels.Caption?, font: UIFont
    ) -> MobileSessionCaption? {
      guard let caption else {
        existing?.removeFromSuperview()
        return nil
      }
      let view = existing ?? MobileSessionCaption()
      display(view, when: true)
      view.show(caption, font: font)
      return view
    }

    private func updateMeasuredSize(for branch: Branch?) {
      let compressed = UIView.layoutFittingCompressedSize
      sizes = Sizes(
        title: title.intrinsicContentSize,
        goal: goal?.systemLayoutSizeFitting(compressed) ?? .zero,
        metadata: metadata?.systemLayoutSizeFitting(compressed) ?? .zero,
        harness: harness.image?.size ?? .zero, shared: shared.image?.size ?? .zero,
        indicator: indicator.idealSize)
      var size = sizes.content
      if let branch {
        if connector == nil {
          let shape = CAShapeLayer()
          (shape.actions, shape.fillColor) = (
            ["path": NSNull(), "strokeColor": NSNull(), "hidden": NSNull()], nil
          )
          layer.insertSublayer(shape, at: 0)
          connector = shape
        }
        connector?.strokeColor = branch.color.cgColor
        size.width += SessionFamilyMetrics.step + SessionFamilyMetrics.lead
      }
      connector?.isHidden = branch == nil
      if idealSize != size {
        idealSize = size
        invalidateIntrinsicContentSize()
      }
    }

    override var intrinsicContentSize: CGSize {
      CGSize(width: UIView.noIntrinsicMetric, height: idealSize.height)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let display else { return }
      let rtl = display.direction == .rightToLeft
      let inset = display.branch == nil ? 0 : SessionFamilyMetrics.step + SessionFamilyMetrics.lead
      func place(_ view: UIView?, at offset: CGFloat, top: CGFloat, size: CGSize) {
        guard let view else { return }
        let width = min(size.width, max(0, bounds.width - offset))
        view.frame = CGRect(
          x: rtl ? bounds.maxX - offset - width : bounds.minX + offset, y: top, width: width,
          height: size.height)
      }
      func center(_ view: UIView, at offset: CGFloat, size: CGSize) {
        place(view, at: offset, top: bounds.midY - size.height / 2, size: size)
      }
      let trailing = max(inset, bounds.width - sizes.trailingWidth)
      center(
        harness, at: display.trailingHarness ? max(inset, trailing - sizes.leadingWidth) : inset,
        size: sizes.harness)
      center(shared, at: trailing, size: sizes.shared)
      center(indicator, at: max(inset, bounds.width - sizes.indicator.width), size: sizes.indicator)
      let leading = display.trailingHarness ? inset : inset + sizes.leadingWidth
      let width = max(0, trailing - inset - sizes.leadingWidth - (sizes.trailingWidth > 0 ? 4 : 0))
      var top = bounds.midY - sizes.labelsHeight / 2
      for (view, size) in [(title, sizes.title), (goal, sizes.goal), (metadata, sizes.metadata)] {
        guard let view else { continue }
        place(view, at: leading, top: top, size: CGSize(width: width, height: size.height))
        top += size.height + 1
      }
      titleEditor?.frame = title.frame
      guard let branch = display.branch else { return }
      let mark: UIView = harness.image == nil ? title : harness
      let beyond = max(0, (branch.rowHeight - bounds.height) / 2)
      let rect = CGRect(
        x: SessionFamilyMetrics.connectorX, y: bounds.minY - beyond,
        width: SessionFamilyMetrics.connectorEnd - SessionFamilyMetrics.connectorX,
        height: bounds.height + 2 * beyond)
      let transform =
        rtl
        ? CGAffineTransform(translationX: bounds.maxX, y: 0).scaledBy(x: -1, y: 1)
        : CGAffineTransform(translationX: bounds.minX, y: 0)
      connector?.path = SessionFamilyConnector(
        turn: mark.convert(mark.bounds, to: self).midY - rect.minY, continues: branch.continues,
        cornerRadius: SessionFamilyMetrics.connectorRadius
      ).path(in: rect, transform: transform)
    }

    func installTitleEditor(delegate: any UITextFieldDelegate) -> UITextField {
      let editor = UITextField()
      (
        editor.delegate, editor.font, editor.returnKeyType, editor.placeholder,
        editor.accessibilityIdentifier
      ) = (delegate, title.font, .done, String(localized: "Title"), "session-row-rename-field")
      titleEditor = editor
      return editor
    }

    private struct Sizes {
      var title = CGSize.zero
      var goal = CGSize.zero
      var metadata = CGSize.zero
      var harness = CGSize.zero
      var shared = CGSize.zero
      var indicator = CGSize.zero
      var labelsHeight: CGFloat {
        title.height + (goal.height > 0 ? goal.height + 1 : 0)
          + (metadata.height > 0 ? metadata.height + 1 : 0)
      }
      var leadingWidth: CGFloat { harness.width > 0 ? harness.width + Theme.Spacing.small : 0 }
      var trailingWidth: CGFloat {
        shared.width + indicator.width
          + (shared.width > 0 && indicator.width > 0 ? Theme.Spacing.extraSmall : 0)
      }
      var content: CGSize {
        CGSize(
          width: leadingWidth + max(title.width, goal.width, metadata.width)
            + (trailingWidth > 0 ? trailingWidth + 4 : 0),
          height: max(labelsHeight, harness.height, shared.height, indicator.height))
      }
    }
  }

  final class MobileSessionAgeClock: NSObject {
    static let shared = MobileSessionAgeClock()
    private let rows = NSHashTable<MobileSessionFaceView>.weakObjects()
    private var timer: Timer?

    fileprivate func set(_ row: MobileSessionFaceView, active: Bool) {
      if active {
        rows.add(row)
        guard timer == nil else { return }
        let timer = Timer(
          timeInterval: 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer.tolerance = 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
      } else {
        rows.remove(row)
        stopIfEmpty()
      }
    }

    @objc private func tick() { refresh(at: Date()) }

    func refresh(at date: Date) {
      for row in rows.allObjects { row.refreshAge(at: date) }
      stopIfEmpty()
    }

    private func stopIfEmpty() {
      guard rows.anyObject == nil else { return }
      timer?.invalidate()
      timer = nil
    }
  }

  private final class MobileSessionCaption: UIStackView {
    private let symbol = NativeIcon()
    private let label = NativeLabel("", secondary: true, lines: 1)

    override init(frame: CGRect) {
      super.init(frame: frame)
      (alignment, spacing) = (.center, Theme.Spacing.tiny)
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      symbol.setContentHuggingPriority(.required, for: .horizontal)
      addArrangedSubview(symbol)
      addArrangedSubview(label)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ caption: SessionRowLabels.Caption?, font: UIFont) {
      (isHidden, label.font, label.value) = (caption == nil, font, caption?.text ?? "")
      symbol.show(symbol: caption?.symbol, pointSize: font.pointSize)
      symbol.isHidden = symbol.image == nil
    }
  }
#endif
