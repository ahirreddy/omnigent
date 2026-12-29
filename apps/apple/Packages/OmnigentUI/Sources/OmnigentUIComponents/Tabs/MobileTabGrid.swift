#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  public import OmnigentPlatform
  public import UIKit
  extension TabItemState {
    /// Tasks and Agents have dedicated slots in the phone bottom bar rather than the tab switcher.
    var isExcludedFromPhoneSwitcher: Bool { kind == .tasks || kind == .agents }
  }
  struct TabGridOverview: NativeControlConfiguration {
    let (state, actions, dismiss): (TabsState, TabActions, @MainActor () -> Void)
    typealias Control = MobileTabOverviewController
    typealias Coordinator = Void
    func makeControl(context: Context) -> Control { Control() }
    func refresh(_ ctrl: Control, context: Context) { ctrl.show(self, env: context.environment) }
    @discardableResult func move(_ src: String, onto dst: String) -> Bool { state.tabReorder(src, onto: dst, using: actions) }
  }
  final class MobileTabOverviewController: UIViewController, UICollectionViewDelegateFlowLayout, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    typealias Source = UICollectionViewDiffableDataSource<Int, String>
    private static func glassBar() -> UIVisualEffectView {
      UIVisualEffectView(effect: UIGlassEffect(style: .regular)).tabWith { $0.cornerConfiguration = .capsule() }
    }
    private let list = UICollectionView(frame: .zero, collectionViewLayout: MobileTabGridLayout())
    private let (hdr, ftr, countLbl, scope) = (glassBar(), glassBar(), UILabel(), UUID())
    private let (addBtn, doneBtn) = (TouchPrimaryActionButton(type: .system), TouchPrimaryActionButton(type: .system))
    private var (field, empty, searchCoord, pres): (UISearchTextField?, UIContentUnavailableView?, SearchField.Coordinator?, TabGridOverview?) = (nil, nil, nil, nil)
    private var (env, index, tabs, ordered, locale) = (TabCtx(), TabOverviewSearchIndex(), [String: TabItemState](), [String](), nil as Locale?)
    private var (didOpen, isClosing) = (false, false)
    private weak var zoomOrig: MobileTabPicture?
    private var (zoomSnap, zoomAnim): (MobileTabPicture?, UIViewPropertyAnimator?) = (nil, nil)
    private lazy var source = Source(collectionView: list) { [weak self] col, path, id in
      let cell = col.dequeueReusableCell(withReuseIdentifier: "Tab", for: path)
      if let self, let card = cell as? MobileTabGridCell { configure(card, id: id) }
      return cell
    }
    override func viewDidLoad() {
      super.viewDidLoad()
      (view.backgroundColor, view.accessibilityIdentifier, view.accessibilityContainerType, view.accessibilityViewIsModal) = (.systemGroupedBackground, "tab-overview-sheet", .semanticGroup, true)
      (list.backgroundColor, list.keyboardDismissMode, list.alwaysBounceVertical, list.allowsFocus, list.selectionFollowsFocus, list.dragInteractionEnabled, list.contentInsetAdjustmentBehavior) = (.clear, .interactive, true, true, false, true, .never)
      (list.delegate, list.dragDelegate, list.dropDelegate) = (self, self, self)
      list.register(MobileTabGridCell.self, forCellWithReuseIdentifier: "Tab")
      _ = source
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self], action: #selector(textSizeChanged))
      let val = NativeValue(get: { [weak self] in self?.index.query ?? "" }, set: { [weak self] in if let self, let pres, index.setQuery($0) { refresh(pres, changed: true) } })
      let search = SearchField("Search tabs", text: val, identifier: "tab-overview-search") { [weak self] in
        if let self, !index.query.trimmed.isEmpty, let top = index.matches.first { open(top.id) }
      }
      let coord = search.makeCoordinator()
      let txt = search.makeTextField(delegate: coord)
      (searchCoord, field, txt.backgroundColor, txt.borderStyle, txt.background) = (coord, txt, .clear, .none, nil)
      view.addSubviews([list, hdr, ftr])
      hdr.contentView.addSubview(txt)
      ftr.contentView.addSubviews([addBtn, countLbl, doneBtn])
      for sub in [list, hdr, ftr, txt, addBtn, countLbl, doneBtn] as [UIView] { sub.translatesAutoresizingMaskIntoConstraints = false }
      (addBtn.accessibilityIdentifier, doneBtn.accessibilityIdentifier) = ("tab-overview-new", "tab-overview-done")
      addBtn.setImage(.sym("plus"), for: .normal)
      addBtn.setPreferredSymbolConfiguration(.init(textStyle: .title3), forImageIn: .normal)
      addBtn.onTap { [weak self] in self?.finishWith { $0.actions.newTab() } }
      doneBtn.onTap { [weak self] in self?.done() }
      let head = UIFont.preferredFont(forTextStyle: .headline)
      (countLbl.font, countLbl.adjustsFontForContentSizeCategory, countLbl.textAlignment, countLbl.lineBreakMode) = (head, true, .center, .byTruncatingTail)
      doneBtn.titleLabel?.font = head
      doneBtn.titleLabel?.adjustsFontForContentSizeCategory = true
      let safe = view.safeAreaLayoutGuide
      let btns = [addBtn, doneBtn].flatMap {
        [$0.centerYAnchor.tabPin(countLbl.centerYAnchor), $0.heightAnchor.constraint(lessThanOrEqualTo: ftr.heightAnchor), $0.widthAnchor.tabMin(44), $0.heightAnchor.tabMin(44)]
      }
      NSLayoutConstraint.activate(btns + [
        list.topAnchor.tabPin(view.topAnchor), list.bottomAnchor.tabPin(view.bottomAnchor),
        list.leadingAnchor.tabPin(view.leadingAnchor), list.trailingAnchor.tabPin(view.trailingAnchor),
        hdr.leadingAnchor.tabPin(safe.leadingAnchor, 16), hdr.trailingAnchor.tabPin(safe.trailingAnchor, -16),
        hdr.topAnchor.tabPin(safe.topAnchor, Space.small), hdr.heightAnchor.tabEq(44),
        txt.leadingAnchor.tabPin(hdr.leadingAnchor, 10), txt.trailingAnchor.tabPin(hdr.trailingAnchor, -10),
        txt.centerYAnchor.tabPin(hdr.centerYAnchor), txt.heightAnchor.tabEq(36),
        ftr.leadingAnchor.tabPin(safe.leadingAnchor, 16), ftr.trailingAnchor.tabPin(safe.trailingAnchor, -16),
        ftr.bottomAnchor.tabPin(view.keyboardLayoutGuide.topAnchor, -8), ftr.heightAnchor.tabMin(48),
        countLbl.centerYAnchor.tabPin(ftr.centerYAnchor), countLbl.topAnchor.tabPin(ftr.topAnchor, 8), countLbl.centerXAnchor.tabPin(safe.centerXAnchor),
        countLbl.leadingAnchor.constraint(greaterThanOrEqualTo: addBtn.trailingAnchor, constant: 4),
        countLbl.trailingAnchor.constraint(lessThanOrEqualTo: doneBtn.leadingAnchor, constant: -4),
        addBtn.leadingAnchor.tabPin(ftr.leadingAnchor, 6), doneBtn.trailingAnchor.tabPin(ftr.trailingAnchor, -12),
      ])
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let safe = view.safeAreaInsets
      let topInset = hdr.frame.maxY > 0 ? hdr.frame.maxY + 8 : safe.top + 60
      let bottomInset = ftr.frame.minY > 0 ? max(view.bounds.height - ftr.frame.minY + 12, safe.bottom + 64) : safe.bottom + 64
      let nextInset = UIEdgeInsets(top: topInset, left: safe.left, bottom: bottomInset, right: safe.right)
      if list.contentInset != nextInset {
        let wasAtTop = !didOpen && abs(list.contentOffset.y + list.contentInset.top) < 1
        list.contentInset = nextInset
        list.verticalScrollIndicatorInsets = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        if wasAtTop { list.contentOffset.y = -topInset }
      }
    }
    @objc private func textSizeChanged() { list.collectionViewLayout.invalidateLayout() }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      guard !didOpen, let pres else {
        view.alpha = 1
        return
      }
      didOpen = true
      view.layoutIfNeeded()
      (list.collectionViewLayout as? MobileTabGridLayout)?.openingTabID = nil
      list.collectionViewLayout.invalidateLayout()
      if let sel = pres.state.selectedID, tabs[sel] != nil {
        zoom(id: sel, opening: true) {}
      } else {
        fade(opening: true) {}
      }
    }
    isolated deinit {
      zoomAnim?.stopAnimation(true)
      zoomOrig?.isHidden = false
      zoomSnap?.removeFromSuperview()
    }
    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      cancelZoom()
    }
    private var excludesBottomBarTabs: Bool {
      traitCollection.userInterfaceIdiom == .phone && !env.usesVerticalSessionToolbar
    }
    private func displayedTabs(from all: [TabItemState]) -> [TabItemState] {
      excludesBottomBarTabs ? all.filter { !$0.isExcludedFromPhoneSwitcher } : all
    }
    func show(_ next: TabGridOverview, env: TabCtx) {
      loadViewIfNeeded()
      (self.env, pres) = (env, next)
      refresh(next, changed: index.setTabs(displayedTabs(from: next.state.tabs)))
    }
    private func refresh(_ next: TabGridOverview, changed: Bool) {
      let pool = displayedTabs(from: next.state.tabs)
      let matches = index.matches
      if changed || tabs.isEmpty != matches.isEmpty {
        let (seen, nextIDs) = TabStripIndex.deduplicated(matches)
        tabs = seen
        if nextIDs != ordered {
          ordered = nextIDs
          source.apply(tabSnap(nextIDs), animatingDifferences: didOpen && !env.accessibilityReduceMotion)
        }
      }
      if !didOpen, let lay = list.collectionViewLayout as? MobileTabGridLayout {
        lay.openingTabID = next.state.selectedID.flatMap { tabs[$0] != nil && $0 != ordered.first ? $0 : nil }
      }
      for case let cell as MobileTabGridCell in list.visibleCells { if let id = cell.tabID, tabs[id] != nil { configure(cell, id: id) } }
      let (loc, query, total) = (env.locale, index.query, pool.count)
      let langChg = locale != loc
      locale = loc
      if langChg {
        addBtn.accessibilityLabel = loc.loc("New Tab")
        field?.placeholder = loc.loc("Search tabs")
        doneBtn.setTitle(loc.loc("Done"), for: .normal)
      }
      let lbl = query.trimmed.isEmpty ? (total == 1 ? loc.loc("1 Tab") : loc.loc("\(total) Tabs")) : loc.loc("\(matches.count) of \(total) Tabs")
      if lbl != countLbl.text { countLbl.text = lbl }
      field?.isEnabled = env.isEnabled
      (addBtn.isEnabled, doneBtn.isEnabled) = (env.isEnabled, env.isEnabled)
      let canReopen = next.actions.reopenClosed != nil && !next.state.recentlyClosed.isEmpty
      if (addBtn.menu != nil) != canReopen || (langChg && canReopen) {
        let act = UIAction(title: loc.loc("Reopen Closed Tab"), image: .sym("arrow.uturn.backward")) { [weak self] _ in
          guard let self, let pres, !pres.state.recentlyClosed.isEmpty, let run = pres.actions.reopenClosed else { return }
          finishWith { _ in run() }
        }
        addBtn.menu = canReopen ? UIMenu(children: [act]) : nil
      }
      if !query.isEmpty && matches.isEmpty {
        var cfg = UIContentUnavailableConfiguration.search()
        cfg.text = loc.loc("No Results for “\(query)”")
        if let empty { empty.configuration = cfg } else {
          let holder = UIContentUnavailableView(configuration: cfg)
          holder.translatesAutoresizingMaskIntoConstraints = false
          view.insertSubview(holder, aboveSubview: list)
          NSLayoutConstraint.activate([
            holder.topAnchor.tabPin(list.topAnchor), holder.bottomAnchor.tabPin(list.bottomAnchor),
            holder.leadingAnchor.tabPin(list.leadingAnchor), holder.trailingAnchor.tabPin(list.trailingAnchor),
          ])
          empty = holder
        }
      } else { detachView(&empty) }
    }
    private func configure(_ cell: MobileTabGridCell, id: String) {
      guard let tab = tabs[id] else { return }
      cell.apply(tab, selected: pres?.state.selectedID == id, env: env)
      cell.open = { [weak self] in if self?.tabs[id] != nil { self?.open(id) } }
      cell.close = { [weak self] in
        guard let self, tabs[id]?.isClosable == true else { return }
        env.tabPreviewCapture?.forget(id)
        pres?.actions.close(id)
      }
      cell.accessibleCommands = { [weak self] in MobileTabMenu.accessible(self?.entries(for: id) ?? []) }
    }
    override func accessibilityPerformEscape() -> Bool {
      done()
      return true
    }
    private func done() {
      if let sel = pres?.state.selectedID, tabs[sel] != nil {
        open(sel)
      } else {
        closeWithFade()
      }
    }
    private func closeWithFade() {
      guard !isClosing, let pres else { return }
      isClosing = true
      fade(opening: false) { [weak self] in
        self?.isClosing = false
        pres.dismiss()
      }
    }
    private func open(_ tabID: String?) {
      guard !isClosing, let pres else { return }
      isClosing = true
      guard let tabID, tabs[tabID] != nil else {
        isClosing = false
        pres.dismiss()
        return
      }
      if tabID != pres.state.selectedID { pres.actions.select(tabID) }
      zoom(id: tabID, opening: false) { [weak self] in
        self?.isClosing = false
        pres.dismiss()
      }
    }
    private func cancelZoom(finishPendingDismiss: Bool = true) {
      let wasClosing = isClosing
      zoomAnim?.stopAnimation(true)
      zoomOrig?.isHidden = false
      zoomSnap?.removeFromSuperview()
      (view.alpha, list.transform) = (1, .identity)
      (zoomAnim, zoomOrig, zoomSnap) = (nil, nil, nil)
      if finishPendingDismiss, wasClosing {
        isClosing = false
        pres?.dismiss()
      }
    }
    private func fade(opening: Bool, completion: @escaping () -> Void) {
      cancelZoom(finishPendingDismiss: false)
      guard !env.accessibilityReduceMotion, view.window != nil else {
        (view.alpha, list.transform) = (opening ? 1 : 0, .identity)
        completion()
        return
      }
      if opening {
        view.alpha = 0
        list.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
      }
      let anim = UIViewPropertyAnimator(duration: opening ? 0.28 : 0.22, dampingRatio: 0.92) {
        self.view.alpha = opening ? 1 : 0
        self.list.transform = opening ? .identity : CGAffineTransform(scaleX: 1.04, y: 1.04)
      }
      zoomAnim = anim
      anim.addCompletion { [weak self] _ in
        if let self {
          self.list.transform = .identity
          if opening { self.view.alpha = 1 }
          self.zoomAnim = nil
        }
        completion()
      }
      anim.startAnimation()
    }
    private func zoom(id: String, opening: Bool, completion: @escaping () -> Void) {
      cancelZoom(finishPendingDismiss: false)
      guard let tab = tabs[id], let path = source.indexPath(for: id), view.window != nil else {
        fade(opening: opening, completion: completion)
        return
      }
      list.layoutIfNeeded()
      if list.cellForItem(at: path) == nil {
        list.scrollToItem(at: path, at: .centeredVertically, animated: false)
        list.layoutIfNeeded()
      }
      guard !env.accessibilityReduceMotion,
        let pic = MobileTabPicture.capture(tab, in: env),
        let cell = list.cellForItem(at: path) as? MobileTabGridCell, cell.tabID == id,
        let win = cell.window, case let thumb = cell.picture, case let box = thumb.convert(thumb.bounds, to: win), !box.isEmpty else {
        fade(opening: opening, completion: completion)
        return
      }
      let sourceBox = env.tabPreviewCapture?.sourceRect(for: id, in: win) ?? win.bounds
      let snap = MobileTabPicture(frame: opening ? sourceBox : box)
      snap.show(tab, capture: pic, env: env)
      snap.layer.cornerRadius = opening ? 0 : MobileTabGridCell.corner
      win.addSubview(snap)
      snap.layoutIfNeeded()
      if opening {
        view.alpha = 0
        list.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
      }
      (thumb.isHidden, zoomOrig, zoomSnap) = (true, thumb, snap)
      let anim = UIViewPropertyAnimator(duration: opening ? 0.34 : 0.28, dampingRatio: 0.90) {
        (snap.frame, snap.layer.cornerRadius) = (opening ? box : sourceBox, opening ? MobileTabGridCell.corner : 0)
        self.view.alpha = opening ? 1 : 0
        self.list.transform = opening ? .identity : CGAffineTransform(scaleX: 1.05, y: 1.05)
        snap.layoutIfNeeded()
      }
      zoomAnim = anim
      anim.addCompletion { [weak self] _ in
        self?.zoomOrig?.isHidden = false
        snap.removeFromSuperview()
        if let self {
          self.list.transform = .identity
          if opening { self.view.alpha = 1 }
          (zoomSnap, zoomOrig, zoomAnim) = (nil, nil, nil)
        }
        completion()
      }
      anim.startAnimation()
    }
    private func finishWith(_ action: (TabGridOverview) -> Void) {
      guard !isClosing, let pres else { return }
      isClosing = true
      action(pres)
      isClosing = false
      pres.dismiss()
    }
    private func openAt(_ path: IndexPath) { if let id = source.itemIdentifier(for: path), tabs[id] != nil { open(id) } }
    func collectionView(_ col: UICollectionView, didSelectItemAt path: IndexPath) {
      col.deselectItem(at: path, animated: false)
      openAt(path)
    }
    func collectionView(_ col: UICollectionView, performPrimaryActionForItemAt path: IndexPath) { openAt(path) }
    func collectionView(_ col: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt path: IndexPath) -> CGSize {
      let (wid, win) = (MobileTabGridLayout.width(in: col), col.window?.bounds.size ?? col.bounds.size)
      let rawAspect = max(1, win.height) / max(1, win.width)
      let cardAspect: CGFloat = col.traitCollection.userInterfaceIdiom == .phone
        ? min(1.42, max(1.18, rawAspect * 0.66))
        : min(1.15, max(0.72, rawAspect * 0.85))
      let cap = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: col.traitCollection)
      return CGSize(width: wid, height: ceil(wid * cardAspect) + Space.small + max(18, ceil(cap.lineHeight)))
    }
    func collectionView(_ col: UICollectionView, layout: UICollectionViewLayout, insetForSectionAt sec: Int) -> UIEdgeInsets {
      let avail = MobileTabGridLayout.availableWidth(in: col)
      let (cnt, gap) = (CGFloat(TabGridLayout.columns(width: avail)), TabGridLayout.spacing)
      let pad = max(0, (avail - MobileTabGridLayout.width(in: col) * cnt - gap * (cnt - 1)) / 2)
      return UIEdgeInsets(top: gap, left: pad, bottom: gap, right: pad)
    }
    func collectionView(_ col: UICollectionView, itemsForBeginning ses: any UIDragSession, at path: IndexPath) -> [UIDragItem] {
      source.itemIdentifier(for: path).map { [TabReorderDrag(scope: scope, tab: $0).dragItem()] } ?? []
    }
    func collectionView(_ col: UICollectionView, dragSessionIsRestrictedToDraggingApplication ses: any UIDragSession) -> Bool { true }
    func collectionView(_ col: UICollectionView, dropSessionDidUpdate ses: any UIDropSession, withDestinationIndexPath dst: IndexPath?) -> UICollectionViewDropProposal {
      source.tabDropProposal(ses.items, scope: scope, at: dst) { pres?.state.overviewMoveIndex(for: $0, onto: $1) != nil }
    }
    func collectionView(_ col: UICollectionView, performDropWith coord: any UICollectionViewDropCoordinator) {
      source.tabPerformDrop(coord, scope: scope) { pres?.move($0, onto: $1) == true }
    }
    func collectionView(_ col: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
      source.tabMenuConfig(at: paths) { [weak self] id in self?.entries(for: id) ?? [] }
    }
    private func entries(for id: String) -> [TabMenuEntry] {
      guard let tab = tabs[id], let pres else { return [] }
      let matches = index.matches
      var moves: [TabMenuEntry] = []
      if let idx = matches.firstIndex(where: { $0.id == id }) {
        for (slice, title, sym) in [(Array(matches[..<idx].reversed()), "Move Earlier", "arrow.backward"), (Array(matches[(idx + 1)...]), "Move Later", "arrow.forward")] {
          if let dst = slice.first(where: { pres.state.overviewMoveIndex(for: id, onto: $0.id) != nil }) {
            moves.append(.action(.init(title: title, symbol: sym) { [weak self] in _ = self?.pres?.move(id, onto: dst.id) }))
          }
        }
      }
      return moves + pres.state.tabContextMenu(for: tab, actions: pres.actions).commands(copy: env.copyWithConfirmation)
    }
  }
  final class MobileTabGridLayout: UICollectionViewFlowLayout {
    var openingTabID: String?
    override init() {
      super.init()
      (minimumLineSpacing, minimumInteritemSpacing) = (20, TabGridLayout.spacing)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func prepare() {
      super.prepare()
      guard let openingTabID, let col = collectionView, col.window != nil, !col.bounds.isEmpty,
        let src = col.dataSource as? MobileTabOverviewController.Source, let path = src.indexPath(for: openingTabID),
        let card = super.layoutAttributesForItem(at: path) else { return }
      let ins = col.adjustedContentInset
      let viewH = col.bounds.height - ins.top - ins.bottom
      guard viewH > 0 else { return }
      self.openingTabID = nil
      // Keep the grid anchored at the top when the opening tab is already visible on screen.
      let visibleTop = -ins.top
      let visibleBottom = visibleTop + viewH
      guard card.frame.minY < visibleTop || card.frame.maxY > visibleBottom else { return }
      let top = max(-ins.top, min(card.frame.midY - viewH / 2 - ins.top, super.collectionViewContentSize.height - col.bounds.height + ins.bottom))
      if col.contentOffset.y != top { col.contentOffset.y = top }
    }
    static func availableWidth(in col: UICollectionView) -> CGFloat { max(0, col.bounds.width - col.adjustedContentInset.left - col.adjustedContentInset.right) }
    static func width(in col: UICollectionView) -> CGFloat { max(1, floor(TabGridLayout.cardWidth(width: availableWidth(in: col)))) }
    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { newBounds.size != collectionView?.bounds.size }
  }
  final class MobileTabGridCell: UICollectionViewCell {
    static let corner: CGFloat = 18
    let (picture, closeButton) = (MobileTabPicture(), UIButton(type: .system))
    private let (shadow, caption, pane, icon) = (UIView(), UIStackView(), TabPaneBadgeLabel(fontSize: 11), TabFaceIcon())
    private let title = NativeLabel(font: .preferredFont(forTextStyle: .caption1), lines: 1)
    private lazy var openButton: UIButton = TouchPrimaryActionButton(type: .custom).tabWith { btn in
      btn.onTap { [weak self] in self?.open?() }
      btn.accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let id = tabID else { return [] }
        return MobileTabMenu.customActions(accessibleCommands?() ?? []) { [weak self] in self?.tabID == id }
      }
    }
    private struct Key: Equatable { let (tab, sel, app): (TabItemState, Bool, TabThemeAppearance) }
    private var last: Key?
    var tabID: String? { last?.tab.id }
    var (open, close): ((() -> Void)?, (() -> Void)?) = (nil, nil)
    var accessibleCommands: (() -> [TabMenuEntry.Item])?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (isAccessibilityElement, shadow.isUserInteractionEnabled, picture.layer.cornerRadius, shadow.accessibilityElementsHidden) = (false, false, Self.corner, true)
      (title.adjustsFontForContentSizeCategory, title.lineBreakMode) = (true, .byTruncatingTail)
      (caption.axis, caption.alignment, caption.spacing, caption.isUserInteractionEnabled, caption.accessibilityElementsHidden) = (.horizontal, .center, Space.extraSmall, false, true)
      shadow.setLayerShadow(opacity: 0.14, radius: 10, offset: CGSize(width: 0, height: 4))
      shadow.addSubview(picture)
      pane.useDynamicCaptionFont()
      for sub in [pane, icon, title] { caption.addArrangedSubview(sub) }
      var cfg = UIButton.Configuration.plain()
      (cfg.image, cfg.baseForegroundColor, cfg.contentInsets) = (.sym("xmark", 10, .bold), .label, .zero)
      (cfg.background.visualEffect, cfg.background.cornerRadius, cfg.background.backgroundInsets) = (UIBlurEffect(style: .systemChromeMaterial), 12, .init(top: 10, leading: 10, bottom: 10, trailing: 10))
      closeButton.configuration = cfg
      closeButton.onTap { [weak self] in self?.close?() }
      contentView.addSubviews([openButton, shadow, caption, closeButton])
      registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in cell.applyBorderStyle() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    private func applyBorderStyle() {
      let selected = last?.sel == true
      picture.layer.borderWidth = selected ? 2.5 : (1 / max(1, traitCollection.displayScale))
      picture.layer.borderColor = selected
        ? tintColor.cgColor
        : UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.35).cgColor
    }
    func apply(_ tab: TabItemState, selected: Bool, env: TabCtx) {
      let (next, cap) = (Key(tab: tab, sel: selected, app: TabThemeAppearance(env)), MobileTabPicture.capture(tab, in: env))
      guard last != next || picture.cached !== cap else { return }
      if tabID != tab.id { picture.isHidden = false }
      (last, title.value, closeButton.isHidden) = (next, tab.displayTitle, !tab.isClosable)
      applyBorderStyle()
      picture.show(tab, capture: cap, env: env)
      icon.show(tab, sel: selected, env: env)
      pane.show(tab.paneNumber, padded: true)
      closeButton.configureAccessibility(id: "tab-overview-close-\(tab.id)", label: "Close \(tab.displayTitle)")
      openButton.configureAccessibility(id: "tab-overview-row-\(tab.id)", label: tabJoin([tab.paneNumber.map { "Pane \($0)" }, tab.displayTitle]), value: selected ? "Selected" : nil, role: .button, selected: selected)
      accessibilityElements = tab.isClosable ? [openButton, closeButton] : [openButton]
      setNeedsLayout()
    }
    override func tintColorDidChange() {
      super.tintColorDidChange()
      applyBorderStyle()
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      picture.clear()
      (last, picture.isHidden, accessibilityElements, open, close, accessibleCommands) = (nil, false, [], nil, nil, nil)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      let (box, hgt) = (contentView.bounds, max(16, ceil(title.font.lineHeight)))
      shadow.frame = CGRect(x: 0, y: 0, width: box.width, height: max(0, box.height - hgt - Space.small))
      (picture.frame, shadow.layer.shadowPath) = (shadow.bounds, UIBezierPath(roundedRect: shadow.bounds, cornerRadius: Self.corner).cgPath)
      let wid = min(max(0, box.width - 2 * Space.extraSmall), caption.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
      caption.frame = CGRect(x: (box.width - wid) / 2, y: box.height - hgt, width: wid, height: hgt)
      (closeButton.frame, openButton.frame) = (CGRect(x: isLayoutRightToLeft ? 0 : box.maxX - 44, y: 0, width: 44, height: 44), box)
    }
  }
  final class MobileTabPicture: NativeLayoutView {
    private let (image, badge, icon) = (UIImageView(), UIView(), NativeIcon())
    private let title = NativeLabel(font: .preferredFont(forTextStyle: .footnote), lines: 2)
    private let subtitle = NativeLabel(font: .preferredFont(forTextStyle: .caption2), secondary: true, lines: 1)
    var cached: CGImage? { image.image?.cgImage }
    private var kind: TabKind?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (clipsToBounds, layer.cornerCurve, isUserInteractionEnabled, accessibilityElementsHidden) = (true, .continuous, false, true)
      badge.layer.cornerCurve = .continuous
      badge.layer.cornerRadius = 13
      title.align(.center)
      subtitle.align(.center)
      badge.addSubview(icon)
      addSubviews([image, badge, title, subtitle])
    }
    static func capture(_ tab: TabItemState, in env: TabCtx) -> CGImage? {
      tab.kind.allowsOverviewPicture && tab.viewMode != .terminal ? env.tabPreviewCapture?.image(for: tab.id) : nil
    }
    func show(_ tab: TabItemState, capture: CGImage?, env: TabCtx) {
      if cached !== capture { image.image = capture.map { UIImage(cgImage: $0) } }
      if tab.kind != kind {
        kind = tab.kind
        icon.image = UIImage(systemName: tab.kind.systemImage, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))
      }
      let hasCapture = capture != nil
      let detail = tab.subtitle ?? tab.link?.host
      (title.value, subtitle.value) = (tab.displayTitle, detail ?? "")
      (badge.isHidden, title.isHidden, subtitle.isHidden) = (hasCapture, hasCapture, hasCapture || (detail?.isEmpty ?? true))
      badge.backgroundColor = env.tint(.controlTint).withAlphaComponent(env.isDark ? 0.16 : 0.10)
      icon.tintColor = env.tint(.controlTint)
      backgroundColor = env.tint(.surface)
      requestLayout()
    }
    func clear() { image.image = nil }
    override func arrange(in rect: CGRect) {
      if let cap = image.image {
        // Fit full horizontal width first so portrait captures never zoom in and crop left/right edges.
        let widthScale = rect.width / max(1, cap.size.width)
        let heightScale = rect.height / max(1, cap.size.height)
        let scale = widthScale * cap.size.height >= rect.height ? widthScale : max(widthScale, heightScale)
        let drawnW = cap.size.width * scale
        let drawnH = cap.size.height * scale
        image.place(x: (rect.width - drawnW) / 2, y: 0, width: drawnW, height: drawnH)
      } else {
        let (badgeSize, wid) = (CGFloat(48), max(0, rect.width - 20))
        let titleH = title.height(for: wid)
        let subH = subtitle.isHidden ? 0 : subtitle.height(for: wid) + 2
        let totalH = badgeSize + Space.small + titleH + subH
        let topY = rect.midY - totalH / 2
        badge.place(x: rect.midX - badgeSize / 2, y: topY, width: badgeSize, height: badgeSize)
        icon.place(x: (badgeSize - 26) / 2, y: (badgeSize - 26) / 2, width: 26, height: 26)
        title.place(x: rect.midX - wid / 2, y: badge.frame.maxY + Space.small, width: wid, height: titleH)
        if !subtitle.isHidden {
          subtitle.place(x: rect.midX - wid / 2, y: title.frame.maxY + 2, width: wid, height: subH - 2)
        }
      }
    }
  }
  extension TabOverviewAnchor: UIAdaptivePresentationControllerDelegate {
    func presentOverview(_ state: TabsState, _ actions: TabActions, _ dismiss: @escaping @MainActor () -> Void, _ env: TabCtx) {
      let (next, cap) = (TabGridOverview(state: state, actions: actions, dismiss: dismiss), fallback ?? TabPreviewCapture())
      (fallback, overview, self.env, capture) = (cap, next, env, env.tabPreviewCapture)
      self.env.tabPreviewCapture = capture ?? cap
      if let grid { configureGrid(grid, for: next) } else { scheduleGrid() }
    }
    func scheduleGrid() {
      guard !scheduled, grid == nil, overview != nil, window != nil else { return }
      scheduled = true
      MainRunLoop.onMain { [weak self] in self?.presentGrid() }
    }
    private func presentGrid() {
      scheduled = false
      guard grid == nil, let overview, let win = window, win.rootViewController != nil else { return }
      if let sel = overview.state.selected {
        if let capture { capture.capture(sel.id) } else { env.tabPreviewCapture?.captureOverview(sel, in: win) }
      }
      let ctrl = MobileTabOverviewController()
      ctrl.modalPresentationStyle = .overFullScreen
      configureGrid(ctrl, for: overview)
      if !env.accessibilityReduceMotion { ctrl.view.alpha = 0 }
      guard presentFromFront(ctrl, animated: false), ctrl.presentingViewController != nil else {
        self.overview = nil
        overview.dismiss()
        return
      }
      grid = ctrl
      ctrl.presentationController?.delegate = self
    }
    private func configureGrid(_ ctrl: MobileTabOverviewController, for overview: TabGridOverview) {
      ctrl.overrideUserInterfaceStyle = env.colorScheme == .dark ? .dark : .light
      ctrl.show(overview, env: env)
      ctrl.view.tintColor = env.tint(.controlTint)
    }
    func presentationControllerDidDismiss(_ ctrl: UIPresentationController) { if ctrl.presentedViewController === grid { overview?.dismiss() } }
    func stopOverview() {
      let cur = grid
      (overview, grid) = (nil, nil)
      if let cur, let presenter = cur.presentingViewController, !cur.isBeingDismissed {
        presenter.dismiss(animated: false)
      }
    }
  }
  /// Window-scoped in-memory snapshot cache for tab overview previews.
  @MainActor public final class TabPreviewCapture {
    private let (namespace, images) = (UUID().uuidString + "/", TabThumbnails.shared)
    private var (enabled, sourceID, lastRect): (Bool, String?, CGRect?)
    private weak var source: UIView?
    /// Creates a window scope sharing the app's bounded thumbnail cache.
    public init(enabled: Bool = true) { (self.enabled, sourceID, lastRect) = (enabled, nil, nil) }
    isolated deinit { images.remove(namespace: namespace) }
    /// Returns the retained snapshot image for `id`, if available.
    public func image(for id: String) -> CGImage? { images.image(for: namespace + id) }
    /// Removes any retained snapshot for a closed or replaced tab.
    public func forget(_ id: String) {
      images.remove(namespace: namespace + id)
      if sourceID == id { (source, sourceID) = (nil, nil) }
    }
    /// Releases all snapshots held by this window scope.
    public func removePictures() { images.remove(namespace: namespace) }
    /// Releases all snapshots and detaches the active capture source.
    public func clear() {
      removePictures()
      (source, sourceID) = (nil, nil)
    }
    /// Disables further captures and clears retained snapshots.
    public func invalidate() {
      enabled = false
      clear()
    }
    /// Captures the visible pane snapshot for `id` when safe to render.
    public func capture(_ id: String) {
      guard enabled, sourceID == id, let source, Self.isVisible(source), let win = source.window,
        win.isKeyWindow, win.windowScene?.activationState == .foregroundActive,
        win.traitCollection.sceneCaptureState != .active, win.rootViewController?.presentedViewController == nil else { return }
      let box = source.convert(source.bounds, to: win).intersection(win.bounds)
      guard !box.isEmpty, !box.isNull else { return }
      lastRect = box
      guard !Self.hasSecureField(in: win, box: box, win: win) else {
        forget(id)
        return
      }
      let (fmt, scale) = (UIGraphicsImageRendererFormat(), images.scale(for: box.size, screenScale: win.traitCollection.displayScale))
      (fmt.scale, fmt.opaque) = (1, true)
      var drawn = false
      let img = UIGraphicsImageRenderer(size: CGSize(width: max(1, floor(box.width * scale)), height: max(1, floor(box.height * scale))), format: fmt).image { ctx in
        ctx.cgContext.scaleBy(x: scale, y: scale)
        ctx.cgContext.translateBy(x: -box.minX, y: -box.minY)
        drawn = win.drawHierarchy(in: win.bounds, afterScreenUpdates: false)
      }
      if drawn, let pic = img.cgImage { store(pic, for: id) }
    }
    func sourceRect(for id: String, in win: UIWindow) -> CGRect? {
      if sourceID == id, let source, Self.isVisible(source) {
        let box = source.convert(source.bounds, to: win).intersection(win.bounds)
        if !box.isEmpty, !box.isNull { return box }
      }
      return lastRect
    }
    func store(_ pic: CGImage, for id: String) { if enabled { images.store(pic, for: namespace + id) } }
    func register(_ view: UIView, id: String, visible: Bool) {
      if visible && enabled { (sourceID, source) = (id, view) } else if source === view { (source, sourceID) = (nil, nil) }
    }
    func captureOverview(_ tab: TabItemState, in win: UIWindow?) {
      guard tab.kind.allowsOverviewPicture, tab.viewMode != .terminal, let win else { return }
      register(win, id: tab.id, visible: true)
      capture(tab.id)
      register(win, id: tab.id, visible: false)
    }
    private static func isVisible(_ view: UIView) -> Bool {
      !view.isHidden && view.alpha > 0.01 && (view.superview.map(isVisible) ?? (view is UIWindow))
    }
    private static func hasSecureField(in view: UIView, box: CGRect, win: UIWindow) -> Bool {
      guard !view.isHidden, view.alpha > 0.01 else { return false }
      if let fld = view as? UITextField, fld.isSecureTextEntry, fld.convert(fld.bounds, to: win).intersects(box) { return true }
      return view.subviews.contains { hasSecureField(in: $0, box: box, win: win) }
    }
  }
  extension TabKind {
    /// Whether this tab kind permits capturing an overview preview snapshot.
    public var allowsOverviewPicture: Bool {
      ![.browser, .agentBrowser, .remoteBrowser, .terminal, .agentTerminal, .extensionPage, .grid].contains(self)
    }
  }
  extension NativeViewContext {
    private enum PreviewTag {}
    /// Active window's account-scoped tab preview capture cache.
    public var tabPreviewCapture: TabPreviewCapture? {
      get { self[NilContextKey<PreviewTag, TabPreviewCapture>.self] }
      set { self[NilContextKey<PreviewTag, TabPreviewCapture>.self] = newValue }
    }
    /// Registers a visible pane view for tab overview snapshot capture.
    public func registerTabPreview(of view: UIView, id: String, allowed: Bool) {
      guard let capture = tabPreviewCapture else { return }
      if !allowed { capture.forget(id) }
      capture.register(view, id: id, visible: allowed && isActiveTabPane && !isTabContentHidden)
    }
  }
#endif
