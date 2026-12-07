#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileTabStripGroup: UIViewRepresentable {
    let section: TabStripSection
    let tabs: [TabItemState]
    let scope: UUID
    let pinned: Bool

    func makeUIView(context: Context) -> MobileTabStripList { MobileTabStripList() }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MobileTabStripList, context: Context)
      -> CGSize?
    {
      CGSize(width: proposal.width ?? uiView.bounds.width, height: TabMetrics.height)
    }

    func updateUIView(_ list: MobileTabStripList, context: Context) {
      list.update(self, environment: context.environment)
    }
  }

  final class MobileTabStripList: UICollectionView, UICollectionViewDelegateFlowLayout,
    UIGestureRecognizerDelegate
  {
    private(set) var group: MobileTabStripGroup?
    private var environment = EnvironmentValues()
    private var ordered: [String] = []
    private var tabs: [String: TabItemState] = [:]
    private var widths = (selected: TabMetrics.maxWidth, other: TabMetrics.maxWidth)
    private var measuredWidth: CGFloat?
    private var revealSelection = false
    private var didReveal = false
    private let fade = CAGradientLayer()
    private var fadedEdges: UIRectEdge = []
    private typealias Source = UICollectionViewDiffableDataSource<Int, String>
    private lazy var source = Source(collectionView: self) { [weak self] list, path, id in
      let cell = list.dequeueReusableCell(withReuseIdentifier: "Tab", for: path)
      self?.configure(cell, id: id)
      return cell
    }

    init() {
      let layout = StripLayout()
      layout.scrollDirection = .horizontal
      layout.minimumLineSpacing = TabMetrics.spacing
      layout.minimumInteritemSpacing = 0
      super.init(frame: .zero, collectionViewLayout: layout)
      backgroundColor = .clear
      contentInsetAdjustmentBehavior = .never
      showsHorizontalScrollIndicator = false
      showsVerticalScrollIndicator = false
      allowsSelection = false
      delegate = self
      dragInteractionEnabled = true
      dragDelegate = self
      dropDelegate = self
      register(MobileTabStripCell.self, forCellWithReuseIdentifier: "Tab")
      _ = source
      fade.startPoint = CGPoint(x: 0, y: 0.5)
      fade.endPoint = CGPoint(x: 1, y: 0.5)
      let open = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
      open.numberOfTapsRequired = 2
      open.delegate = self
      addGestureRecognizer(open)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ next: MobileTabStripGroup, environment: EnvironmentValues) {
      let selectedChanged = group?.section.activeID != next.section.activeID
      let tabsChanged = group?.tabs != next.tabs
      if self.environment.usesPhoneTabMenu != environment.usesPhoneTabMenu {
        measuredWidth = nil
        revealSelection = true
      }
      group = next
      self.environment = environment
      if isScrollEnabled == next.pinned { isScrollEnabled = !next.pinned }
      if tabsChanged {
        var byID: [String: TabItemState] = [:]
        let ids = next.tabs.compactMap { tab -> String? in
          guard byID[tab.id] == nil else { return nil }
          byID[tab.id] = tab
          return tab.id
        }
        tabs = byID
        if ids != ordered {
          let activeWasMissing = next.section.activeID.map { !ordered.contains($0) } == true
          ordered = ids
          var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
          snapshot.appendSections([0])
          snapshot.appendItems(ids)
          measuredWidth = nil
          revealSelection = revealSelection || activeWasMissing
          source.apply(snapshot, animatingDifferences: false)
        }
      }
      if selectedChanged {
        measuredWidth = nil
        revealSelection = true
      }
      updateWidths()
      for path in indexPathsForVisibleItems {
        if let id = source.itemIdentifier(for: path), let cell = cellForItem(at: path) {
          configure(cell, id: id)
        }
      }
      setNeedsLayout()
    }

    private func updateWidths() {
      guard measuredWidth != bounds.width, let group, bounds.width > 0 else { return }
      measuredWidth = bounds.width
      widths =
        group.pinned
        ? (TabMetrics.pinnedWidth, TabMetrics.pinnedWidth)
        : TabStrip.widths(
          available: bounds.width, count: ordered.count,
          includesSelected: group.section.activeID.map { tabs[$0] != nil } == true,
          compact: environment.usesPhoneTabMenu)
      collectionViewLayout.invalidateLayout()
    }

    override func layoutSubviews() {
      updateWidths()
      super.layoutSubviews()
      if revealSelection, bounds.width > 0, bounds.height > 0, window != nil,
        let id = group?.section.activeID,
        let path = source.indexPath(for: id), let item = layoutAttributesForItem(at: path)
      {
        revealSelection = false
        let distance = max(bounds.minX - item.frame.minX, item.frame.maxX - bounds.maxX)
        if distance > 0.5 {
          // A long animation would construct tabs the reader only passes on the way.
          let animated =
            didReveal && !environment.accessibilityReduceMotion && distance <= bounds.width
          scrollToItem(at: path, at: [], animated: animated)
        }
        didReveal = true
      }
      updateFade()
    }

    func collectionView(
      _ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
      sizeForItemAt path: IndexPath
    ) -> CGSize {
      let active = source.itemIdentifier(for: path) == group?.section.activeID
      return CGSize(width: active ? widths.selected : widths.other, height: TabMetrics.height)
    }

    private func configure(_ cell: UICollectionViewCell, id: String) {
      guard let group, let tab = tabs[id], let cell = cell as? MobileTabStripCell else { return }
      let section = group.section
      let active = id == section.activeID
      let selected = active && section.isFocused
      cell.show(
        tab, selected: selected, shown: !selected && (active || tab.paneNumber != nil),
        offersModes: !environment.usesPhoneTabMenu && section.actions.setViewMode != nil,
        environment: environment)
      cell.perform = { [weak self] id, action in
        guard let self, let tab = tabs[id], let actions = self.group?.section.actions else {
          return
        }
        switch action {
        case .select: actions.select(id)
        case .close: if tab.isClosable && !tab.isPinned { actions.close(id) }
        case .mode(let mode):
          if tab.viewMode != nil && !tab.isPinned { actions.setViewMode?(id, mode) }
        }
      }
      cell.commands = { [weak self] id in MobileTabMenu.accessible(self?.entries(for: id) ?? []) }
    }

    func tabID(at path: IndexPath) -> String? { source.itemIdentifier(for: path) }

    func entries(for id: String) -> [TabMenuEntry] {
      guard let group, let tab = tabs[id] else { return [] }
      return TabContextMenu(
        tab: tab, actions: group.section.actions,
        canCloseToRight: !group.pinned && id != ordered.last,
        isSplit: group.section.isSplit, numberedPanes: group.section.numberedPanes
      )
      .commands(copy: environment.copyWithConfirmation)
    }

    private func updateFade() {
      guard isScrollEnabled, bounds.width > 0 else {
        if layer.mask != nil { layer.mask = nil }
        return
      }
      let left = bounds.minX > 1
      let right = bounds.maxX < contentSize.width - 1
      guard left || right else {
        if layer.mask != nil { layer.mask = nil }
        return
      }
      let edges: UIRectEdge = left ? (right ? [.left, .right] : .left) : .right
      let resized = fade.bounds.width != bounds.width
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      if fade.frame != bounds { fade.frame = bounds }
      if resized {
        let edge = min(0.5, TabOverflowFade.width / bounds.width)
        fade.locations = [0, edge, 1 - edge, 1].map { .init(value: Double($0)) }
      }
      if fadedEdges != edges {
        let solid = UIColor.black.cgColor
        let clear = UIColor.clear.cgColor
        fade.colors = [left ? clear : solid, solid, solid, right ? clear : solid]
        fadedEdges = edges
      }
      if layer.mask !== fade { layer.mask = fade }
      CATransaction.commit()
    }

    @objc private func doubleTap() { group?.section.actions.newTab() }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool
    {
      group?.pinned == false && indexPathForItem(at: touch.location(in: self)) == nil
    }

    private final class StripLayout: UICollectionViewFlowLayout {
      override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
    }
  }
#endif
