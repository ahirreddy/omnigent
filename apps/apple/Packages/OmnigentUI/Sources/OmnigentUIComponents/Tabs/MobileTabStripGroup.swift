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
    private var group: MobileTabStripGroup?
    private var environment = EnvironmentValues()
    private var ordered: [String] = []
    private var tabs: [String: TabItemState] = [:]
    private var widths = (selected: TabMetrics.maxWidth, other: TabMetrics.maxWidth)
    private var measuredWidth: CGFloat?
    private var revealSelection = false
    private var didReveal = false
    private let fade = CAGradientLayer()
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
      register(UICollectionViewCell.self, forCellWithReuseIdentifier: "Tab")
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
          includesSelected: group.section.activeID.map { tabs[$0] != nil } == true)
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
      guard let group, let tab = tabs[id] else { return }
      let section = group.section
      let active = id == section.activeID
      let selected = active && section.isFocused
      let environment = environment
      let canCloseToRight = !group.pinned && id != ordered.last
      let pinnedWidth = group.pinned ? TabMetrics.pinnedWidth : nil
      let scope = group.scope
      cell.contentConfiguration = UIHostingConfiguration {
        TabItemView(
          tab: tab, isSelected: selected, width: pinnedWidth, actions: section.actions,
          canCloseToRight: canCloseToRight,
          isVisibleInOtherPane: !selected && (tab.paneNumber != nil || active),
          isSplit: section.isSplit, isInTitlebar: section.isInTitlebar,
          numberedPanes: section.numberedPanes
        )
        .tabReorder(id, in: scope, move: section.moveDroppedTab)
        .environment(\.self, environment)
        .id(id)
      }
      .margins(.all, 0)
      .background(.clear)
    }

    private func updateFade() {
      guard isScrollEnabled, bounds.width > 0 else {
        layer.mask = nil
        return
      }
      let left = bounds.minX > 1
      let right = bounds.maxX < contentSize.width - 1
      guard left || right else {
        layer.mask = nil
        return
      }
      let edge = min(0.5, TabOverflowFade.width / bounds.width)
      let solid = UIColor.black.cgColor
      let clear = UIColor.clear.cgColor
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      fade.frame = bounds
      fade.colors = [left ? clear : solid, solid, solid, right ? clear : solid]
      fade.locations = [0, edge, 1 - edge, 1].map { .init(value: Double($0)) }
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
