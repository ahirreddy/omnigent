#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  /// The window presents this overview above the tab pages. The collection keeps the card zoom.
  struct TabGridOverview {
    let state: TabsState
    let actions: TabActions
    let dismiss: @MainActor () -> Void

    @discardableResult
    func move(_ source: String, onto target: String) -> Bool {
      state.reorder(source, onto: target, using: actions)
    }
  }

  final class MobileTabOverviewController: UIViewController {
    private let grid = MobileTabGridController(collectionViewLayout: MobileTabGridLayout())
    private let bars = MobileTabOverviewBars()
    private var searchCoordinator: SearchField.Coordinator?
    private var presentation: TabGridOverview?
    private var environment = NativeViewContext()
    private var searchIndex = TabOverviewSearchIndex()
    private var query = ""
    private var matches: [TabItemState] = []
    private var isClosing = false

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemGroupedBackground
      view.accessibilityIdentifier = "tab-overview-sheet"
      view.accessibilityContainerType = .semanticGroup
      view.accessibilityViewIsModal = true
      let search = SearchField(
        "Search tabs",
        text: NativeValue(
          get: { [weak self] in self?.query ?? "" },
          set: { [weak self] in self?.search($0) }), identifier: "tab-overview-search",
        submit: { [weak self] in self?.submit() })
      let coordinator = search.makeCoordinator()
      searchCoordinator = coordinator
      addChild(grid)
      bars.install(
        in: view, collection: grid.view, search: search.makeTextField(delegate: coordinator),
        actions: .init(
          newTab: { [weak self] in self?.newTab() }, done: { [weak self] in self?.done() },
          reopen: { [weak self] in self?.reopen() }))
      grid.didMove(toParent: self)
    }

    func show(_ next: TabGridOverview, environment: NativeViewContext) {
      loadViewIfNeeded()
      let changed = presentation?.state.tabs != next.state.tabs
      self.environment = environment
      presentation = next
      if changed {
        searchIndex.replaceTabs(next.state.tabs)
        matches = searchIndex.matches(query)
      }
      refresh(next)
    }

    private func search(_ query: String) {
      guard query != self.query, let presentation else { return }
      self.query = query
      matches = searchIndex.matches(query)
      refresh(presentation)
    }

    private func refresh(_ next: TabGridOverview) {
      grid.update(
        MobileTabGrid(
          state: next.state, matches: matches, actions: next.actions,
          open: { [weak self] in self?.open($0) }, move: next.move),
        environment: environment)
      bars.update(
        query: query, total: next.state.tabs.count, matches: matches.count,
        canReopen: next.actions.reopenClosed != nil && !next.state.recentlyClosed.isEmpty,
        environment: environment)
    }

    private func submit() {
      guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        let first = matches.first
      else { return }
      open(first.id)
    }

    override func accessibilityPerformEscape() -> Bool {
      done()
      return true
    }

    private func done() {
      open(presentation?.state.selectedID ?? presentation?.state.tabs.first?.id)
    }

    private func open(_ tabID: String?) {
      guard !isClosing, let presentation else { return }
      isClosing = true
      guard let tabID, grid.tabs[tabID] != nil else {
        presentation.dismiss()
        return
      }
      if tabID != presentation.state.selectedID { presentation.actions.select(tabID) }
      grid.zoom(id: tabID, opening: false, completion: presentation.dismiss)
    }

    private func newTab() {
      guard !isClosing, let presentation else { return }
      isClosing = true
      presentation.actions.newTab()
      presentation.dismiss()
    }

    private func reopen() {
      guard !isClosing, let presentation, !presentation.state.recentlyClosed.isEmpty,
        let reopen = presentation.actions.reopenClosed
      else { return }
      isClosing = true
      reopen()
      presentation.dismiss()
    }
  }

  // MARK: - MobileTabGrid

  /// A snapshot and the commands that apply to the displayed collection.
  struct MobileTabGrid {
    let state: TabsState
    let matches: [TabItemState]
    let actions: TabActions
    let open: (String) -> Void
    let move: (String, String) -> Bool
  }

  final class MobileTabGridController: UICollectionViewController {
    private(set) var grid: MobileTabGrid?
    private(set) var environment = NativeViewContext()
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

    func update(_ next: MobileTabGrid, environment: NativeViewContext) {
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
      if !didOpen, let layout = collectionView.collectionViewLayout as? MobileTabGridLayout {
        layout.openingTabID = selected == ordered.first ? nil : selected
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
      (collectionView.collectionViewLayout as? MobileTabGridLayout)?.openingTabID = nil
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
    var openingTabID: String?

    override func prepare() {
      super.prepare()
      guard let openingTabID, let list = collectionView, list.window != nil, !list.bounds.isEmpty,
        let source = list.dataSource as? MobileTabGridController.Source,
        let path = source.indexPath(for: openingTabID),
        let card = super.layoutAttributesForItem(at: path)
      else { return }
      let insets = list.adjustedContentInset
      let viewportHeight = list.bounds.height - insets.top - insets.bottom
      guard viewportHeight > 0 else { return }
      self.openingTabID = nil
      // Position before UIKit asks for visible cards, especially when opening near the end.
      let center = card.frame.midY - viewportHeight / 2 - insets.top
      let bottom = super.collectionViewContentSize.height - list.bounds.height + insets.bottom
      let offset = max(-insets.top, min(center, bottom))
      if list.contentOffset.y != offset { list.contentOffset.y = offset }
    }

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

  // MARK: - MobileTabGridCell

  final class MobileTabGridCell: UICollectionViewCell {
    static let corner: CGFloat = 16
    let picture = MobileTabPicture()
    let closeButton = UIButton(type: .system)
    private let shadow = UIView()
    private let caption = UIStackView()
    private let pane = UILabel()
    private let icon = MobileTabIcon()
    private let title = UILabel()
    private lazy var openButton: UIButton = {
      let button = TouchPrimaryActionButton(type: .custom)
      button.addTarget(self, action: #selector(openTapped), for: .primaryActionTriggered)
      button.accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let id = tabID else { return [] }
        return accessibleCommands?().map { item in
          UIAccessibilityCustomAction(name: item.title) { [weak self] _ in
            guard self?.tabID == id else { return false }
            item.run()
            return true
          }
        }
      }
      return button
    }()
    private struct Display: Equatable {
      let tab: TabItemState
      let selected: Bool
      let scheme: InterfaceScheme
      let contrast: InterfaceContrast
      let theme: OmnigentTheme
    }

    private var display: Display?
    var tabID: String? { display?.tab.id }
    var open: (() -> Void)?
    var close: (() -> Void)?
    var accessibleCommands: (() -> [TabMenuEntry.Item])?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = false
      shadow.isUserInteractionEnabled = false
      shadow.layer.shadowColor = UIColor.black.cgColor
      shadow.layer.shadowOpacity = 0.15
      shadow.layer.shadowRadius = 6
      shadow.layer.shadowOffset = CGSize(width: 0, height: 2)
      picture.layer.cornerRadius = Self.corner
      shadow.addSubview(picture)
      pane.backgroundColor = .quaternarySystemFill
      pane.font = .preferredFont(forTextStyle: .caption2)
      pane.adjustsFontForContentSizeCategory = true
      pane.layer.cornerRadius = 3
      pane.layer.masksToBounds = true
      pane.textAlignment = .center
      pane.setContentCompressionResistancePriority(.required, for: .horizontal)
      title.font = .preferredFont(forTextStyle: .caption1)
      title.adjustsFontForContentSizeCategory = true
      title.lineBreakMode = .byTruncatingTail
      caption.axis = .horizontal
      caption.alignment = .center
      caption.spacing = Theme.Spacing.extraSmall
      caption.isUserInteractionEnabled = false
      for child in [pane, icon, title] { caption.addArrangedSubview(child) }
      var config = UIButton.Configuration.plain()
      config.image = UIImage(
        systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
      config.baseForegroundColor = .label
      config.contentInsets = .zero
      config.background.visualEffect = UIBlurEffect(style: .regular)
      config.background.cornerRadius = 12
      config.background.backgroundInsets = NSDirectionalEdgeInsets(
        top: 10, leading: 10, bottom: 10, trailing: 10)
      closeButton.configuration = config
      closeButton.addTarget(self, action: #selector(closeTapped), for: .primaryActionTriggered)
      caption.accessibilityElementsHidden = true
      shadow.accessibilityElementsHidden = true
      for child in [openButton, shadow, caption, closeButton] { contentView.addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ tab: TabItemState, selected: Bool, environment: NativeViewContext) {
      let next = Display(
        tab: tab, selected: selected, scheme: environment.colorScheme,
        contrast: environment.colorSchemeContrast, theme: environment.omnigentTheme)
      let capture = MobileTabPicture.capture(tab, in: environment)
      guard display != next || picture.cached !== capture else { return }
      if tabID != tab.id { picture.isHidden = false }
      display = next
      title.text = tab.displayTitle
      picture.show(tab, capture: capture, environment: environment)
      picture.layer.borderWidth = selected ? 3 : 0
      picture.layer.borderColor = tintColor.cgColor
      icon.apply(tab, selected: selected, environment: environment)
      pane.isHidden = tab.paneNumber == nil
      pane.text = tab.paneNumber.map { " \($0) " }
      closeButton.isHidden = !tab.isClosable
      closeButton.accessibilityLabel = "Close \(tab.displayTitle)"
      closeButton.accessibilityIdentifier = "tab-overview-close-\(tab.id)"
      openButton.accessibilityIdentifier = "tab-overview-row-\(tab.id)"
      openButton.accessibilityLabel = [tab.paneNumber.map { "Pane \($0)" }, tab.displayTitle]
        .compactMap(\.self).joined(separator: ", ")
      openButton.accessibilityTraits = selected ? [.button, .selected] : [.button]
      openButton.accessibilityValue = selected ? "Selected" : nil
      accessibilityElements = tab.isClosable ? [openButton, closeButton] : [openButton]
      setNeedsLayout()
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      picture.layer.borderColor = tintColor.cgColor
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      display = nil
      picture.clear()
      picture.isHidden = false
      open = nil
      close = nil
      accessibleCommands = nil
      accessibilityElements = []
    }

    @objc private func openTapped() { open?() }
    @objc private func closeTapped() { close?() }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let height = max(16, ceil(title.font.lineHeight))
      shadow.frame = CGRect(
        x: 0, y: 0, width: bounds.width,
        height: max(0, bounds.height - height - Theme.Spacing.small))
      picture.frame = shadow.bounds
      shadow.layer.shadowPath =
        UIBezierPath(roundedRect: shadow.bounds, cornerRadius: Self.corner).cgPath
      let width = min(
        max(0, bounds.width - 2 * Theme.Spacing.extraSmall),
        caption.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
      caption.frame = CGRect(
        x: (bounds.width - width) / 2, y: bounds.height - height, width: width, height: height)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      closeButton.frame = CGRect(x: rtl ? 0 : bounds.maxX - 44, y: 0, width: 44, height: 44)
      openButton.frame = bounds
    }
  }

  // MARK: - MobileTabGridInteractions

  extension MobileTabGridController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(
      _ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession,
      at path: IndexPath
    ) -> [UIDragItem] {
      guard let id = source.itemIdentifier(for: path) else { return [] }
      return [TabReorderDrag(scope: scope, tab: id).dragItem()]
    }

    func collectionView(
      _ collectionView: UICollectionView,
      dragSessionIsRestrictedToDraggingApplication session: any UIDragSession
    ) -> Bool {
      true
    }

    func collectionView(
      _ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession,
      withDestinationIndexPath destination: IndexPath?
    ) -> UICollectionViewDropProposal {
      guard let move = drop(session.items, onto: destination),
        grid?.state.overviewMoveIndex(for: move.from, onto: move.to) != nil
      else {
        return UICollectionViewDropProposal(operation: .cancel)
      }
      return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(
      _ collectionView: UICollectionView,
      performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {
      guard let destination = coordinator.destinationIndexPath,
        let move = drop(coordinator.items.map(\.dragItem), onto: destination),
        grid?.move(move.from, move.to) == true
      else { return }
      coordinator.drop(move.item, toItemAt: destination)
    }

    private struct Move {
      let item: UIDragItem
      let from: String
      let to: String
    }

    private func drop(_ items: [UIDragItem], onto destination: IndexPath?) -> Move? {
      guard items.count == 1, let item = items.first,
        let payload = item.localObject as? TabReorderDrag,
        let from = TabReorderDrag.source(in: [payload], scope: scope),
        let destination, let to = source.itemIdentifier(for: destination)
      else { return nil }
      return Move(item: item, from: from, to: to)
    }

    func moveEntries(for id: String) -> [TabMenuEntry.Item] {
      guard let grid, let index = grid.matches.firstIndex(where: { $0.id == id }) else { return [] }
      let before = grid.matches[..<index].last {
        grid.state.overviewMoveIndex(for: id, onto: $0.id) != nil
      }
      let after = grid.matches[(index + 1)...].first {
        grid.state.overviewMoveIndex(for: id, onto: $0.id) != nil
      }
      var items: [TabMenuEntry.Item] = []
      if let before {
        items.append(
          .init(title: "Move Earlier", symbol: "arrow.backward") { [weak self] in
            _ = self?.grid?.move(id, before.id)
          })
      }
      if let after {
        items.append(
          .init(title: "Move Later", symbol: "arrow.forward") { [weak self] in
            _ = self?.grid?.move(id, after.id)
          })
      }
      return items
    }

    override func collectionView(
      _ collectionView: UICollectionView,
      contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard indexPaths.count == 1, let path = indexPaths.first,
        let id = source.itemIdentifier(for: path)
      else { return nil }
      let provider: UIContextMenuActionProvider = { [weak self] _ in self?.menu(for: id) }
      return UIContextMenuConfiguration(
        identifier: nil, previewProvider: nil, actionProvider: provider)
    }

    private func entries(for id: String) -> [TabMenuEntry] {
      guard let tab = tabs[id], let grid else { return [] }
      let tabMenu = TabContextMenu(
        tab: tab, actions: grid.actions,
        canCloseToRight: grid.state.unpinned.last?.id != id, isSplit: grid.state.split != nil,
        numberedPanes: grid.state.numberedPanes)
      return moveEntries(for: id).map(TabMenuEntry.action)
        + tabMenu.commands(copy: environment.copyWithConfirmation)
    }

    func menu(for id: String) -> UIMenu? { MobileTabMenu.menu(entries(for: id)) }

    func accessibleCommands(for id: String) -> [TabMenuEntry.Item] {
      MobileTabMenu.accessible(entries(for: id))
    }
  }

  // MARK: - MobileTabPicture

  /// A card and its zoom read only the last permitted capture in this window.
  final class MobileTabPicture: UIView {
    private let image = UIImageView()
    private let icon = UIImageView()
    private let title = UILabel()
    var cached: CGImage? { image.image?.cgImage }
    private var kind: TabKind?

    override init(frame: CGRect) {
      super.init(frame: frame)
      clipsToBounds = true
      layer.cornerCurve = .continuous
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
      icon.contentMode = .scaleAspectFit
      icon.tintColor = .secondaryLabel
      title.textAlignment = .center
      title.numberOfLines = 2
      title.font = .preferredFont(forTextStyle: .caption1)
      title.adjustsFontForContentSizeCategory = true
      title.textColor = .secondaryLabel
      for child in [image, icon, title] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func capture(_ tab: TabItemState, in environment: NativeViewContext) -> CGImage? {
      guard tab.kind.allowsOverviewPicture, tab.viewMode != .terminal else { return nil }
      return environment.tabPreviewCapture?.image(for: tab.id)
    }

    func show(_ tab: TabItemState, capture: CGImage?, environment: NativeViewContext) {
      if cached !== capture {
        image.image = capture.map { UIImage(cgImage: $0) }
      }
      if tab.kind != kind {
        kind = tab.kind
        icon.image = UIImage(
          systemName: tab.kind.systemImage,
          withConfiguration: UIImage.SymbolConfiguration(textStyle: .largeTitle))
      }
      title.text = tab.displayTitle
      icon.isHidden = capture != nil
      title.isHidden = capture != nil
      backgroundColor = ThemeColor.surface.resolve(in: environment)
      setNeedsLayout()
    }

    func clear() {
      image.image = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if let captured = image.image {
        let scale = max(bounds.width / captured.size.width, bounds.height / captured.size.height)
        let size = CGSize(width: captured.size.width * scale, height: captured.size.height * scale)
        image.frame = CGRect(
          x: (bounds.width - size.width) / 2, y: 0, width: size.width, height: size.height)
      } else {
        let symbol = UIFont.preferredFont(
          forTextStyle: .largeTitle, compatibleWith: traitCollection
        ).pointSize
        let width = max(0, bounds.width - 16)
        let size = title.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let top = bounds.midY - (symbol + Theme.Spacing.small + size.height) / 2
        icon.frame = CGRect(x: bounds.midX - symbol / 2, y: top, width: symbol, height: symbol)
        title.frame = CGRect(
          x: bounds.midX - width / 2, y: icon.frame.maxY + Theme.Spacing.small, width: width,
          height: size.height)
      }
    }
  }

  final class MobileTabGridZoom {
    private weak var original: MobileTabPicture?
    private var overlay: MobileTabPicture?
    private var animator: UIViewPropertyAnimator?

    func cancel() {
      animator?.stopAnimation(true)
      animator = nil
      original?.isHidden = false
      original = nil
      overlay?.removeFromSuperview()
      overlay = nil
    }

    func run(
      _ tab: TabItemState, cell: MobileTabGridCell,
      environment: NativeViewContext, opening: Bool, completion: @escaping () -> Void
    ) {
      guard let window = cell.window else {
        completion()
        return
      }
      let thumbnail = cell.picture
      let frame = thumbnail.convert(thumbnail.bounds, to: window)
      guard !frame.isEmpty else {
        completion()
        return
      }
      let snapshot = MobileTabPicture(frame: opening ? window.bounds : frame)
      snapshot.show(
        tab, capture: MobileTabPicture.capture(tab, in: environment), environment: environment)
      snapshot.layer.cornerRadius = opening ? 0 : MobileTabGridCell.corner
      window.addSubview(snapshot)
      snapshot.layoutIfNeeded()
      thumbnail.isHidden = true
      original = thumbnail
      overlay = snapshot
      let animation = UIViewPropertyAnimator(duration: opening ? 0.35 : 0.3, dampingRatio: 0.92) {
        snapshot.frame = opening ? frame : window.bounds
        snapshot.layer.cornerRadius = opening ? MobileTabGridCell.corner : 0
        snapshot.layoutIfNeeded()
      }
      animator = animation
      animation.addCompletion { [weak self] _ in
        self?.original?.isHidden = false
        snapshot.removeFromSuperview()
        self?.overlay = nil
        self?.original = nil
        self?.animator = nil
        completion()
      }
      animation.startAnimation()
    }
  }
#endif
