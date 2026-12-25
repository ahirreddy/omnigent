#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  public import OmnigentPlatform
  public import UIKit
  struct TabGridOverview: NativeControlConfiguration {
    let (state, actions, dismiss): (TabsState, TabActions, @MainActor () -> Void)
    typealias Control = MobileTabOverviewController
    typealias Coordinator = Void
    func makeControl(context: Context) -> Control { Control() }
    func refresh(_ ctrl: Control, context: Context) { ctrl.show(self, env: context.environment) }
    @discardableResult func move(_ src: String, onto dst: String) -> Bool {
      state.tabReorder(src, onto: dst, using: actions)
    }
  }
  final class MobileTabOverviewController: UIViewController, UICollectionViewDelegateFlowLayout,
    UICollectionViewDragDelegate, UICollectionViewDropDelegate
  {
    typealias Source = UICollectionViewDiffableDataSource<Int, String>
    private static func glassBar() -> UIVisualEffectView {
      UIVisualEffectView(effect: UIGlassEffect(style: .regular)).tabWith {
        $0.cornerConfiguration = .capsule()
      }
    }
    private let list = UICollectionView(frame: .zero, collectionViewLayout: MobileTabGridLayout())
    private let (hdr, ftr, countLbl, scope) = (glassBar(), glassBar(), UILabel(), UUID())
    private let addBtn = TouchPrimaryActionButton(type: .system)
    private let doneBtn = TouchPrimaryActionButton(type: .system)
    private var (field, empty): (UISearchTextField?, UIContentUnavailableView?) = (nil, nil)
    private var (searchCoord, pres): (SearchField.Coordinator?, TabGridOverview?) = (nil, nil)
    private var env: TabCtx = .init()
    private var (index, tabs): (TabOverviewSearchIndex, [String: TabItemState]) = (.init(), [:])
    private var (ordered, locale): ([String], Locale?) = ([], nil)
    private var (didOpen, isClosing): (Bool, Bool) = (false, false)
    private weak var zoomOrig: MobileTabPicture?
    private var (zoomSnap, zoomAnim): (MobileTabPicture?, UIViewPropertyAnimator?) = (nil, nil)
    private lazy var source = Source(collectionView: list) { [weak self] col, path, id in
      let cell = col.dequeueReusableCell(withReuseIdentifier: "Tab", for: path)
      if let self, let card = cell as? MobileTabGridCell { configure(card, id: id) }
      return cell
    }
    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemGroupedBackground
      view.accessibilityIdentifier = "tab-overview-sheet"
      (view.accessibilityContainerType, view.accessibilityViewIsModal) = (.semanticGroup, true)
      list.backgroundColor = .clear
      (list.keyboardDismissMode, list.alwaysBounceVertical) = (.interactive, true)
      list.allowsFocus = true
      (list.selectionFollowsFocus, list.dragInteractionEnabled) = (false, true)
      (list.delegate, list.dragDelegate, list.dropDelegate) = (self, self, self)
      list.register(MobileTabGridCell.self, forCellWithReuseIdentifier: "Tab")
      _ = source
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(textSizeChanged))
      let val = NativeValue(
        get: { [weak self] in self?.index.query ?? "" },
        set: { [weak self] in
          if let self, let pres, index.setQuery($0) { refresh(pres, changed: true) }
        })
      let search = SearchField("Search tabs", text: val, identifier: "tab-overview-search") {
        [weak self] in
        if let self, !index.query.trimmed.isEmpty, let top = index.matches.first { open(top.id) }
      }
      let coord = search.makeCoordinator()
      let txt = search.makeTextField(delegate: coord)
      (searchCoord, field, txt.backgroundColor) = (coord, txt, .clear)
      view.addSubviews([list, hdr, ftr])
      hdr.contentView.addSubview(txt)
      ftr.contentView.addSubviews([addBtn, countLbl, doneBtn])
      for sub in [list, hdr, ftr, txt, addBtn, countLbl, doneBtn] as [UIView] {
        sub.translatesAutoresizingMaskIntoConstraints = false
      }
      addBtn.accessibilityIdentifier = "tab-overview-new"
      doneBtn.accessibilityIdentifier = "tab-overview-done"
      addBtn.setImage(.sym("plus"), for: .normal)
      addBtn.setPreferredSymbolConfiguration(.init(textStyle: .title3), forImageIn: .normal)
      addBtn.onTap { [weak self] in self?.finishWith { $0.actions.newTab() } }
      doneBtn.onTap { [weak self] in self?.done() }
      let head = UIFont.preferredFont(forTextStyle: .headline)
      (countLbl.font, countLbl.adjustsFontForContentSizeCategory) = (head, true)
      (countLbl.textAlignment, countLbl.lineBreakMode) = (.center, .byTruncatingTail)
      doneBtn.titleLabel?.font = head
      doneBtn.titleLabel?.adjustsFontForContentSizeCategory = true
      let safe = view.safeAreaLayoutGuide
      let pinX = [(hdr, CGFloat(8)), (txt, TabGridLayout.spacing), (list, 0), (ftr, 8)].flatMap {
        [
          $0.0.leadingAnchor.tabPin(safe.leadingAnchor, $0.1),
          $0.0.trailingAnchor.tabPin(safe.trailingAnchor, -$0.1),
        ]
      }
      let btns = [addBtn, doneBtn].flatMap {
        [
          $0.centerYAnchor.tabPin(countLbl.centerYAnchor),
          $0.heightAnchor.constraint(lessThanOrEqualTo: ftr.heightAnchor),
          $0.widthAnchor.tabMin(44), $0.heightAnchor.tabMin(44),
        ]
      }
      NSLayoutConstraint.activate(
        pinX + btns + [
          hdr.topAnchor.tabPin(txt.topAnchor, -4), hdr.bottomAnchor.tabPin(txt.bottomAnchor, 4),
          txt.topAnchor.tabPin(safe.topAnchor, Space.small), txt.heightAnchor.tabEq(36),
          list.topAnchor.tabPin(hdr.bottomAnchor, 4), list.bottomAnchor.tabPin(ftr.topAnchor, -4),
          ftr.bottomAnchor.tabPin(view.keyboardLayoutGuide.topAnchor, -6),
          ftr.heightAnchor.tabMin(48), countLbl.centerYAnchor.tabPin(ftr.centerYAnchor),
          countLbl.topAnchor.tabPin(ftr.topAnchor, 8),
          countLbl.centerXAnchor.tabPin(safe.centerXAnchor),
          countLbl.leadingAnchor.constraint(
            greaterThanOrEqualTo: addBtn.trailingAnchor, constant: 4),
          countLbl.trailingAnchor.constraint(
            lessThanOrEqualTo: doneBtn.leadingAnchor, constant: -4),
          addBtn.leadingAnchor.tabPin(ftr.leadingAnchor, 6),
          doneBtn.trailingAnchor.tabPin(ftr.trailingAnchor, -12),
        ])
    }
    @objc private func textSizeChanged() { list.collectionViewLayout.invalidateLayout() }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      guard !didOpen, let pres else { return }
      didOpen = true
      (list.collectionViewLayout as? MobileTabGridLayout)?.openingTabID = nil
      list.collectionViewLayout.invalidateLayout()
      if let sel = pres.state.selectedID { zoom(id: sel, opening: true) {} }
    }
    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      cancelZoom()
    }
    func show(_ next: TabGridOverview, env: TabCtx) {
      loadViewIfNeeded()
      (self.env, pres) = (env, next)
      refresh(next, changed: index.setTabs(next.state.tabs))
    }
    private func refresh(_ next: TabGridOverview, changed: Bool) {
      let matches = index.matches
      if changed || tabs.isEmpty != matches.isEmpty {
        _ = source.tabSync(
          matches, map: &tabs, ids: &ordered, animated: didOpen && !env.accessibilityReduceMotion)
      }
      if !didOpen, let lay = list.collectionViewLayout as? MobileTabGridLayout {
        lay.openingTabID = next.state.selectedID == ordered.first ? nil : next.state.selectedID
      }
      for case let cell as MobileTabGridCell in list.visibleCells {
        if let id = cell.tabID, tabs[id] != nil { configure(cell, id: id) }
      }
      let (loc, query, total) = (env.locale, index.query, next.state.tabs.count)
      let langChg = locale != loc
      locale = loc
      if langChg {
        addBtn.accessibilityLabel = loc.loc("New Tab")
        field?.placeholder = loc.loc("Search tabs")
        doneBtn.setTitle(loc.loc("Done"), for: .normal)
      }
      let lbl =
        query.trimmed.isEmpty
        ? (total == 1 ? loc.loc("1 Tab") : loc.loc("\(total) Tabs"))
        : loc.loc("\(matches.count) of \(total) Tabs")
      if lbl != countLbl.text { countLbl.text = lbl }
      (field?.isEnabled, addBtn.isEnabled, doneBtn.isEnabled) = (
        env.isEnabled, env.isEnabled, env.isEnabled
      )
      let canReopen = next.actions.reopenClosed != nil && !next.state.recentlyClosed.isEmpty
      if (addBtn.menu != nil) != canReopen || (langChg && canReopen) {
        let act = UIAction(
          title: loc.loc("Reopen Closed Tab"), image: .sym("arrow.uturn.backward")
        ) {
          [weak self] _ in
          guard let self, let pres, !pres.state.recentlyClosed.isEmpty,
            let run = pres.actions.reopenClosed
          else { return }
          finishWith { _ in run() }
        }
        addBtn.menu = canReopen ? UIMenu(children: [act]) : nil
      }
      if !query.isEmpty && matches.isEmpty {
        var cfg = UIContentUnavailableConfiguration.search()
        cfg.text = loc.loc("No Results for “\(query)”")
        if let empty {
          empty.configuration = cfg
        } else {
          let holder = UIContentUnavailableView(configuration: cfg)
          holder.translatesAutoresizingMaskIntoConstraints = false
          view.insertSubview(holder, aboveSubview: list)
          NSLayoutConstraint.activate([
            holder.topAnchor.tabPin(list.topAnchor), holder.bottomAnchor.tabPin(list.bottomAnchor),
            holder.leadingAnchor.tabPin(list.leadingAnchor),
            holder.trailingAnchor.tabPin(list.trailingAnchor),
          ])
          empty = holder
        }
      } else {
        view.tabDrop(&empty)
      }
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
      cell.accessibleCommands = { [weak self] in
        MobileTabMenu.accessible(self?.entries(for: id) ?? [])
      }
    }
    override func accessibilityPerformEscape() -> Bool {
      done()
      return true
    }
    private func done() { open(pres?.state.selectedID ?? pres?.state.tabs.first?.id) }
    private func open(_ tabID: String?) {
      guard !isClosing, let pres else { return }
      isClosing = true
      guard let tabID, tabs[tabID] != nil else {
        pres.dismiss()
        return
      }
      if tabID != pres.state.selectedID { pres.actions.select(tabID) }
      zoom(id: tabID, opening: false, completion: pres.dismiss)
    }
    private func cancelZoom() {
      zoomAnim?.stopAnimation(true)
      zoomOrig?.isHidden = false
      zoomSnap?.removeFromSuperview()
      (zoomAnim, zoomOrig, zoomSnap) = (nil, nil, nil)
    }
    private func zoom(id: String, opening: Bool, completion: @escaping () -> Void) {
      cancelZoom()
      guard let tab = tabs[id], let path = source.indexPath(for: id), view.window != nil else {
        completion()
        return
      }
      list.layoutIfNeeded()
      if opening || list.cellForItem(at: path) == nil {
        list.scrollToItem(at: path, at: .centeredVertically, animated: false)
        list.layoutIfNeeded()
      }
      guard !env.accessibilityReduceMotion,
        let cell = list.cellForItem(at: path) as? MobileTabGridCell, cell.tabID == id,
        let win = cell.window, case let thumb = cell.picture,
        case let box = thumb.convert(thumb.bounds, to: win), !box.isEmpty
      else {
        completion()
        return
      }
      let snap = MobileTabPicture(frame: opening ? win.bounds : box)
      snap.show(tab, capture: MobileTabPicture.capture(tab, in: env), env: env)
      snap.layer.cornerRadius = opening ? 0 : MobileTabGridCell.corner
      win.addSubview(snap)
      snap.layoutIfNeeded()
      (thumb.isHidden, zoomOrig, zoomSnap) = (true, thumb, snap)
      let anim = UIViewPropertyAnimator(duration: opening ? 0.35 : 0.3, dampingRatio: 0.92) {
        snap.frame = opening ? box : win.bounds
        snap.layer.cornerRadius = opening ? MobileTabGridCell.corner : 0
        snap.layoutIfNeeded()
      }
      zoomAnim = anim
      anim.addCompletion { [weak self] _ in
        self?.zoomOrig?.isHidden = false
        snap.removeFromSuperview()
        if let self { (zoomSnap, zoomOrig, zoomAnim) = (nil, nil, nil) }
        completion()
      }
      anim.startAnimation()
    }
    private func finishWith(_ action: (TabGridOverview) -> Void) {
      guard !isClosing, let pres else { return }
      isClosing = true
      action(pres)
      pres.dismiss()
    }
    private func openAt(_ path: IndexPath) {
      if let id = source.itemIdentifier(for: path), tabs[id] != nil { open(id) }
    }
    func collectionView(_ col: UICollectionView, didSelectItemAt path: IndexPath) {
      col.deselectItem(at: path, animated: false)
      openAt(path)
    }
    func collectionView(_ col: UICollectionView, performPrimaryActionForItemAt path: IndexPath) {
      openAt(path)
    }
    func collectionView(
      _ col: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt path: IndexPath
    ) -> CGSize {
      let wid = MobileTabGridLayout.width(in: col)
      let win = col.window?.bounds.size ?? col.bounds.size
      let cap = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: col.traitCollection)
      let picH = ceil(wid * max(1, win.height) / max(1, win.width))
      return CGSize(width: wid, height: picH + Space.small + max(16, ceil(cap.lineHeight)))
    }
    func collectionView(
      _ col: UICollectionView, layout: UICollectionViewLayout, insetForSectionAt sec: Int
    ) -> UIEdgeInsets {
      let avail = MobileTabGridLayout.availableWidth(in: col)
      let (cnt, gap) = (CGFloat(TabGridLayout.columns(width: avail)), TabGridLayout.spacing)
      let pad = max(0, (avail - MobileTabGridLayout.width(in: col) * cnt - gap * (cnt - 1)) / 2)
      return UIEdgeInsets(top: gap, left: pad, bottom: gap, right: pad)
    }
    func collectionView(
      _ col: UICollectionView, itemsForBeginning ses: any UIDragSession, at path: IndexPath
    ) -> [UIDragItem] {
      source.itemIdentifier(for: path).map { [TabReorderDrag(scope: scope, tab: $0).dragItem()] }
        ?? []
    }
    func collectionView(
      _ col: UICollectionView, dragSessionIsRestrictedToDraggingApplication ses: any UIDragSession
    ) -> Bool { true }
    func collectionView(
      _ col: UICollectionView, dropSessionDidUpdate ses: any UIDropSession,
      withDestinationIndexPath dst: IndexPath?
    ) -> UICollectionViewDropProposal {
      source.tabDropProposal(ses.items, scope: scope, at: dst) {
        pres?.state.overviewMoveIndex(for: $0, onto: $1) != nil
      }
    }
    func collectionView(
      _ col: UICollectionView, performDropWith coord: any UICollectionViewDropCoordinator
    ) { source.tabPerformDrop(coord, scope: scope) { pres?.move($0, onto: $1) == true } }
    func collectionView(
      _ col: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
      source.tabMenuConfig(at: paths) { [weak self] id in self?.entries(for: id) ?? [] }
    }
    private func entries(for id: String) -> [TabMenuEntry] {
      guard let tab = tabs[id], let pres else { return [] }
      let matches = index.matches
      var moves: [TabMenuEntry] = []
      if let idx = matches.firstIndex(where: { $0.id == id }) {
        let dirs = [
          (Array(matches[..<idx].reversed()), "Move Earlier", "arrow.backward"),
          (Array(matches[(idx + 1)...]), "Move Later", "arrow.forward"),
        ]
        for (slice, title, sym) in dirs {
          if let dst = slice.first(where: {
            pres.state.overviewMoveIndex(for: id, onto: $0.id) != nil
          }) {
            moves.append(
              .action(
                .init(title: title, symbol: sym) { [weak self] in
                  _ = self?.pres?.move(id, onto: dst.id)
                }))
          }
        }
      }
      return moves
        + pres.state.tabContextMenu(for: tab, actions: pres.actions).commands(
          copy: env.copyWithConfirmation)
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
        let src = col.dataSource as? MobileTabOverviewController.Source,
        let path = src.indexPath(for: openingTabID),
        let card = super.layoutAttributesForItem(at: path)
      else { return }
      let ins = col.adjustedContentInset
      let viewH = col.bounds.height - ins.top - ins.bottom
      guard viewH > 0 else { return }
      self.openingTabID = nil
      let maxY = super.collectionViewContentSize.height - col.bounds.height + ins.bottom
      let top = max(-ins.top, min(card.frame.midY - viewH / 2 - ins.top, maxY))
      if col.contentOffset.y != top { col.contentOffset.y = top }
    }
    static func availableWidth(in col: UICollectionView) -> CGFloat {
      max(0, col.bounds.width - col.adjustedContentInset.left - col.adjustedContentInset.right)
    }
    static func width(in col: UICollectionView) -> CGFloat {
      max(1, floor(TabGridLayout.cardWidth(width: availableWidth(in: col))))
    }
    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      newBounds.size != collectionView?.bounds.size
    }
  }
  final class MobileTabGridCell: UICollectionViewCell {
    static let corner: CGFloat = 16
    let (picture, closeButton) = (MobileTabPicture(), UIButton(type: .system))
    private let (shadow, caption) = (UIView(), UIStackView())
    private let (pane, icon) = (TabPaneBadgeLabel(fontSize: 11), TabFaceIcon())
    private let title = NativeLabel(font: .preferredFont(forTextStyle: .caption1), lines: 1)
    private lazy var openButton: UIButton = TouchPrimaryActionButton(type: .custom).tabWith { btn in
      btn.onTap { [weak self] in self?.open?() }
      btn.accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let id = tabID else { return [] }
        return MobileTabMenu.customActions(accessibleCommands?() ?? []) { [weak self] in
          self?.tabID == id
        }
      }
    }
    private struct Key: Equatable { let (tab, sel, app): (TabItemState, Bool, TabThemeAppearance) }
    private var last: Key?
    var tabID: String? { last?.tab.id }
    var (open, close): ((() -> Void)?, (() -> Void)?) = (nil, nil)
    var accessibleCommands: (() -> [TabMenuEntry.Item])?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (isAccessibilityElement, shadow.isUserInteractionEnabled) = (false, false)
      (picture.layer.cornerRadius, shadow.accessibilityElementsHidden) = (Self.corner, true)
      (title.adjustsFontForContentSizeCategory, title.lineBreakMode) = (true, .byTruncatingTail)
      caption.axis = .horizontal
      (caption.alignment, caption.spacing) = (.center, Space.extraSmall)
      (caption.isUserInteractionEnabled, caption.accessibilityElementsHidden) = (false, true)
      shadow.setLayerShadow(opacity: 0.15, radius: 6, offset: CGSize(width: 0, height: 2))
      shadow.addSubview(picture)
      pane.useDynamicCaptionFont()
      for sub in [pane, icon, title] { caption.addArrangedSubview(sub) }
      var cfg = UIButton.Configuration.plain()
      cfg.image = .sym("xmark", 11, .bold)
      (cfg.baseForegroundColor, cfg.contentInsets) = (.label, .zero)
      cfg.background.visualEffect = UIBlurEffect(style: .regular)
      cfg.background.cornerRadius = 12
      cfg.background.backgroundInsets = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
      closeButton.configuration = cfg
      closeButton.onTap { [weak self] in self?.close?() }
      contentView.addSubviews([openButton, shadow, caption, closeButton])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func apply(_ tab: TabItemState, selected: Bool, env: TabCtx) {
      let next = Key(tab: tab, sel: selected, app: TabThemeAppearance(env))
      let cap = MobileTabPicture.capture(tab, in: env)
      guard last != next || picture.cached !== cap else { return }
      if tabID != tab.id { picture.isHidden = false }
      (last, title.value, closeButton.isHidden) = (next, tab.displayTitle, !tab.isClosable)
      (picture.layer.borderWidth, picture.layer.borderColor) = (selected ? 3 : 0, tintColor.cgColor)
      picture.show(tab, capture: cap, env: env)
      icon.show(tab, sel: selected, env: env)
      pane.show(tab.paneNumber, padded: true)
      closeButton.configureAccessibility(
        id: "tab-overview-close-\(tab.id)", label: "Close \(tab.displayTitle)")
      let lbl = tabJoin([tab.paneNumber.map { "Pane \($0)" }, tab.displayTitle])
      openButton.configureAccessibility(
        id: "tab-overview-row-\(tab.id)", label: lbl, value: selected ? "Selected" : nil,
        role: .button, selected: selected)
      accessibilityElements = tab.isClosable ? [openButton, closeButton] : [openButton]
      setNeedsLayout()
    }
    override func tintColorDidChange() {
      super.tintColorDidChange()
      picture.layer.borderColor = tintColor.cgColor
    }
    override func prepareForReuse() {
      super.prepareForReuse()
      picture.clear()
      (last, picture.isHidden, accessibilityElements) = (nil, false, [])
      (open, close, accessibleCommands) = (nil, nil, nil)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      let (box, hgt) = (contentView.bounds, max(16, ceil(title.font.lineHeight)))
      shadow.frame = CGRect(
        x: 0, y: 0, width: box.width, height: max(0, box.height - hgt - Space.small))
      picture.frame = shadow.bounds
      shadow.layer.shadowPath =
        UIBezierPath(roundedRect: shadow.bounds, cornerRadius: Self.corner).cgPath
      let wid = min(
        max(0, box.width - 2 * Space.extraSmall),
        caption.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
      caption.frame = CGRect(x: (box.width - wid) / 2, y: box.height - hgt, width: wid, height: hgt)
      closeButton.frame = CGRect(
        x: isLayoutRightToLeft ? 0 : box.maxX - 44, y: 0, width: 44, height: 44)
      openButton.frame = box
    }
  }
  final class MobileTabPicture: NativeLayoutView {
    private let (image, icon) = (UIImageView(), NativeIcon())
    private let title = NativeLabel(
      font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 2)
    var cached: CGImage? { image.image?.cgImage }
    private var kind: TabKind?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (clipsToBounds, layer.cornerCurve) = (true, .continuous)
      (isUserInteractionEnabled, accessibilityElementsHidden) = (false, true)
      title.align(.center)
      addSubviews([image, icon, title])
    }
    static func capture(_ tab: TabItemState, in env: TabCtx) -> CGImage? {
      tab.kind.allowsOverviewPicture && tab.viewMode != .terminal
        ? env.tabPreviewCapture?.image(for: tab.id) : nil
    }
    func show(_ tab: TabItemState, capture: CGImage?, env: TabCtx) {
      if cached !== capture { image.image = capture.map { UIImage(cgImage: $0) } }
      if tab.kind != kind {
        kind = tab.kind
        let cfg = UIImage.SymbolConfiguration(textStyle: .largeTitle)
        icon.image = UIImage(systemName: tab.kind.systemImage, withConfiguration: cfg)
      }
      title.value = tab.displayTitle
      (icon.isHidden, title.isHidden) = (capture != nil, capture != nil)
      backgroundColor = env.tint(.surface)
      requestLayout()
    }
    func clear() { image.image = nil }
    override func arrange(in rect: CGRect) {
      if let cap = image.image {
        let scale = max(rect.width / cap.size.width, rect.height / cap.size.height)
        let (wid, hgt) = (cap.size.width * scale, cap.size.height * scale)
        image.place(x: (rect.width - wid) / 2, y: 0, width: wid, height: hgt)
      } else {
        let sym = UIFont.preferredFont(forTextStyle: .largeTitle, compatibleWith: traitCollection)
          .pointSize
        let wid = max(0, rect.width - 16)
        let titleH = title.height(for: wid)
        let top = rect.midY - (sym + Space.small + titleH) / 2
        icon.place(x: rect.midX - sym / 2, y: top, width: sym, height: sym)
        title.place(
          x: rect.midX - wid / 2, y: icon.frame.maxY + Space.small, width: wid,
          height: titleH)
      }
    }
  }
  extension TabOverviewAnchor: UIAdaptivePresentationControllerDelegate {
    func presentOverview(
      _ state: TabsState, _ actions: TabActions, _ dismiss: @escaping @MainActor () -> Void,
      _ env: TabCtx
    ) {
      let next = TabGridOverview(state: state, actions: actions, dismiss: dismiss)
      let cap = fallback ?? TabPreviewCapture()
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
      guard grid == nil, let overview, let win = window, win.rootViewController != nil else {
        return
      }
      if let sel = overview.state.selected {
        if let capture {
          capture.capture(sel.id)
        } else {
          env.tabPreviewCapture?.captureOverview(sel, in: win)
        }
      }
      let ctrl = MobileTabOverviewController()
      ctrl.modalPresentationStyle = .overFullScreen
      configureGrid(ctrl, for: overview)
      grid = ctrl
      presentFromFront(ctrl, animated: false)
      ctrl.presentationController?.delegate = self
    }
    private func configureGrid(_ ctrl: MobileTabOverviewController, for overview: TabGridOverview) {
      ctrl.overrideUserInterfaceStyle = env.colorScheme == .dark ? .dark : .light
      ctrl.show(overview, env: env)
      ctrl.view.tintColor = env.tint(.controlTint)
    }
    func presentationControllerDidDismiss(_ ctrl: UIPresentationController) {
      if ctrl.presentedViewController === grid { overview?.dismiss() }
    }
    func stopOverview() {
      overview = nil
      if let cur = grid, cur.presentingViewController != nil, !cur.isBeingDismissed {
        cur.dismiss(animated: false)
      }
      grid = nil
    }
  }
  /// Window-scoped in-memory snapshot cache for tab overview previews.
  @MainActor public final class TabPreviewCapture {
    private let (namespace, images) = (UUID().uuidString + "/", TabThumbnails.shared)
    private var (enabled, sourceID): (Bool, String?)
    private weak var source: UIView?
    /// Creates a window scope sharing the app's bounded thumbnail cache.
    public init(enabled: Bool = true) { (self.enabled, sourceID) = (enabled, nil) }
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
        win.traitCollection.sceneCaptureState != .active,
        win.rootViewController?.presentedViewController == nil
      else { return }
      let box = source.convert(source.bounds, to: win).intersection(win.bounds)
      guard !box.isEmpty, !box.isNull else { return }
      guard !Self.hasSecureField(in: win, box: box, win: win) else {
        forget(id)
        return
      }
      let fmt = UIGraphicsImageRendererFormat()
      let scale = images.scale(for: box.size, screenScale: win.traitCollection.displayScale)
      (fmt.scale, fmt.opaque) = (1, true)
      let pixels = CGSize(
        width: max(1, floor(box.width * scale)), height: max(1, floor(box.height * scale)))
      var drawn = false
      let img = UIGraphicsImageRenderer(size: pixels, format: fmt).image { ctx in
        ctx.cgContext.scaleBy(x: scale, y: scale)
        ctx.cgContext.translateBy(x: -box.minX, y: -box.minY)
        drawn = win.drawHierarchy(in: win.bounds, afterScreenUpdates: false)
      }
      if drawn, let pic = img.cgImage { store(pic, for: id) }
    }
    func store(_ pic: CGImage, for id: String) {
      if enabled { images.store(pic, for: namespace + id) }
    }
    func register(_ view: UIView, id: String, visible: Bool) {
      if visible && enabled {
        (sourceID, source) = (id, view)
      } else if source === view {
        (source, sourceID) = (nil, nil)
      }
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
      if let fld = view as? UITextField, fld.isSecureTextEntry,
        fld.convert(fld.bounds, to: win).intersects(box)
      {
        return true
      }
      return view.subviews.contains { hasSecureField(in: $0, box: box, win: win) }
    }
  }
  extension TabKind {
    /// Whether this tab kind permits capturing an overview preview snapshot.
    public var allowsOverviewPicture: Bool {
      let excluded: [Self] = [
        .browser, .agentBrowser, .remoteBrowser, .terminal, .agentTerminal, .extensionPage, .grid,
      ]
      return !excluded.contains(self)
    }
  }
  extension NativeViewContext {
    /// Active window's account-scoped tab preview capture cache.
    public var tabPreviewCapture: TabPreviewCapture? {
      get { self[PreviewKey.self] }
      set { self[PreviewKey.self] = newValue }
    }
    private enum PreviewKey: NativeContextKey { static let defaultValue: TabPreviewCapture? = nil }
    /// Registers a visible pane view for tab overview snapshot capture.
    public func registerTabPreview(of view: UIView, id: String, allowed: Bool) {
      guard let capture = tabPreviewCapture else { return }
      if !allowed { capture.forget(id) }
      capture.register(view, id: id, visible: allowed && isActiveTabPane && !isTabContentHidden)
    }
  }
#endif
