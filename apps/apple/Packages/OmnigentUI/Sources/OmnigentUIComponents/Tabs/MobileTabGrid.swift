#if os(iOS)
  import CoreTransferable
  import OmnigentCoreFFI
  public import OmnigentPlatform
  public import UIKit

  struct TabGridOverview: NativeControlConfiguration {
    let state: TabsState
    let actions: TabActions
    let dismiss: @MainActor () -> Void
    typealias Coordinator = Void
    typealias Control = MobileTabOverviewController
    func makeControl(context: Context) -> Control { Control() }
    func refresh(_ control: Control, context: Context) {
      control.show(self, environment: context.environment)
    }
    @discardableResult
    func move(_ source: String, onto target: String) -> Bool {
      state.reorder(source, onto: target, using: actions)
    }
  }

  final class MobileTabOverviewController: UIViewController, UICollectionViewDelegateFlowLayout,
    UICollectionViewDragDelegate, UICollectionViewDropDelegate
  {
    typealias Source = UICollectionViewDiffableDataSource<Int, String>
    private let collectionView = UICollectionView(
      frame: .zero, collectionViewLayout: MobileTabGridLayout())
    private let header = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let footer = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let addButton = TouchPrimaryActionButton(type: .system)
    private let doneButton = TouchPrimaryActionButton(type: .system)
    private let countLabel = UILabel()
    private var searchField: UISearchTextField?
    private var emptyView: UIContentUnavailableView?
    private var searchCoordinator: SearchField.Coordinator?
    private var presentation: TabGridOverview?
    private var environment = NativeViewContext()
    private var searchIndex = TabOverviewSearchIndex()
    private var query = ""
    private var matches: [TabItemState] = []
    private var tabs: [String: TabItemState] = [:]
    private var ordered: [String] = []
    private var locale: Locale?
    private var didOpen = false
    private var isClosing = false
    private let scope = UUID()
    private let transition = MobileTabGridZoom()
    private lazy var source = Source(collectionView: collectionView) { [weak self] list, path, id in
      let cell = list.dequeueReusableCell(withReuseIdentifier: "Tab", for: path)
      if let self, let card = cell as? MobileTabGridCell { configure(card, id: id) }
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      (
        view.backgroundColor, view.accessibilityIdentifier, view.accessibilityContainerType,
        view.accessibilityViewIsModal, collectionView.backgroundColor,
        collectionView.keyboardDismissMode, collectionView.allowsFocus,
        collectionView.selectionFollowsFocus, collectionView.alwaysBounceVertical,
        collectionView.dragInteractionEnabled, collectionView.delegate,
        collectionView.dragDelegate, collectionView.dropDelegate
      ) = (
        .systemGroupedBackground, "tab-overview-sheet", .semanticGroup, true, .clear, .interactive,
        true, false, true, true, self, self, self
      )
      collectionView.register(MobileTabGridCell.self, forCellWithReuseIdentifier: "Tab")
      _ = source
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(textSizeChanged))
      let search = SearchField(
        "Search tabs",
        text: NativeValue(
          get: { [weak self] in self?.query ?? "" }, set: { [weak self] in self?.search($0) }),
        identifier: "tab-overview-search", submit: { [weak self] in self?.submit() })
      let coordinator = search.makeCoordinator()
      let field = search.makeTextField(delegate: coordinator)
      (searchCoordinator, searchField) = (coordinator, field)
      installBars(search: field)
    }

    @objc private func textSizeChanged() { collectionView.collectionViewLayout.invalidateLayout() }

    private func installBars(search: UISearchTextField) {
      for child in [collectionView, header, footer] {
        child.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child)
      }
      for bar in [header, footer] { bar.cornerConfiguration = .capsule() }
      (search.backgroundColor, search.translatesAutoresizingMaskIntoConstraints) = (.clear, false)
      header.contentView.addSubview(search)
      for child in [addButton, countLabel, doneButton] {
        child.translatesAutoresizingMaskIntoConstraints = false
        footer.contentView.addSubview(child)
      }
      addButton.setImage(UIImage(systemName: "plus"), for: .normal)
      addButton.setPreferredSymbolConfiguration(.init(textStyle: .title3), forImageIn: .normal)
      addButton.addAction(
        UIAction { [weak self] _ in self?.finishWith { $0.actions.newTab() } },
        for: .primaryActionTriggered)
      (
        addButton.accessibilityIdentifier, doneButton.accessibilityIdentifier, countLabel.font,
        countLabel.adjustsFontForContentSizeCategory, countLabel.textAlignment,
        countLabel.lineBreakMode
      ) = (
        "tab-overview-new", "tab-overview-done", .preferredFont(forTextStyle: .headline), true,
        .center, .byTruncatingTail
      )
      doneButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
      doneButton.titleLabel?.adjustsFontForContentSizeCategory = true
      doneButton.addAction(UIAction { [weak self] _ in self?.done() }, for: .primaryActionTriggered)
      let safe = view.safeAreaLayoutGuide
      let horizontal = [
        (header, CGFloat(8)), (search, TabGridLayout.spacing), (collectionView, 0), (footer, 8),
      ].flatMap { target, inset in
        [
          target.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: inset),
          target.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -inset),
        ]
      }
      let targets = [addButton, doneButton].flatMap { button in
        [
          button.centerYAnchor.constraint(equalTo: countLabel.centerYAnchor),
          button.heightAnchor.constraint(lessThanOrEqualTo: footer.heightAnchor),
          button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
          button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ]
      }
      NSLayoutConstraint.activate(
        horizontal + targets + [
          header.topAnchor.constraint(equalTo: search.topAnchor, constant: -4),
          header.bottomAnchor.constraint(equalTo: search.bottomAnchor, constant: 4),
          search.topAnchor.constraint(equalTo: safe.topAnchor, constant: Theme.Spacing.small),
          search.heightAnchor.constraint(equalToConstant: 36),
          collectionView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
          collectionView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -4),
          footer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -6),
          footer.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
          countLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
          countLabel.topAnchor.constraint(equalTo: footer.topAnchor, constant: 8),
          countLabel.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
          countLabel.leadingAnchor.constraint(
            greaterThanOrEqualTo: addButton.trailingAnchor, constant: 4),
          countLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: doneButton.leadingAnchor, constant: -4),
          addButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 6),
          doneButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -12),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      guard !didOpen, let presentation else { return }
      didOpen = true
      (collectionView.collectionViewLayout as? MobileTabGridLayout)?.openingTabID = nil
      collectionView.collectionViewLayout.invalidateLayout()
      if let selected = presentation.state.selectedID { zoom(id: selected, opening: true) {} }
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      transition.cancel()
    }

    func show(_ next: TabGridOverview, environment: NativeViewContext) {
      loadViewIfNeeded()
      let changed = presentation?.state.tabs != next.state.tabs
      (self.environment, presentation) = (environment, next)
      if changed {
        searchIndex.replaceTabs(next.state.tabs)
        matches = searchIndex.matches(query)
      }
      refresh(next, matchesChanged: changed)
    }

    private func search(_ query: String) {
      guard query != self.query, let presentation else { return }
      self.query = query
      matches = searchIndex.matches(query)
      refresh(presentation, matchesChanged: true)
    }

    private func refresh(_ next: TabGridOverview, matchesChanged: Bool) {
      if matchesChanged || tabs.isEmpty != matches.isEmpty {
        let deduped = uniqueTabsByID(matches)
        tabs = deduped.byID
        if deduped.ids != ordered {
          ordered = deduped.ids
          source.apply(
            singleSectionSnapshot(ordered),
            animatingDifferences: didOpen && !environment.accessibilityReduceMotion)
        }
      }
      let selected = next.state.selectedID
      if !didOpen, let layout = collectionView.collectionViewLayout as? MobileTabGridLayout {
        layout.openingTabID = selected == ordered.first ? nil : selected
      }
      for case let cell as MobileTabGridCell in collectionView.visibleCells {
        if let id = cell.tabID, tabs[id] != nil { configure(cell, id: id) }
      }
      let nextLocale = environment.locale
      let languageChanged = locale != nextLocale
      locale = nextLocale
      if languageChanged {
        addButton.accessibilityLabel = String(localized: "New Tab", locale: nextLocale)
        doneButton.setTitle(String(localized: "Done", locale: nextLocale), for: .normal)
        searchField?.placeholder = String(localized: "Search tabs", locale: nextLocale)
      }
      let (total, trimmed) = (
        next.state.tabs.count, query.trimmingCharacters(in: .whitespacesAndNewlines)
      )
      let label =
        trimmed.isEmpty
        ? (total == 1
          ? String(localized: "1 Tab", locale: nextLocale)
          : String(localized: "\(total) Tabs", locale: nextLocale))
        : String(localized: "\(matches.count) of \(total) Tabs", locale: nextLocale)
      if label != countLabel.text { countLabel.text = label }
      searchField?.isEnabled = environment.isEnabled
      (addButton.isEnabled, doneButton.isEnabled) = (environment.isEnabled, environment.isEnabled)
      let canReopen = next.actions.reopenClosed != nil && !next.state.recentlyClosed.isEmpty
      if (addButton.menu != nil) != canReopen || (languageChanged && canReopen) {
        addButton.menu =
          canReopen
          ? UIMenu(children: [
            UIAction(
              title: String(localized: "Reopen Closed Tab", locale: nextLocale),
              image: UIImage(systemName: "arrow.uturn.backward")
            ) { [weak self] _ in
              guard let self, let presentation, !presentation.state.recentlyClosed.isEmpty,
                let reopen = presentation.actions.reopenClosed
              else { return }
              finishWith { _ in reopen() }
            }
          ]) : nil
      }
      updateEmpty(show: !query.isEmpty && matches.isEmpty, locale: nextLocale)
    }

    private func configure(_ cell: MobileTabGridCell, id: String) {
      guard let tab = tabs[id] else { return }
      cell.apply(tab, selected: presentation?.state.selectedID == id, environment: environment)
      cell.open = { [weak self] in if self?.tabs[id] != nil { self?.open(id) } }
      cell.close = { [weak self] in
        guard let self, tabs[id]?.isClosable == true else { return }
        environment.tabPreviewCapture?.forget(id)
        presentation?.actions.close(id)
      }
      cell.accessibleCommands = { [weak self] in
        MobileTabMenu.accessible(self?.entries(for: id) ?? [])
      }
    }

    private func updateEmpty(show: Bool, locale: Locale) {
      guard show else {
        emptyView?.removeFromSuperview()
        emptyView = nil
        return
      }
      var config = UIContentUnavailableConfiguration.search()
      config.text = String(localized: "No Results for “\(query)”", locale: locale)
      if let emptyView {
        emptyView.configuration = config
      } else {
        let placeholder = UIContentUnavailableView(configuration: config)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(placeholder, aboveSubview: collectionView)
        NSLayoutConstraint.activate([
          placeholder.topAnchor.constraint(equalTo: collectionView.topAnchor),
          placeholder.bottomAnchor.constraint(equalTo: collectionView.bottomAnchor),
          placeholder.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor),
          placeholder.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor),
        ])
        emptyView = placeholder
      }
    }

    private func submit() {
      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = matches.first {
        open(first.id)
      }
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
      guard let tabID, tabs[tabID] != nil else {
        presentation.dismiss()
        return
      }
      if tabID != presentation.state.selectedID { presentation.actions.select(tabID) }
      zoom(id: tabID, opening: false, completion: presentation.dismiss)
    }

    private func zoom(id: String, opening: Bool, completion: @escaping () -> Void) {
      transition.cancel()
      guard let tab = tabs[id], let path = source.indexPath(for: id), view.window != nil else {
        completion()
        return
      }
      collectionView.layoutIfNeeded()
      if opening || collectionView.cellForItem(at: path) == nil {
        collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
        collectionView.layoutIfNeeded()
      }
      guard !environment.accessibilityReduceMotion,
        let cell = collectionView.cellForItem(at: path) as? MobileTabGridCell, cell.tabID == id
      else {
        completion()
        return
      }
      transition.run(
        tab, cell: cell, environment: environment, opening: opening, completion: completion)
    }

    private func finishWith(_ action: (TabGridOverview) -> Void) {
      guard !isClosing, let presentation else { return }
      isClosing = true
      action(presentation)
      presentation.dismiss()
    }

    func collectionView(_ list: UICollectionView, didSelectItemAt indexPath: IndexPath) {
      list.deselectItem(at: indexPath, animated: false)
      if let id = source.itemIdentifier(for: indexPath), tabs[id] != nil { open(id) }
    }

    func collectionView(
      _ list: UICollectionView, performPrimaryActionForItemAt indexPath: IndexPath
    ) { if let id = source.itemIdentifier(for: indexPath), tabs[id] != nil { open(id) } }

    func collectionView(
      _ list: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
      let (width, window) = (
        MobileTabGridLayout.width(in: list), list.window?.bounds.size ?? list.bounds.size
      )
      let caption = UIFont.preferredFont(
        forTextStyle: .caption1, compatibleWith: list.traitCollection)
      return CGSize(
        width: width,
        height: ceil(width * max(1, window.height) / max(1, window.width)) + Theme.Spacing.small
          + max(16, ceil(caption.lineHeight)))
    }

    func collectionView(
      _ list: UICollectionView, layout: UICollectionViewLayout, insetForSectionAt section: Int
    ) -> UIEdgeInsets {
      let available = MobileTabGridLayout.availableWidth(in: list)
      let (count, spacing) = (
        CGFloat(TabGridLayout.columns(width: available)), TabGridLayout.spacing
      )
      let margin = max(
        0, (available - MobileTabGridLayout.width(in: list) * count - spacing * (count - 1)) / 2)
      return UIEdgeInsets(top: spacing, left: margin, bottom: spacing, right: margin)
    }

    func collectionView(
      _ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession,
      at path: IndexPath
    ) -> [UIDragItem] {
      source.itemIdentifier(for: path).map { [TabReorderDrag(scope: scope, tab: $0).dragItem()] }
        ?? []
    }

    func collectionView(
      _ collectionView: UICollectionView,
      dragSessionIsRestrictedToDraggingApplication session: any UIDragSession
    ) -> Bool { true }

    func collectionView(
      _ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession,
      withDestinationIndexPath destination: IndexPath?
    ) -> UICollectionViewDropProposal {
      guard let move = drop(session.items, onto: destination),
        presentation?.state.overviewMoveIndex(for: move.from, onto: move.to) != nil
      else { return UICollectionViewDropProposal(operation: .cancel) }
      return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(
      _ collectionView: UICollectionView,
      performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {
      guard let destination = coordinator.destinationIndexPath,
        let move = drop(coordinator.items.map(\.dragItem), onto: destination),
        presentation?.move(move.from, onto: move.to) == true
      else { return }
      coordinator.drop(move.item, toItemAt: destination)
    }

    private func drop(_ items: [UIDragItem], onto destination: IndexPath?) -> (
      item: UIDragItem, from: String, to: String
    )? {
      guard items.count == 1, let item = items.first,
        let payload = item.localObject as? TabReorderDrag,
        let from = TabReorderDrag.source(in: [payload], scope: scope),
        let destination, let to = source.itemIdentifier(for: destination)
      else { return nil }
      return (item, from, to)
    }

    func collectionView(
      _ collectionView: UICollectionView,
      contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard indexPaths.count == 1, let path = indexPaths.first,
        let id = source.itemIdentifier(for: path)
      else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        MobileTabMenu.menu(self?.entries(for: id) ?? [])
      }
    }

    private func entries(for id: String) -> [TabMenuEntry] {
      guard let tab = tabs[id], let presentation else { return [] }
      var moves: [TabMenuEntry] = []
      if let index = matches.firstIndex(where: { $0.id == id }) {
        for (slice, title, symbol) in [
          (Array(matches[..<index].reversed()), "Move Earlier", "arrow.backward"),
          (Array(matches[(index + 1)...]), "Move Later", "arrow.forward"),
        ] {
          if let target = slice.first(where: {
            presentation.state.overviewMoveIndex(for: id, onto: $0.id) != nil
          }) {
            moves.append(
              .action(
                .init(title: title, symbol: symbol) { [weak self] in
                  _ = self?.presentation?.move(id, onto: target.id)
                }))
          }
        }
      }
      let tabMenu = TabContextMenu(
        tab: tab, actions: presentation.actions,
        canCloseToRight: presentation.state.unpinned.last?.id != id,
        isSplit: presentation.state.split != nil, numberedPanes: presentation.state.numberedPanes)
      return moves + tabMenu.commands(copy: environment.copyWithConfirmation)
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
      guard let openingTabID, let list = collectionView, list.window != nil, !list.bounds.isEmpty,
        let source = list.dataSource as? MobileTabOverviewController.Source,
        let path = source.indexPath(for: openingTabID),
        let card = super.layoutAttributesForItem(at: path)
      else { return }
      let insets = list.adjustedContentInset
      let viewportHeight = list.bounds.height - insets.top - insets.bottom
      guard viewportHeight > 0 else { return }
      self.openingTabID = nil
      let offset = max(
        -insets.top,
        min(
          card.frame.midY - viewportHeight / 2 - insets.top,
          super.collectionViewContentSize.height - list.bounds.height + insets.bottom))
      if list.contentOffset.y != offset { list.contentOffset.y = offset }
    }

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

  final class MobileTabGridCell: UICollectionViewCell {
    static let corner: CGFloat = 16
    let picture = MobileTabPicture()
    let closeButton = UIButton(type: .system)
    private let shadow = UIView()
    private let caption = UIStackView()
    private let pane = TabPaneBadgeLabel(fontSize: 11)
    private let icon = TabFaceIcon(frame: .zero)
    private let title = NativeLabel(font: .preferredFont(forTextStyle: .caption1), lines: 1)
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
      let appearance: TabThemeAppearance
    }
    private var display: Display?
    var tabID: String? { display?.tab.id }
    var open: (() -> Void)?
    var close: (() -> Void)?
    var accessibleCommands: (() -> [TabMenuEntry.Item])?

    override init(frame: CGRect) {
      super.init(frame: frame)
      (
        isAccessibilityElement, shadow.isUserInteractionEnabled, picture.layer.cornerRadius,
        title.adjustsFontForContentSizeCategory, title.lineBreakMode, caption.axis,
        caption.alignment, caption.spacing, caption.isUserInteractionEnabled,
        caption.accessibilityElementsHidden, shadow.accessibilityElementsHidden
      ) = (
        false, false, Self.corner, true, .byTruncatingTail, .horizontal, .center,
        Theme.Spacing.extraSmall, false, true, true
      )
      shadow.setLayerShadow(opacity: 0.15, radius: 6, offset: CGSize(width: 0, height: 2))
      shadow.addSubview(picture)
      pane.useDynamicCaptionFont()
      for child in [pane, icon, title] { caption.addArrangedSubview(child) }
      var config = UIButton.Configuration.plain()
      (
        config.image, config.baseForegroundColor, config.contentInsets,
        config.background.visualEffect, config.background.cornerRadius,
        config.background.backgroundInsets
      ) = (
        NativeImage.symbol("xmark", pointSize: 11, weight: .bold), .label, .zero,
        UIBlurEffect(style: .regular), 12, .init(top: 10, leading: 10, bottom: 10, trailing: 10)
      )
      closeButton.configuration = config
      closeButton.addTarget(self, action: #selector(closeTapped), for: .primaryActionTriggered)
      for child in [openButton, shadow, caption, closeButton] { contentView.addSubview(child) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func apply(_ tab: TabItemState, selected: Bool, environment: NativeViewContext) {
      let next = Display(tab: tab, selected: selected, appearance: TabThemeAppearance(environment))
      let capture = MobileTabPicture.capture(tab, in: environment)
      guard display != next || picture.cached !== capture else { return }
      if tabID != tab.id { picture.isHidden = false }
      (display, title.value, closeButton.isHidden, picture.layer.borderWidth,
        picture.layer.borderColor) = (
        next, tab.displayTitle, !tab.isClosable, selected ? 3 : 0, tintColor.cgColor
      )
      picture.show(tab, capture: capture, environment: environment)
      icon.show(tab, selected: selected, environment: environment)
      pane.show(tab.paneNumber, padded: true)
      closeButton.configureAccessibility(
        id: "tab-overview-close-\(tab.id)", label: "Close \(tab.displayTitle)")
      openButton.configureAccessibility(
        id: "tab-overview-row-\(tab.id)",
        label: [tab.paneNumber.map { "Pane \($0)" }, tab.displayTitle].compactMap(\.self).joined(
          separator: ", "), value: selected ? "Selected" : nil, role: .button, selected: selected)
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
      (display, picture.isHidden, accessibilityElements) = (nil, false, [])
      open = nil
      close = nil
      accessibleCommands = nil
    }

    @objc private func openTapped() { open?() }
    @objc private func closeTapped() { close?() }

    override func layoutSubviews() {
      super.layoutSubviews()
      let (bounds, height) = (contentView.bounds, max(16, ceil(title.font.lineHeight)))
      shadow.frame = CGRect(
        x: 0, y: 0, width: bounds.width,
        height: max(0, bounds.height - height - Theme.Spacing.small))
      picture.frame = shadow.bounds
      shadow.layer.shadowPath =
        UIBezierPath(roundedRect: shadow.bounds, cornerRadius: Self.corner).cgPath
      let width = min(
        max(0, bounds.width - 2 * Theme.Spacing.extraSmall),
        caption.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      (caption.frame, closeButton.frame, openButton.frame) = (
        CGRect(x: (bounds.width - width) / 2, y: bounds.height - height, width: width, height: height),
        CGRect(x: rtl ? 0 : bounds.maxX - 44, y: 0, width: 44, height: 44), bounds
      )
    }
  }

  final class MobileTabPicture: NativeLayoutView {
    private let image = UIImageView()
    private let icon = NativeIcon()
    private let title = NativeLabel(
      font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 2)
    var cached: CGImage? { image.image?.cgImage }
    private var kind: TabKind?

    override init(frame: CGRect) {
      super.init(frame: frame)
      (clipsToBounds, layer.cornerCurve, isUserInteractionEnabled, accessibilityElementsHidden) = (
        true, .continuous, false, true
      )
      title.align(.center)
      for child in [image, icon, title] as [UIView] { addSubview(child) }
    }

    static func capture(_ tab: TabItemState, in environment: NativeViewContext) -> CGImage? {
      tab.kind.allowsOverviewPicture && tab.viewMode != .terminal
        ? environment.tabPreviewCapture?.image(for: tab.id) : nil
    }

    func show(_ tab: TabItemState, capture: CGImage?, environment: NativeViewContext) {
      if cached !== capture { image.image = capture.map { UIImage(cgImage: $0) } }
      if tab.kind != kind {
        kind = tab.kind
        icon.image = UIImage(
          systemName: tab.kind.systemImage,
          withConfiguration: UIImage.SymbolConfiguration(textStyle: .largeTitle))
      }
      (title.value, icon.isHidden, title.isHidden, backgroundColor) = (
        tab.displayTitle, capture != nil, capture != nil, ThemeColor.surface.resolve(in: environment)
      )
      requestLayout()
    }

    func clear() { image.image = nil }

    override func arrange(in rect: CGRect) {
      if let captured = image.image {
        let scale = max(rect.width / captured.size.width, rect.height / captured.size.height)
        let size = CGSize(width: captured.size.width * scale, height: captured.size.height * scale)
        image.place(x: (rect.width - size.width) / 2, y: 0, width: size.width, height: size.height)
      } else {
        let symbol = UIFont.preferredFont(
          forTextStyle: .largeTitle, compatibleWith: traitCollection
        ).pointSize
        let width = max(0, rect.width - 16)
        let titleHeight = title.height(for: width)
        let top = rect.midY - (symbol + Theme.Spacing.small + titleHeight) / 2
        icon.place(x: rect.midX - symbol / 2, y: top, width: symbol, height: symbol)
        title.place(
          x: rect.midX - width / 2, y: icon.frame.maxY + Theme.Spacing.small, width: width,
          height: titleHeight)
      }
    }
  }

  final class MobileTabGridZoom {
    private weak var original: MobileTabPicture?
    private var overlay: MobileTabPicture?
    private var animator: UIViewPropertyAnimator?

    func cancel() {
      animator?.stopAnimation(true)
      original?.isHidden = false
      overlay?.removeFromSuperview()
      (animator, original, overlay) = (nil, nil, nil)
    }

    func run(
      _ tab: TabItemState, cell: MobileTabGridCell, environment: NativeViewContext,
      opening: Bool, completion: @escaping () -> Void
    ) {
      let thumbnail = cell.picture
      guard let window = cell.window,
        case let frame = thumbnail.convert(thumbnail.bounds, to: window), !frame.isEmpty
      else {
        completion()
        return
      }
      let snapshot = MobileTabPicture(frame: opening ? window.bounds : frame)
      snapshot.show(
        tab, capture: MobileTabPicture.capture(tab, in: environment), environment: environment)
      snapshot.layer.cornerRadius = opening ? 0 : MobileTabGridCell.corner
      window.addSubview(snapshot)
      snapshot.layoutIfNeeded()
      (thumbnail.isHidden, original, overlay) = (true, thumbnail, snapshot)
      let animation = UIViewPropertyAnimator(duration: opening ? 0.35 : 0.3, dampingRatio: 0.92) {
        (snapshot.frame, snapshot.layer.cornerRadius) = (
          opening ? frame : window.bounds, opening ? MobileTabGridCell.corner : 0
        )
        snapshot.layoutIfNeeded()
      }
      animator = animation
      animation.addCompletion { [weak self] _ in
        self?.original?.isHidden = false
        snapshot.removeFromSuperview()
        if let self { (overlay, original, animator) = (nil, nil, nil) }
        completion()
      }
      animation.startAnimation()
    }
  }

  struct MobileTabOverviewPresentation: NativeControlConfiguration {
    let overview: TabGridOverview
    let fallback: TabPreviewCapture
    typealias Coordinator = Void
    typealias Control = Anchor

    func makeControl(context: Context) -> Anchor {
      let anchor = Anchor()
      (anchor.isUserInteractionEnabled, anchor.accessibilityElementsHidden) = (false, true)
      return anchor
    }
    func refresh(_ anchor: Anchor, context: Context) {
      anchor.update(overview, environment: context.environment, fallback: fallback)
    }
    static func releaseControl(_ anchor: Anchor, coordinator: ()) { anchor.stop() }

    final class Anchor: UIView, UIAdaptivePresentationControllerDelegate {
      private var overview: TabGridOverview?
      private var environment = NativeViewContext()
      private var capture: TabPreviewCapture?
      private var grid: MobileTabOverviewController?
      private var scheduled = false

      func update(
        _ next: TabGridOverview, environment: NativeViewContext, fallback: TabPreviewCapture
      ) {
        (overview, self.environment, capture) = (next, environment, environment.tabPreviewCapture)
        self.environment.tabPreviewCapture = capture ?? fallback
        if let grid { configure(grid, for: next) } else { schedulePresentation() }
      }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        schedulePresentation()
      }

      private func schedulePresentation() {
        guard !scheduled, grid == nil, overview != nil, window != nil else { return }
        scheduled = true
        MainRunLoop.perform { [weak self] in MainActor.assumeIsolated { self?.presentGrid() } }
      }

      private func presentGrid() {
        scheduled = false
        guard grid == nil, let overview, let window, window.rootViewController != nil else { return }
        if let selected = overview.state.selected {
          if let capture { capture.capture(selected.id) } else {
            environment.tabPreviewCapture?.captureOverview(selected, in: window)
          }
        }
        let controller = MobileTabOverviewController()
        controller.modalPresentationStyle = .overFullScreen
        configure(controller, for: overview)
        grid = controller
        presentFromFront(controller, animated: false)
        controller.presentationController?.delegate = self
      }

      private func configure(
        _ controller: MobileTabOverviewController, for overview: TabGridOverview
      ) {
        controller.overrideUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
        controller.show(overview, environment: environment)
        controller.view.tintColor = ThemeColor.controlTint.resolve(in: environment)
      }

      func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === grid { overview?.dismiss() }
      }

      func stop() {
        overview = nil
        if let grid, grid.presentingViewController != nil, !grid.isBeingDismissed {
          grid.dismiss(animated: false)
        }
        grid = nil
      }
    }
  }

  /// Window-scoped in-memory snapshot cache for tab overview previews.
  @MainActor
  public final class TabPreviewCapture {
    private let namespace = UUID().uuidString + "/"
    private let images: TabThumbnails
    private var enabled: Bool
    private weak var source: UIView?
    private var sourceID: String?

    /// Creates a window scope sharing the app's bounded thumbnail cache.
    public init(enabled: Bool = true) { (images, self.enabled) = (.shared, enabled) }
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
      guard enabled, sourceID == id, let source, Self.isVisible(source), let window = source.window,
        window.isKeyWindow, window.windowScene?.activationState == .foregroundActive,
        window.traitCollection.sceneCaptureState != .active,
        window.rootViewController?.presentedViewController == nil
      else { return }
      let bounds = source.convert(source.bounds, to: window).intersection(window.bounds)
      guard !bounds.isEmpty, !bounds.isNull else { return }
      guard !Self.containsSecureField(in: window, intersecting: bounds, window: window) else {
        forget(id)
        return
      }
      let format = UIGraphicsImageRendererFormat()
      let scale = images.scale(for: bounds.size, screenScale: window.traitCollection.displayScale)
      (format.scale, format.opaque) = (1, true)
      let pixels = CGSize(
        width: max(1, floor(bounds.width * scale)), height: max(1, floor(bounds.height * scale)))
      var drawn = false
      let image = UIGraphicsImageRenderer(size: pixels, format: format).image { context in
        context.cgContext.scaleBy(x: scale, y: scale)
        context.cgContext.translateBy(x: -bounds.minX, y: -bounds.minY)
        drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
      }
      if drawn, let picture = image.cgImage { store(picture, for: id) }
    }

    func store(_ picture: CGImage, for id: String) {
      if enabled { images.store(picture, for: namespace + id) }
    }

    func register(_ view: UIView, id: String, visible: Bool) {
      if visible && enabled { (sourceID, source) = (id, view) } else if source === view {
        (source, sourceID) = (nil, nil)
      }
    }

    func captureOverview(_ tab: TabItemState, in window: UIWindow?) {
      guard tab.kind.allowsOverviewPicture, tab.viewMode != .terminal, let window else { return }
      register(window, id: tab.id, visible: true)
      capture(tab.id)
      register(window, id: tab.id, visible: false)
    }

    private static func isVisible(_ view: UIView) -> Bool {
      !view.isHidden && view.alpha > 0.01 && (view.superview.map(isVisible) ?? (view is UIWindow))
    }

    private static func containsSecureField(
      in view: UIView, intersecting bounds: CGRect, window: UIWindow
    ) -> Bool {
      guard !view.isHidden, view.alpha > 0.01 else { return false }
      if let field = view as? UITextField, field.isSecureTextEntry,
        field.convert(field.bounds, to: window).intersects(bounds)
      { return true }
      return view.subviews.contains {
        containsSecureField(in: $0, intersecting: bounds, window: window)
      }
    }
  }

  extension TabKind {
    /// Whether this tab kind permits capturing an overview preview snapshot.
    public var allowsOverviewPicture: Bool {
      switch self {
      case .browser, .agentBrowser, .remoteBrowser, .terminal, .agentTerminal, .extensionPage,
        .grid:
        false
      default: true
      }
    }
  }

  extension NativeViewContext {
    /// Active window's account-scoped tab preview capture cache.
    public var tabPreviewCapture: TabPreviewCapture? {
      get { self[TabPreviewCaptureOption.self] }
      set { self[TabPreviewCaptureOption.self] = newValue }
    }
    private enum TabPreviewCaptureOption: NativeContextKey {
      static let defaultValue: TabPreviewCapture? = nil
    }
    /// Registers a visible pane view for tab overview snapshot capture.
    public func registerTabPreview(of view: UIView, id: String, allowed: Bool) {
      guard let capture = tabPreviewCapture else { return }
      if !allowed { capture.forget(id) }
      capture.register(view, id: id, visible: allowed && isActiveTabPane && !isTabContentHidden)
    }
  }
#endif
