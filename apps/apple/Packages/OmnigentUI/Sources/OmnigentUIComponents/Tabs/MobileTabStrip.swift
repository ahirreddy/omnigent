#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit
  extension TabReorderDrag {
    @MainActor func dragItem() -> UIDragItem {
      let prov = NSItemProvider()
      prov.register(self)
      let item = UIDragItem(itemProvider: prov)
      item.localObject = self
      return item
    }
  }
  enum TabStripIndex {
    static func deduplicated(_ next: [TabItemState]) -> (map: [String: TabItemState], ids: [String]) {
      var seen: [String: TabItemState] = [:]
      let ids = next.compactMap { tab -> String? in
        guard seen[tab.id] == nil else { return nil }
        seen[tab.id] = tab
        return tab.id
      }
      return (seen, ids)
    }
  }
  extension UICollectionViewDiffableDataSource where SectionIdentifierType == Int, ItemIdentifierType == String {
    func tabDropMatch(_ items: [UIDragItem], scope: UUID, at dst: IndexPath?) -> (item: UIDragItem, from: String, to: String)? {
      guard items.count == 1, let item = items.first, let drag = item.localObject as? TabReorderDrag,
        let from = TabReorderDrag.source(in: [drag], scope: scope), let dst, let to = itemIdentifier(for: dst)
      else { return nil }
      return (item, from, to)
    }
    func tabDropProposal(_ items: [UIDragItem], scope: UUID, at dst: IndexPath?, canMove: (String, String) -> Bool) -> UICollectionViewDropProposal {
      let ok = tabDropMatch(items, scope: scope, at: dst).map { canMove($0.from, $0.to) } == true
      return ok ? .init(operation: .move, intent: .insertAtDestinationIndexPath) : .init(operation: .cancel)
    }
    func tabPerformDrop(_ coord: any UICollectionViewDropCoordinator, scope: UUID, move: (String, String) -> Bool) {
      guard let dst = coord.destinationIndexPath, let hit = tabDropMatch(coord.items.map(\.dragItem), scope: scope, at: dst), move(hit.from, hit.to) else { return }
      coord.drop(hit.item, toItemAt: dst)
    }
    func tabMenuConfig(at paths: [IndexPath], _ make: @escaping @MainActor (String) -> [TabMenuEntry]) -> UIContextMenuConfiguration? {
      guard paths.count == 1, let id = paths.first.flatMap(itemIdentifier(for:)) else { return nil }
      return .menu { MobileTabMenu.menu(make(id)) }
    }
  }
  final class MobileTabStripList: UICollectionView, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    private(set) var group: TabStripGroup?
    private var env: TabCtx = .init()
    private var (ordered, tabs): ([String], [String: TabItemState]) = ([], [:])
    private var widths = (selected: TabMetrics.maxWidth, other: TabMetrics.maxWidth)
    private var (measuredWidth, revealSel, didReveal): (CGFloat?, Bool, Bool) = (nil, false, false)
    private let fade = TabOverflowFadeMask()
    private typealias Source = UICollectionViewDiffableDataSource<Int, String>
    private lazy var source = Source(collectionView: self) { [weak self] col, path, id in
      let cell = col.dequeueReusableCell(withReuseIdentifier: "Tab", for: path)
      self?.configure(cell, id: id)
      return cell
    }
    init(pinned _: Bool = false) {
      let lay = StripLayout()
      (lay.scrollDirection, lay.minimumLineSpacing, lay.minimumInteritemSpacing) = (.horizontal, TabMetrics.spacing, 0)
      super.init(frame: .zero, collectionViewLayout: lay)
      (backgroundColor, contentInsetAdjustmentBehavior, allowsSelection, dragInteractionEnabled) = (.clear, .never, false, true)
      (showsHorizontalScrollIndicator, showsVerticalScrollIndicator) = (false, false)
      (delegate, dragDelegate, dropDelegate) = (self, self, self)
      register(MobileTabStripCell.self, forCellWithReuseIdentifier: "Tab")
      _ = source
      let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
      (tap.numberOfTapsRequired, tap.delegate) = (2, self)
      addGestureRecognizer(tap)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func update(_ next: TabStripGroup, env: TabCtx) {
      let (oldSel, tabsChg, cmpChg) = (group?.section.activeID.flatMap { tabs[$0]?.id }, group?.tabs != next.tabs, self.env.usesPhoneTabMenu != env.usesPhoneTabMenu)
      (group, self.env) = (next, env)
      if isScrollEnabled == next.pinned { isScrollEnabled = !next.pinned }
      if tabsChg {
        let (seen, nextIDs) = TabStripIndex.deduplicated(next.tabs)
        tabs = seen
        if nextIDs != ordered {
          ordered = nextIDs
          // Apply after releasing writes to tabs/ordered so synchronous cell configuration cannot trigger an exclusivity conflict.
          source.apply(tabSnap(nextIDs), animatingDifferences: false)
          measuredWidth = nil
        }
      }
      let sel = next.section.activeID.flatMap { tabs[$0]?.id }
      if !next.pinned && (sel != oldSel || cmpChg) { (measuredWidth, revealSel) = (nil, sel != nil) }
      updateWidths()
      for path in indexPathsForVisibleItems { if let id = source.itemIdentifier(for: path), let cell = cellForItem(at: path) { configure(cell, id: id) } }
      if revealSel { setNeedsLayout() }
    }
    private func updateWidths() {
      guard measuredWidth != bounds.width, let group, bounds.width > 0 else { return }
      measuredWidth = bounds.width
      let hasSel = group.section.activeID.map { tabs[$0] != nil } == true
      widths = group.pinned ? (TabMetrics.pinnedWidth, TabMetrics.pinnedWidth) : TabStrip.widths(available: bounds.width, count: ordered.count, includesSelected: hasSel, compact: env.usesPhoneTabMenu)
      collectionViewLayout.invalidateLayout()
    }
    override func layoutSubviews() {
      updateWidths()
      super.layoutSubviews()
      if revealSel, bounds.width > 0, bounds.height > 0, window != nil,
        let id = group?.section.activeID, let path = source.indexPath(for: id), let item = layoutAttributesForItem(at: path)
      {
        revealSel = false
        let dist = max(bounds.minX - item.frame.minX, item.frame.maxX - bounds.maxX)
        if dist > 0.5 { scrollToItem(at: path, at: [], animated: didReveal && !env.accessibilityReduceMotion && dist <= bounds.width) }
        didReveal = true
      }
      fade.update(self)
    }
    func collectionView(_ col: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt path: IndexPath) -> CGSize {
      CGSize(width: source.itemIdentifier(for: path) == group?.section.activeID ? widths.selected : widths.other, height: TabMetrics.height)
    }
    private func configure(_ cell: UICollectionViewCell, id: String) {
      guard let group, let tab = tabs[id], let cell = cell as? MobileTabStripCell else { return }
      let (sel, shown) = group.section.tabHighlight(tab)
      cell.show(tab, selected: sel, shown: shown, offersModes: !env.usesPhoneTabMenu && group.section.actions.setViewMode != nil, env: env)
      cell.perform = { [weak self] id, act in
        guard let self, let tab = tabs[id], let acts = self.group?.section.actions else { return }
        switch act {
        case .select: acts.select(id)
        case .close: if tab.isClosable && !tab.isPinned { acts.close(id) }
        case .mode(let mode): if tab.viewMode != nil && !tab.isPinned { acts.setViewMode?(id, mode) }
        }
      }
      cell.commands = { [weak self] id in MobileTabMenu.accessible(self?.entries(for: id) ?? []) }
    }
    func entries(for id: String) -> [TabMenuEntry] {
      guard let group, let tab = tabs[id] else { return [] }
      return group.section.contextMenu(for: tab, right: !group.pinned && id != ordered.last).commands(copy: env.copyWithConfirmation)
    }
    @objc private func doubleTap() { group?.section.actions.newTab() }
    func gestureRecognizer(_ rec: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      group?.pinned == false && indexPathForItem(at: touch.location(in: self)) == nil
    }
    func collectionView(_ col: UICollectionView, itemsForBeginning ses: any UIDragSession, at path: IndexPath) -> [UIDragItem] {
      guard let tab = source.itemIdentifier(for: path), let group,
        let cell = cellForItem(at: path) as? MobileTabStripCell, !cell.isAccessory(at: ses.location(in: cell))
      else { return [] }
      return [TabReorderDrag(scope: group.scope, tab: tab).dragItem()]
    }
    func collectionView(_ col: UICollectionView, dragSessionIsRestrictedToDraggingApplication ses: any UIDragSession) -> Bool { true }
    func collectionView(_ col: UICollectionView, dropSessionDidUpdate ses: any UIDropSession, withDestinationIndexPath dst: IndexPath?) -> UICollectionViewDropProposal {
      guard let group else { return .init(operation: .cancel) }
      return source.tabDropProposal(ses.items, scope: group.scope, at: dst) {
        TabsState(tabs: group.section.tabs).overviewMoveIndex(for: $0, onto: $1) != nil
      }
    }
    func collectionView(_ col: UICollectionView, performDropWith coord: any UICollectionViewDropCoordinator) {
      guard let group else { return }
      source.tabPerformDrop(coord, scope: group.scope) { from, to in
        TabsState(tabs: group.section.tabs).overviewMoveIndex(for: from, onto: to) != nil && group.section.moveDroppedTab(from, to)
      }
    }
    func collectionView(_ col: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
      source.tabMenuConfig(at: paths) { [weak self] id in self?.entries(for: id) ?? [] }
    }
    private final class StripLayout: UICollectionViewFlowLayout {
      override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
    }
  }
  final class MobileTabStripCell: UICollectionViewCell {
    enum Action {
      case select, close
      case mode(SessionViewMode)
    }
    private let (select, face) = (TouchPrimaryActionButton(type: .custom), TabFaceView())
    private var badge: TabPaneBadgeLabel?
    private var (close, modes): (TouchPrimaryActionButton?, TabModeSwitchView?) = (nil, nil)
    var perform: ((String, Action) -> Void)?
    var commands: ((String) -> [TabMenuEntry.Item])?
    private var (hovered, display, env): (Bool, Display?, TabCtx) = (false, nil, .init())
    private struct Display: Equatable {
      let tab: TabItemState
      let (selected, shown, offersModes, compact): (Bool, Bool, Bool, Bool)
      let (appearance, help): (TabThemeAppearance, String)
    }
    override init(frame: CGRect) {
      super.init(frame: frame)
      select.isPointerInteractionEnabled = true
      select.onTap { [weak self] in if let id = self?.display?.tab.id { self?.perform?(id, .select) } }
      contentView.addSubviews([select, face])
      contentView.onHover { [weak self] inside in self?.setHovered(inside) }
      select.accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let id = display?.tab.id else { return [] }
        return MobileTabMenu.customActions(commands?(id) ?? []) { [weak self] in self?.display?.tab.id == id }
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func prepareForReuse() {
      super.prepareForReuse()
      (display, hovered, accessibilityElements, perform, commands) = (nil, false, nil, nil, nil)
    }
    func setHovered(_ inside: Bool) {
      guard hovered != inside else { return }
      hovered = inside
      updateMarks()
    }
    func isAccessory(at point: CGPoint) -> Bool {
      ([close, modes] as [UIView?]).contains { $0.map { !$0.isHidden && $0.frame.contains(point) } == true }
    }
    func show(_ tab: TabItemState, selected: Bool, shown: Bool, offersModes: Bool, env: TabCtx) {
      self.env = env
      let live = selected ? env.tabStatusDetails?.detail(of: tab.id) : nil
      let next = Display(tab: tab, selected: selected, shown: shown, offersModes: offersModes, compact: env.usesPhoneTabMenu, appearance: TabThemeAppearance(env), help: tab.tabHelp(liveStatus: live))
      guard display != next else { return }
      if tab.id != display?.tab.id { hovered = false }
      (display, select.toolTip) = (next, next.help)
      tab.tabA11y(on: select, sel: selected, shown: shown, live: live, role: .button)
      if !tab.isPinned && offersModes, let mode = tab.viewMode {
        let ctrls = contentView.ensure(&modes) {
          TabModeSwitchView { [weak self] side in if let id = self?.display?.tab.id { self?.perform?(id, .mode(side)) } }
        }
        ctrls.isHidden = false
        ctrls.show(mode, in: env)
      } else {
        modes?.isHidden = true
      }
      updateMarks()
    }
    private func updateMarks() {
      guard let dis = display else { return }
      let tab = dis.tab
      TabPaneBadgeLabel.sync(&badge, tab.paneNumber, in: contentView, 11)
      let wantClose = face.show(tab, sel: dis.selected, shown: dis.shown, hov: hovered, showsIcon: modes?.isHidden != false, env: env)
      if wantClose && !dis.compact {
        let btn = contentView.ensure(&close) {
          TouchPrimaryActionButton(type: .system).tabWith { btn in
            (btn.isPointerInteractionEnabled, btn.toolTip, btn.tintColor) = (true, TabItemState.closeHelp, .secondaryLabel)
            btn.setImage(.sym("xmark", 10, .bold), for: .normal)
            btn.onTap { [weak self] in if let id = self?.display?.tab.id { self?.perform?(id, .close) } }
          }
        }
        btn.isHidden = false
        btn.tabCloseA11y(id: tab.id, title: tab.displayTitle)
      } else {
        close?.isHidden = true
      }
      let (fill, rad, brd) = (dis.compact ? UIColor.secondarySystemFill : env.tint(.surface), dis.compact ? TabMetrics.height / 2 : Theme.Radius.small, env.tint(.border))
      select.setSurface(background: hovered ? env.tint(.hover) : .clear, cornerRadius: rad, continuous: false)
      let bgCol = dis.selected ? fill : (dis.shown ? fill.withAlphaComponent(0.5) : .clear)
      contentView.setSurface(background: bgCol, border: dis.shown ? brd.withAlphaComponent(0.6) : brd, borderWidth: dis.selected || dis.shown ? 0.5 : 0, cornerRadius: rad, continuous: false)
      let modeEls = modes?.isHidden == false ? modes?.accessibilityButtons ?? [] : []
      let closeEls: [UIView] = close?.isHidden == false ? [close].compactMap(\.self) : []
      accessibilityElements = [select as UIView] + modeEls + closeEls
      setNeedsLayout()
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard let dis = display else { return }
      let full = contentView.bounds
      select.frame = full
      let closeW = close?.isHidden == false ? TabMetrics.touchTarget : 0
      TabStripItemFrames.layout(in: full, pin: dis.tab.isPinned, rtl: isLayoutRightToLeft, badge: (badge, 6), mode: modes?.isHidden == false ? modes : nil, close: (close, closeW, full.height, 0), face: face, faceH: full.height)
    }
  }
  private final class MobileLauncherButton: UIButton {
    override func accessibilityActivate() -> Bool {
      guard isEnabled, !isHidden, window != nil else { return false }
      performPrimaryAction()
      return true
    }
  }
  final class MobileTabStripControls: NativeLayoutView {
    private let (primary, pane, more) = (NativeSlot(), NativeSlot(), NativeSlot())
    private let (overview, issue) = (TabOverviewMenu.makeButton(), NativeIcon(symbol: "exclamationmark.triangle"))
    private var (primaryKind, rtl): (Primary?, Bool) = (nil, false)
    private var launcherEntries: () -> [TabMenuEntry] = { [] }
    private var moreEntries: @MainActor () -> [TabMenuEntry] = { [] }
    private lazy var moreButton: ContentAction = {
      let button = contentMenu("More", in: .init()) { [weak self] in
        self?.moreEntries() ?? []
      }
      button.tintColor = .label
      button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15)
      button.isPointerInteractionEnabled = true
      button.a11y(id: "header-session-menu")
      return button
    }()
    private enum Primary { case launcher, create, switcher }
    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubviews([primary, pane, overview, more, issue])
      issue.configureAccessibility(id: "tab-issue", isElement: true)
    }
    func show(_ model: TabStripControls, in ctx: TabCtx, open: @escaping @MainActor () -> Void, arrange: (@MainActor () -> Void)?) {
      let moreOn = model.usesMoreMenu
      (rtl, primary.isHidden, more.isHidden) = (ctx.isRightToLeft, moreOn, !moreOn)
      (overview.isHidden, pane.isHidden, issue.isHidden) = (moreOn || model.showsTabSwitcher, moreOn || (arrange ?? model.actions.toggleSplit) == nil, moreOn || model.state.issue == nil)
      if moreOn {
        moreEntries = { PhoneSessionMenu(items: model.session).entries(in: ctx) { model.workspaceMenu(in: ctx, open: open, arrange: arrange) } }
        moreButton.tintColor = .label
        moreButton.isEnabled = ctx.isEnabled
        moreButton.accessibilityLabel = ctx.locale.loc("More")
        moreButton.a11y(id: "header-session-menu", value: model.session?.state.header.title)
        if more.content !== moreButton { more.content = moreButton }
      } else {
        showPrimary(model, in: ctx)
        if !pane.isHidden, let spec = model.paneButton(arrange: arrange, loc: ctx.locale) {
          let btn = pane.content as? ContentAction ?? ContentAction(spec.label, symbol: spec.symbol, iconOnly: true, in: ctx, action: spec.run)
          btn.configureAccessibility(id: spec.id, label: spec.label)
          btn.configuration?.image = NativeImage.sym(spec.symbol)
          (btn.toolTip, btn.isEnabled, pane.content, btn.invoke) = (spec.help, ctx.isEnabled, btn, spec.run)
        }
        if !overview.isHidden { TabOverviewMenu.configure(overview, state: model.state, actions: model.actions, showAll: open, locale: ctx.locale) }
        issue.configureAccessibility(label: model.state.issue, help: model.state.issue)
        issue.tintColor = ctx.tint(Theme.warning)
      }
      requestLayout()
    }
    private func showPrimary(_ model: TabStripControls, in ctx: TabCtx) {
      if model.showsTabSwitcher {
        let src = TabSwitcherButton(state: model.state, actions: model.actions)
        if primaryKind == .switcher, let btn = primary.content { src.update(btn, in: ctx) } else { primary.content = src.makeView(in: ctx) }
        primaryKind = .switcher
        (primary.content as? UIButton)?.menu = MobileTabMenu.menu([.action(.init(title: "New Tab", symbol: "plus", run: model.actions.newTab))] + model.additionalActions(in: ctx))
      } else if let entries = model.actions.newTabEntries(store: ctx.settingsDefaults, locale: ctx.locale) {
        launcherEntries = entries
        let btn = (primaryKind == .launcher ? primary.content as? UIButton : nil) ?? MobileLauncherButton(type: .system).tabWith { ctrl in
          ctrl.setImage(.sym("plus", 13, .medium), for: .normal)
          (ctrl.tintColor, ctrl.accessibilityIdentifier, ctrl.showsMenuAsPrimaryAction, ctrl.isPointerInteractionEnabled) = (.secondaryLabel, "tab-new", true, true)
          ctrl.menu = UIMenu.deferred { [weak self] in MobileTabMenu.elements(self?.launcherEntries() ?? []) }
        }
        (primary.content, primaryKind, btn.isEnabled, btn.accessibilityLabel) = (btn, .launcher, ctx.isEnabled, ctx.locale.loc("New tab"))
      } else {
        if primaryKind == .create, let btn = primary.content as? ContentAction {
          (btn.invoke, btn.isEnabled) = (model.actions.newTab, ctx.isEnabled)
        } else {
          let btn = ContentAction("New tab", symbol: "plus", iconOnly: true, in: ctx, action: model.actions.newTab)
          btn.explain("New tab (Command-T)")
          primary.content = btn.named("tab-new")
        }
        primaryKind = .create
      }
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: subviews.lazy.filter { !$0.isHidden }.reduce(CGFloat.zero) { $0 + ($1 === issue ? 20 : TabMetrics.touchTarget) }, height: TabMetrics.touchTarget)
    }
    override func arrange(in rect: CGRect) {
      var off: CGFloat = 0
      for sub in subviews where !sub.isHidden {
        let wid = sub === issue ? 20 : TabMetrics.touchTarget
        sub.place(x: rtl ? rect.maxX - off - wid : rect.minX + off, y: rect.minY, width: wid, height: rect.height)
        off += wid
      }
    }
  }
  extension TabStripControls {
    fileprivate func workspaceMenu(in ctx: TabCtx, open: @escaping @MainActor () -> Void, arrange: (@MainActor () -> Void)?) -> [TabMenuEntry] {
      let isCompactPhone = UIDevice.current.userInterfaceIdiom == .phone && !ctx.usesVerticalSessionToolbar
      let count = isCompactPhone
        ? state.tabs.filter { !$0.isExcludedFromPhoneSwitcher }.count
        : state.tabs.count
      var list: [TabMenuEntry] = []
      if !isCompactPhone {
        list.append(.action(.init(title: "Show All Tabs (\(count))", symbol: "square.on.square", identifier: "tab-switcher", run: open)))
      }
      if let spec = paneButton(arrange: arrange, loc: ctx.locale) { list.append(.action(.init(title: spec.label, symbol: spec.symbol, identifier: spec.id, run: spec.run))) }
      if let issue = state.issue { list.append(.action(.init(title: issue, symbol: "exclamationmark.triangle", enabled: false, run: {}))) }
      if let sel = state.selected, !isCompactPhone || sel.isClosable {
        list.append(.submenu("Tab Actions", state.tabContextMenu(for: sel, actions: actions).commands(copy: ctx.copyWithConfirmation), symbol: "rectangle.on.rectangle"))
      }
      if isCompactPhone {
        if session == nil && list.isEmpty {
          list.append(.action(.init(title: "Show All Tabs (\(count))", symbol: "square.on.square", identifier: "tab-switcher", run: open)))
        }
        return list
      }
      return list + additionalActions(in: ctx)
    }
  }
#endif
