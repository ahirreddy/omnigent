#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileTabGridReference {
    weak var controller: MobileTabGridController?
  }

  struct MobileTabGrid: UIViewControllerRepresentable {
    let state: TabsState
    let matches: [TabItemState]
    let actions: TabActions
    let reference: MobileTabGridReference
    let open: (String) -> Void
    let move: (String, String) -> Bool

    func makeUIViewController(context: Context) -> MobileTabGridController {
      let controller = MobileTabGridController(collectionViewLayout: MobileTabGridLayout())
      reference.controller = controller
      return controller
    }

    func updateUIViewController(_ controller: MobileTabGridController, context: Context) {
      controller.update(self, environment: context.environment)
    }
  }

  final class MobileTabGridController: UICollectionViewController {
    private(set) var grid: MobileTabGrid?
    private(set) var environment = EnvironmentValues()
    let scope = UUID()
    private(set) var tabs: [String: TabItemState] = [:]
    private var ordered: [String] = []
    private var selected: String?
    private var didOpen = false
    let transition = MobileTabGridZoom()

    typealias Source = UICollectionViewDiffableDataSource<Int, String>
    lazy var source = Source(collectionView: collectionView) { [weak self] list, path, id in
      let cell = list.dequeueReusableCell(withReuseIdentifier: "Tab", for: path)
      guard let self, let card = cell as? MobileTabGridCell else { return cell }
      configure(card, id: id)
      return card
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      collectionView.backgroundColor = .clear
      collectionView.keyboardDismissMode = .interactive
      collectionView.allowsFocus = true
      collectionView.selectionFollowsFocus = false
      collectionView.alwaysBounceVertical = true
      collectionView.dragInteractionEnabled = true
      collectionView.dragDelegate = self
      collectionView.dropDelegate = self
      collectionView.register(MobileTabGridCell.self, forCellWithReuseIdentifier: "Tab")
      _ = source
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(textSizeChanged))
    }

    @objc private func textSizeChanged() { collectionView.collectionViewLayout.invalidateLayout() }

    func update(_ next: MobileTabGrid, environment: EnvironmentValues) {
      loadViewIfNeeded()
      let matchesChanged = grid?.matches != next.matches
      grid = next
      self.environment = environment
      selected = next.state.selectedID
      if matchesChanged {
        var byID: [String: TabItemState] = [:]
        let ids = next.matches.compactMap { tab -> String? in
          guard byID[tab.id] == nil else { return nil }
          byID[tab.id] = tab
          return tab.id
        }
        tabs = byID
        if ids != ordered {
          ordered = ids
          var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
          snapshot.appendSections([0])
          snapshot.appendItems(ids)
          source.apply(
            snapshot, animatingDifferences: didOpen && !environment.accessibilityReduceMotion)
        }
      }
      // Cells compare their own presentation. A new theme, account scope or thumbnail can arrive
      // even when every tab keeps the same ID.
      for case let cell as MobileTabGridCell in collectionView.visibleCells {
        if let id = cell.tabID, tabs[id] != nil { configure(cell, id: id) }
      }
    }

    private func configure(_ cell: MobileTabGridCell, id: String) {
      guard let tab = tabs[id] else { return }
      cell.apply(tab, selected: selected == id, environment: environment)
      cell.open = { [weak self] in self?.openTab(id) }
      cell.close = { [weak self] in self?.closeTab(id) }
      cell.accessibleCommands = { [weak self] in self?.accessibleCommands(for: id) ?? [] }
    }

    private func openTab(_ id: String) {
      guard tabs[id] != nil else { return }
      grid?.open(id)
    }

    private func closeTab(_ id: String) {
      guard tabs[id]?.isClosable == true else { return }
      environment.tabPreviewCapture?.forget(id)
      grid?.actions.close(id)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      guard !didOpen, grid != nil else { return }
      didOpen = true
      collectionView.collectionViewLayout.invalidateLayout()
      if let selected { zoom(id: selected, opening: true, completion: {}) }
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      transition.cancel()
    }

    override func collectionView(
      _ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath
    ) {
      collectionView.deselectItem(at: indexPath, animated: false)
      if let id = source.itemIdentifier(for: indexPath) { openTab(id) }
    }

    override func collectionView(
      _ collectionView: UICollectionView, performPrimaryActionForItemAt indexPath: IndexPath
    ) {
      if let id = source.itemIdentifier(for: indexPath) { openTab(id) }
    }

    func zoom(id: String, opening: Bool, completion: @escaping () -> Void) {
      transition.cancel()
      guard let tab = tabs[id], let path = source.indexPath(for: id),
        view.window != nil
      else {
        completion()
        return
      }
      collectionView.layoutIfNeeded()
      if opening || collectionView.cellForItem(at: path) == nil {
        collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
        collectionView.layoutIfNeeded()
      }
      guard !environment.accessibilityReduceMotion,
        let cell = collectionView.cellForItem(at: path) as? MobileTabGridCell,
        cell.tabID == id
      else {
        completion()
        return
      }
      transition.run(
        tab, cell: cell, environment: environment, opening: opening,
        completion: completion)
    }
  }

  extension MobileTabGridController: UICollectionViewDelegateFlowLayout {
    func collectionView(
      _ list: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
      let width = MobileTabGridLayout.width(in: list)
      let window = list.window?.bounds.size ?? list.bounds.size
      let caption = UIFont.preferredFont(
        forTextStyle: .caption1, compatibleWith: list.traitCollection)
      let photo = width * max(1, window.height) / max(1, window.width)
      return CGSize(
        width: width, height: ceil(photo) + Theme.Spacing.small + max(16, ceil(caption.lineHeight)))
    }

    func collectionView(
      _ list: UICollectionView, layout: UICollectionViewLayout, insetForSectionAt section: Int
    ) -> UIEdgeInsets {
      let count = CGFloat(
        TabGridLayout.columns(width: MobileTabGridLayout.availableWidth(in: list)))
      let width = MobileTabGridLayout.width(in: list)
      let spacing = TabGridLayout.spacing
      let margin = max(
        0,
        (MobileTabGridLayout.availableWidth(in: list) - width * count - spacing * (count - 1)) / 2)
      return UIEdgeInsets(top: spacing, left: margin, bottom: spacing, right: margin)
    }
  }

  final class MobileTabGridLayout: UICollectionViewFlowLayout {
    override init() {
      super.init()
      minimumLineSpacing = 20
      minimumInteritemSpacing = TabGridLayout.spacing
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func availableWidth(in list: UICollectionView) -> CGFloat {
      max(0, list.bounds.width - list.adjustedContentInset.left - list.adjustedContentInset.right)
    }

    static func width(in list: UICollectionView) -> CGFloat {
      max(1, floor(TabGridLayout.cardWidth(width: availableWidth(in: list))))
    }

    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      newBounds.size != collectionView?.bounds.size
    }
  }
#endif
