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
      let navItems = SidebarNavigationItem.rows(
        state, gadgets: sidebar.gadgets, filters: sidebar.actions.setQuickFilter != nil)
      appendRoutes(navItems, to: .navigation)
      if !state.grids.isEmpty {
        blocks.append(Block(group: .gridsHeading, rows: [.gridsHeading]))
        if sidebar.expansion(of: "Grids").value {
          appendRoutes(state.grids.map(SidebarNavigationItem.grid), to: .grids)
        }
      }
      for sec in groups.sections where headings[sec.title] == nil {
        headings[sec.title] = sec
        blocks.append(Block(group: .heading(sec.title), rows: [.heading(sec.title)]))
        guard sidebar.expansion(of: sec.title).value else { continue }
        if sec.isProjects {
          let dir = MobileProjectDirectory(sidebar: sidebar, index: groups.projectIndex)
          projects = dir
          let rows = dir.matching("").map(Row.project)
          blocks.append(
            Block(group: .members(sec.title), rows: rows.isEmpty ? [.noProjects] : rows))
        } else {
          appendSessions(sec, layout: layouts.layout(sec, state: state))
        }
      }
      let foot: [Row] =
        (paging.search != nil || paging.nextPage != nil ? [.paging] : [])
        + (empty != .nothing ? [.empty] : [])
      if !foot.isEmpty { blocks.append(Block(group: .footer, rows: foot)) }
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
      for (idx, sess) in layout.visible.enumerated() {
        let key = Row.session(section: section.title, id: sess.id)
        guard positions[key] == nil else { continue }
        positions[key] = idx
        rows.append(key)
      }
      blocks.append(Block(group: .members(section.title), rows: rows))
    }
    func session(_ key: Row) -> (SessionSummary, SidebarRowPlace)? {
      guard case .session(let title, _) = key, let pos = positions[key],
        let layout = families[title], let sec = headings[title]
      else { return nil }
      let row = layout.visible[pos]
      return (row, sidebar.rowPlace(row, in: sec, layout: layout))
    }
    typealias Control = MobileAllSessionsController
    typealias Coordinator = Void
    func makeControl(context: Context) -> MobileAllSessionsController { .init(style: .plain) }
    func refresh(_ ctrl: MobileAllSessionsController, context: Context) {
      ctrl.show(self, env: context.environment)
    }
  }
  final class MobileAllSessionsController: MobileSessionTableController {
    private typealias Cell = MobileSidebarHomeController.Cell
    private var (list, env) = (nil as MobileAllSessions?, NativeViewContext())
    private lazy var source:
      UITableViewDiffableDataSource<
        MobileAllSessions.Group, MobileAllSessions.Row
      > = makeDataSource(
        reuse: \.reuseID, configure: { [weak self] cell, key in self?.configure(cell, key: key) })
    override func viewDidLoad() {
      super.viewDidLoad()
      registerProjectCells()
      registerCells([
        (Cell.self, "navigation"), (MobileSidebarHeadingCell.self, "heading"),
        (UITableViewCell.self, "no-projects"), (MobileSidebarPagingCell.self, "paging"),
        (MobileSidebarEmptyCell.self, "empty"),
      ])
      tableView.accessibilityIdentifier = "sidebar"
    }
    func show(_ model: MobileAllSessions, env: NativeViewContext) {
      updateTable {
        let changed = list?.blocks != model.blocks
        (self.env, list) = (env, model)
        if changed { applySnapshot(to: source, sections: model.blocks.map { ($0.group, $0.rows) }) }
      }
    }
    override func refresh(_ cell: UITableViewCell, at path: IndexPath) {
      if let key = source.itemIdentifier(for: path) { configure(cell, key: key) }
    }
    private func configure(_ cell: UITableViewCell, key: MobileAllSessions.Row) {
      didConfigure(cell)
      guard let list else { return }
      let sidebar = list.sidebar
      cell.selectionStyle = .none
      switch key {
      case .gridsHeading: (cell as? MobileSidebarHeadingCell)?.showGrids(sidebar: sidebar, env: env)
      case .heading(let title):
        if let sec = list.headings[title] {
          (cell as? MobileSidebarHeadingCell)?.show(sec, sidebar: sidebar, env: env)
        }
      case .project(let proj): list.projects?.configure(cell, key: proj, env: env)
      case .navigation(let route):
        if let item = list.routes[route], let cell = cell as? Cell {
          cell.begin(.navigation(route))
          item.configure(cell, in: sidebar, env: env)
          cell.markSelected(
            item.isSelected(in: sidebar.state, selection: sidebar.selection), env: env)
        }
      case .session:
        if let (row, place) = list.session(key), let cell = cell as? MobileRecentSessionCell {
          cell.begin(.session(row.id))
          cell.show(sidebar.tableSession(row, place: place), env: env)
          cell.markSelected(sidebar.rowIsSelected(row), env: env)
        }
      case .paging: (cell as? MobileSidebarPagingCell)?.show(list.paging, env: env)
      case .empty:
        (cell as? MobileSidebarEmptyCell)?.show(
          list.empty, setQuickFilter: sidebar.actions.setQuickFilter, env: env)
      case .noProjects:
        cell.backgroundColor = .clear
        cell.showProjectNote(title: sloc("No projects"))
      }
      bindOpen(
        cell, key: key, lookup: { [weak self] in self?.source.itemIdentifier(for: $0) },
        open: { [weak self] cell, key in self?.open(cell, key: key) ?? false })
    }
    @discardableResult private func open(_ cell: UITableViewCell, key: MobileAllSessions.Row)
      -> Bool
    {
      guard let list, env.isEnabled else { return false }
      switch key {
      case .navigation(let route): return list.routes[route]?.open(in: list.sidebar) ?? false
      case .project(let proj): return list.projects?.open(cell, key: proj, env: env) ?? false
      case .gridsHeading: list.sidebar.expansion(of: "Grids").value.toggle()
      case .heading(let title): list.sidebar.expansion(of: title).value.toggle()
      case .session:
        guard let (row, _) = list.session(key) else { return false }
        list.sidebar.select(list.sidebar.state.destination(of: row))
      case .noProjects, .empty, .paging: return false
      }
      return true
    }
    override func openRow(at path: IndexPath) {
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
      guard let list, env.isEnabled else { return nil }
      if case .navigation(let route) = source.itemIdentifier(for: path) {
        return list.routes[route]?.menuConfiguration(in: list.sidebar)
      }
      return super.tableView(tableView, contextMenuConfigurationForRowAt: path, point: point)
    }
  }
  final class MobileRecentSessionCell: MobileSidebarHomeController.Cell,
    UIContextMenuInteractionDelegate
  {
    private let (feed, dragDrop) = (SidebarSessionFeed(), MobileStringDragDrop())
    private let isStandalone: Bool
    private let (face, check, line) = (MobileSessionFaceView(), UIImageView(), UIStackView())
    private var (disclosure, help, creator):
      (
        TouchPrimaryActionButton?, UIToolTipInteraction?, SidebarCreatorTracker?
      ) = (nil, nil, nil)
    private var (row, source): (SessionRow?, SidebarSessionSource?) = (nil, nil)
    private var (env, edit, hovered) = (NativeViewContext(), SidebarInlineEdit(), false)
    private var field: UITextField? { face.titleEditor }
    private var actionSurface: UIView { isStandalone ? face : self }
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      isStandalone = false
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      configure()
    }
    init(standalone: Bool) {
      isStandalone = standalone
      super.init(style: .default, reuseIdentifier: nil)
      configure()
      if standalone { setupStandalone() }
    }
    required init?(coder: NSCoder) { nil }
    private func configure() {
      line.addArrangedSubview(check)
      line.addArrangedSubview(face)
      (line.spacing, line.alignment, check.isHidden) = (Space.small, .center, true)
      check.setContentHuggingPriority(.required, for: .horizontal)
      face.isAccessibilityElement = isStandalone
      let (side, vert): (CGFloat, CGFloat) = (isStandalone ? 0 : 28, isStandalone ? 0 : 4)
      pinToContentView(
        line, leading: side, trailing: side, top: vert, bottom: vert,
        minHeight: isStandalone ? nil : 40)
      (isAccessibilityElement, accessibilityTraits) = (!isStandalone, .button)
      accessibilityLabelBlock = { [weak self] in self?.face.accessibilityLabel }
      actionSurface.accessibilityCustomActionsBlock = { [weak self] in self?.customActions() ?? [] }
      let rename = UITapGestureRecognizer(target: self, action: #selector(startEditing))
      rename.numberOfTapsRequired = 2
      contentView.addGestureRecognizer(rename)
      if isStandalone {
        line.isLayoutMarginsRelativeArrangement = true
      } else {
        configureDragDrop()
      }
    }
    private func setupStandalone() {
      let tip = UIToolTipInteraction()
      (help, creator, backgroundConfiguration) = (tip, SidebarCreatorTracker(), .clear())
      addInteraction(UIContextMenuInteraction(delegate: self))
      addInteraction(tip)
      onHover { [weak self] active in
        guard let self, active != hovered else { return }
        hovered = active
        updateStandaloneHelp()
      }
    }
    private func customActions() -> [UIAccessibilityCustomAction] {
      guard let row, let identity = source?.identity, canPerformAction(for: identity) else {
        return []
      }
      var actions = row.menu.accessibleActions.filter(\.enabled).map { act in
        UIAccessibilityCustomAction(name: act.title) { [weak self] _ in
          guard self?.canPerformAction(for: identity) == true else { return false }
          act.perform()
          return true
        }
      }
      if !isStandalone, let label = disclosure?.accessibilityLabel {
        actions.append(
          UIAccessibilityCustomAction(name: label) { [weak self] _ in
            guard let self, canPerformAction(for: identity) else { return false }
            return disclosure?.accessibilityActivate() ?? false
          })
      }
      return actions
    }
    private func configureDragDrop() {
      dragDrop.configure(
        on: self, drag: true, drop: true,
        dragProvider: { [weak self] in
          guard let drag = self?.source?.drag, let payload = drag.payload else { return nil }
          guard let acc = drag.gridAccount else { return .sidebarString(payload) }
          let prov = NSItemProvider()
          prov.register(GridSessionDrag(id: drag.id, account: acc))
          return prov
        }, canDrop: { [weak self] in self?.source != nil },
        highlight: { [weak self] in self?.isHighlighted = $0 && self?.source?.drag.joinsNest == true
        },
        prepareDrop: { [weak self] in
          guard let self, let source else { return nil }
          let (identity, drag, tall) = (source.identity, source.drag, bounds.height)
          return { [weak self] item, loc in
            guard let cur = self?.source, cur.identity == identity,
              cur.drag.gridAccount == drag.gridAccount
            else { return }
            _ = cur.drop(item, drag.joinsNest ? SidebarRowDropZone.at(loc.y, height: tall) : .row)
          }
        })
    }
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? { menuConfiguration() }
    func show(_ source: SidebarSessionSource, env: NativeViewContext) {
      if self.source?.identity != source.identity {
        finishEditing(commit: self.source?.account == source.account)
      }
      (self.source, self.env) = (source, env)
      feed.follow(source) { [weak self] in self?.display($0) }
    }
    override func prepareForReuse() {
      finishEditing()
      feed.cancel()
      (source, row) = (nil, nil)
      super.prepareForReuse()
    }
    private func display(_ next: SessionRow) {
      let prevID = row?.session.id
      row = next
      updateFamilyControl(next)
      actionSurface.accessibilityIdentifier = "session-row-\(next.session.id)"
      check.isHidden = !next.isSelecting
      if next.isSelecting {
        check.image = .sym(next.isChecked ? "checkmark.circle.fill" : "circle")
      }
      face.show(
        next, labels: next.nativeText(next.visibleDetails), now: next.now ?? Date(), env: env)
      guard isStandalone else { return }
      check.tintColor = next.isChecked ? tintColor : .secondaryLabel
      let gutter = !next.family.isNested && disclosure == nil && env.hingePosture == .unavailable
      let lead = gutter ? SessionFamilyMetrics.lead : 0
      line.directionalLayoutMargins = .init(top: 0, leading: lead, bottom: 0, trailing: 0)
      line.semanticContentAttribute = face.semanticContentAttribute
      if next.session.id != prevID || next.inlineRename == nil { removeStandaloneEditor() }
      updateStandaloneHelp()
      face.isAccessibilityElement = next.inlineRename == nil
      face.accessibilityTraits =
        next.isSelecting && next.isChecked ? [.staticText, .selected] : .staticText
      if let rename = next.inlineRename {
        let editor = face.titleEditor ?? makeStandaloneEditor()
        (editor.font, editor.isEnabled) = (face.title.font, env.isEnabled)
        if editor.text != rename.text.value { editor.text = rename.text.value }
      }
    }
    private func makeStandaloneEditor() -> UITextField {
      let editor = face.installTitleEditor(delegate: self)
      editor.addTarget(self, action: #selector(standaloneTextChanged), for: .editingChanged)
      Task { [weak face, weak editor] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(100)))
        if let editor, face?.titleEditor === editor, editor.window != nil {
          editor.becomeFirstResponder()
        }
      }
      return editor
    }
    private func removeStandaloneEditor() {
      guard let editor = face.titleEditor else { return }
      (editor.delegate, face.titleEditor, face.isAccessibilityElement) = (nil, nil, true)
    }
    @objc private func standaloneTextChanged(_ textField: UITextField) {
      if face.titleEditor === textField { row?.inlineRename?.text.value = textField.text ?? "" }
    }
    private func updateStandaloneHelp() {
      guard let row else { return }
      creator?.update(for: row, hovered: hovered) { [weak self] in self?.refreshTooltip() }
      refreshTooltip()
    }
    private func refreshTooltip() {
      guard let row else { return }
      help?.defaultToolTip = SessionRowTooltip.text(
        row.session, info: row.info, now: row.now ?? Date(), family: row.familyDetail,
        creatorTitle: creator?.title)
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
      let btn =
        disclosure
        ?? {
          let ctrl = TouchPrimaryActionButton(type: .system)
          ctrl.onTap { [weak self] in
            if let self, field == nil, case .head(_, let toggle) = self.row?.family { toggle() }
          }
          line.insertArrangedSubview(ctrl, at: 0)
          line.setCustomSpacing(SessionFamilyMetrics.gutterSpacing, after: ctrl)
          ctrl.pinSize(SessionFamilyMetrics.gutter, isStandalone ? SessionFamilyMetrics.gutter : 40)
          disclosure = ctrl
          return ctrl
        }()
      (btn.isEnabled, btn.contentHorizontalAlignment) = (env.isEnabled, .leading)
      (btn.isPointerInteractionEnabled, btn.tintColor) = (true, env.tint(Theme.mutedText))
      SessionRow.configureFamilyDisclosure(btn, sessionID: row.session.id, expanded: expanded)
      btn.applyDirection(env)
      let sym = expanded ? "chevron.down" : "chevron.forward"
      btn.setImage(NativeImage.symbol(sym, pointSize: 9, weight: .semibold), for: .normal)
    }
    func menuConfiguration() -> UIContextMenuConfiguration? {
      guard let identity = source?.identity, field == nil, env.isEnabled else { return nil }
      return .menu { [weak self] in
        guard let self, let row, source?.identity == identity else { return nil }
        return row.menu.nativeMenu(in: env) { [weak self] in
          self?.canPerformAction(for: identity) == true
        }
      }
    }
    private func canPerformAction(for identity: SidebarSessionSource.Identity) -> Bool {
      source?.identity == identity && field == nil && env.isEnabled
    }
    func swipeActions(leading: Bool) -> UISwipeActionsConfiguration? {
      guard let identity = source?.identity, canPerformAction(for: identity), let row else {
        return nil
      }
      let actions = row.menu.swipes(leading: leading).map { item in
        let act = UIContextualAction(style: .normal, title: item.title) { [weak self] _, _, done in
          guard let self, canPerformAction(for: identity), let cur = self.row,
            let swipe = cur.menu.swipes(leading: leading).first(where: {
              $0.symbol == item.symbol && $0.title == item.title
            })
          else {
            done(false)
            return
          }
          swipe.perform()
          done(true)
        }
        (act.image, act.backgroundColor) = (.sym(item.symbol), env.tint(item.tint))
        return act
      }
      return actions.isEmpty ? nil : UISwipeActionsConfiguration(actions: actions)
    }
  }
  extension MobileRecentSessionCell: UITextFieldDelegate {
    @objc func startEditing() {
      guard field == nil, let row, row.beginInlineRename != nil, env.isEnabled else { return }
      if isStandalone {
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
      guard field === textField else { return }
      if isStandalone {
        guard let rename = row?.inlineRename else { return }
        standaloneTextChanged(textField)
        removeStandaloneEditor()
        rename.commit()
      } else {
        finishEditing()
      }
    }
    private func finishEditing(commit: Bool = true) {
      guard !isStandalone, let field else { return }
      (field.delegate, face.titleEditor, isAccessibilityElement) = (nil, nil, true)
      edit.text = field.text ?? ""
      if let (sess, title) = edit.finish(), commit, row?.session.id == sess.id,
        row?.beginInlineRename != nil, env.isEnabled
      {
        row?.menu.actions.rename?(sess, title)
      }
    }
  }
  extension SessionRow: NativeControlConfiguration {
    typealias Control = MobileRecentSessionCell
    typealias Coordinator = Void
    func makeControl(context: Context) -> MobileRecentSessionCell { .init(standalone: true) }
    func refresh(_ cell: MobileRecentSessionCell, context: Context) {
      cell.show(standaloneSource, env: context.environment)
      cell.markSelected(standaloneSelection, env: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control cell: MobileRecentSessionCell, context: Context
    ) -> CGSize? {
      let ideal = cell.standaloneSize
      let wide = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal.width
      return CGSize(width: wide, height: ideal.height)
    }
  }
  final class MobileSessionFaceView: UIView {
    private struct Display: Equatable {
      let labels: SessionRowLabels
      var indicator: SessionActivityContent
      let (shared, harness, env): (Bool, AgentHarnessImageKey?, SidebarTextEnv)
      let (phoneSidebar, trailingHarness, branch): (Bool, Bool, Branch?)
    }
    private struct Branch: Equatable {
      let (continues, rowHeight, color): (Bool, CGFloat, NativeColor)
      init?(_ family: SessionRowFamily, in env: NativeViewContext) {
        guard case .nested(let cont) = family else { return nil }
        (continues, rowHeight) = (cont, max(44, env.font(.body).lineHeight + 18))
        color = env.tint(Theme.mutedText).applyingOpacity(0.4)
      }
    }
    private var connector: CAShapeLayer?
    private let (harness, shared) = (UIImageView(), NativeIcon())
    let (title, indicator) = (UILabel(), SidebarActivityView())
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
    private var (goal, metadata): (MobileSessionCaption?, MobileSessionCaption?) = (nil, nil)
    private var (sizes, display) = (Sizes(), nil as Display?)
    private var accessibilityDescription: SessionRowAccessibilityText?
    private var (fixedDate, liveAge, tracksAge): (Date?, Date?, Bool) = (nil, nil, false)
    private(set) var idealSize = CGSize.zero
    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      configureAccessibility(role: .staticText, isElement: true)
      (title.lineBreakMode, harness.contentMode) = (.byTruncatingTail, .scaleAspectFit)
      addSubviews([title, indicator])
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: SessionRow, labels: SessionRowLabels, now: Date, env: NativeViewContext) {
      let next = Display(
        labels: labels, indicator: SessionActivityContent(row, now: now, in: env),
        shared: row.info.isShared, harness: row.harnessImageKey(in: env), env: SidebarTextEnv(env),
        phoneSidebar: env.hingePosture != .unavailable, trailingHarness: env.isPhoneRecentSession,
        branch: Branch(row.family, in: env))
      accessibilityDescription = row.accessibilityDescription(for: row.visibleDetails)
      fixedDate = row.now
      liveAge =
        if case .age = next.indicator, fixedDate == nil, env.windowIsActive {
          row.session.updatedDate
        } else { nil }
      updateClockRegistration()
      let muted = row.activityMarker == nil && row.quietIndicator == .muted
      indicator.symbol.identify(muted ? "session-row-muted-\(row.session.id)" : nil)
      guard display != next else { return }
      display = next
      let style: UIFont.TextStyle = next.phoneSidebar ? .body : .callout
      let capFont: UIFont = env.font(.caption1)
      title.font = next.labels.unread ? env.font(style, weight: .semibold) : env.font(style)
      title.text = labels.title
      title.textColor =
        labels.muted ? .secondaryLabel : (next.phoneSidebar ? PhoneSidebarStyle.ink : .label)
      goal = captionView(goal, showing: labels.goal, font: capFont)
      metadata = captionView(metadata, showing: labels.metadata, font: capFont)
      applyDirection(env)
      harness.image = next.harness?.image()
      display(harness, when: harness.image != nil)
      shared.show(symbol: next.shared ? "person.2" : nil, pointSize: env.font(.caption2).pointSize)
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
      guard let liveAge, let display, case .age(let prev, let size, let bold) = display.indicator
      else { return }
      let age = RelativeTime.short(liveAge, now: date)
      guard age != prev else { return }
      self.display?.indicator = .age(age, fontSize: size, bold: bold)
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
      let fit = UIView.layoutFittingCompressedSize
      sizes = Sizes(
        title: title.intrinsicContentSize, goal: goal?.systemLayoutSizeFitting(fit) ?? .zero,
        metadata: metadata?.systemLayoutSizeFitting(fit) ?? .zero,
        harness: harness.image?.size ?? .zero, shared: shared.image?.size ?? .zero,
        indicator: indicator.idealSize)
      var size = sizes.content
      if let branch {
        if connector == nil {
          let shape = CAShapeLayer()
          shape.actions = ["path": NSNull(), "strokeColor": NSNull(), "hidden": NSNull()]
          shape.fillColor = nil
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
      .init(width: UIView.noIntrinsicMetric, height: idealSize.height)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard let display else { return }
      let rtl = display.env.rtl
      let inset = display.branch == nil ? 0 : SessionFamilyMetrics.step + SessionFamilyMetrics.lead
      let trail = max(inset, bounds.width - sizes.trailingWidth)
      let hOff = display.trailingHarness ? max(inset, trail - sizes.leadingWidth) : inset
      func center(_ view: UIView, _ off: CGFloat, _ size: CGSize) {
        view.frame = bounds.hSlot(
          off, min(size.width, max(0, bounds.width - off)), size.height, rtl: rtl)
      }
      center(harness, hOff, sizes.harness)
      center(shared, trail, sizes.shared)
      center(indicator, max(inset, bounds.width - sizes.indicator.width), sizes.indicator)
      let lead = display.trailingHarness ? inset : inset + sizes.leadingWidth
      let wide = max(0, trail - inset - sizes.leadingWidth - (sizes.trailingWidth > 0 ? 4 : 0))
      var top = bounds.midY - sizes.labelsHeight / 2
      for (view, size) in [(title, sizes.title), (goal, sizes.goal), (metadata, sizes.metadata)] {
        guard let view else { continue }
        let span = min(wide, max(0, bounds.width - lead))
        let xPos = rtl ? bounds.maxX - lead - span : bounds.minX + lead
        view.frame = CGRect(x: xPos, y: top, width: span, height: size.height)
        top += size.height + 1
      }
      titleEditor?.frame = title.frame
      guard let branch = display.branch else { return }
      let mark: UIView = harness.image == nil ? title : harness
      let over = max(0, (branch.rowHeight - bounds.height) / 2)
      let span = SessionFamilyMetrics.connectorEnd - SessionFamilyMetrics.connectorX
      let rect = CGRect(
        x: SessionFamilyMetrics.connectorX, y: bounds.minY - over, width: span,
        height: bounds.height + 2 * over)
      let xform =
        rtl
        ? CGAffineTransform(translationX: bounds.maxX, y: 0).scaledBy(x: -1, y: 1)
        : CGAffineTransform(translationX: bounds.minX, y: 0)
      let turn = mark.convert(mark.bounds, to: self).midY - rect.minY
      connector?.path = SessionFamilyConnector(
        turn: turn, continues: branch.continues, cornerRadius: SessionFamilyMetrics.connectorRadius
      ).path(in: rect, transform: xform)
    }
    func installTitleEditor(delegate: any UITextFieldDelegate) -> UITextField {
      let editor = UITextField()
      (editor.delegate, editor.font, editor.returnKeyType) = (delegate, title.font, .done)
      editor.placeholder = sloc("Title")
      editor.accessibilityIdentifier = "session-row-rename-field"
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
      var leadingWidth: CGFloat { harness.width > 0 ? harness.width + Space.small : 0 }
      var trailingWidth: CGFloat {
        shared.width + indicator.width
          + (shared.width > 0 && indicator.width > 0 ? Space.extraSmall : 0)
      }
      var content: CGSize {
        let textW = max(title.width, goal.width, metadata.width)
        let wide = leadingWidth + textW + (trailingWidth > 0 ? trailingWidth + 4 : 0)
        return CGSize(
          width: wide, height: max(labelsHeight, harness.height, shared.height, indicator.height))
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
        let next = Timer(
          timeInterval: 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        next.tolerance = 4
        RunLoop.main.add(next, forMode: .common)
        timer = next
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
    private let (symbol, label) = (NativeIcon(), NativeLabel("", secondary: true, lines: 1))
    override init(frame: CGRect) {
      super.init(frame: frame)
      (alignment, spacing) = (.center, Space.tiny)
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
