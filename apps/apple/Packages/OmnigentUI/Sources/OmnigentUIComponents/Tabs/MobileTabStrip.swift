#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  struct MobileTabStripGroup {
    let section: TabStripSection
    let tabs: [TabItemState]
    let scope: UUID
    let pinned: Bool
  }

  final class MobileTabStripList: UICollectionView, UICollectionViewDelegateFlowLayout,
    UIGestureRecognizerDelegate
  {
    private(set) var group: MobileTabStripGroup?
    private var environment = NativeViewContext()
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

    func update(_ next: MobileTabStripGroup, environment: NativeViewContext) {
      let oldSelection = group?.section.activeID.flatMap { tabs[$0]?.id }
      let tabsChanged = group?.tabs != next.tabs
      let compactChanged = self.environment.usesPhoneTabMenu != environment.usesPhoneTabMenu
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
          ordered = ids
          var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
          snapshot.appendSections([0])
          snapshot.appendItems(ids)
          measuredWidth = nil
          source.apply(snapshot, animatingDifferences: false)
        }
      }
      let selection = next.section.activeID.flatMap { tabs[$0]?.id }
      if !next.pinned && (selection != oldSelection || compactChanged) {
        measuredWidth = nil
        revealSelection = selection != nil
      }
      updateWidths()
      for path in indexPathsForVisibleItems {
        if let id = source.itemIdentifier(for: path), let cell = cellForItem(at: path) {
          configure(cell, id: id)
        }
      }
      if revealSelection { setNeedsLayout() }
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

  // MARK: - MobileTabStripSection

  struct MobileTabStripSection: NativeControlConfiguration {
    let section: TabStripSection

    typealias Coordinator = Void
    typealias Control = MobileTabStripSectionView
    func makeControl(context: Context) -> MobileTabStripSectionView { MobileTabStripSectionView() }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileTabStripSectionView, context: Context
    ) -> CGSize? {
      CGSize(width: proposal.width ?? uiView.bounds.width, height: TabMetrics.height)
    }

    func refresh(_ view: MobileTabStripSectionView, context: Context) {
      view.update(section, environment: context.environment)
    }
  }

  final class MobileTabStripSectionView: UIView {
    private let scope = UUID()
    private let scrolling = MobileTabStripList()
    private var pinned: MobileTabStripList?
    private let divider = UIView()
    private var placement: TabStripSectionLayout?

    override init(frame: CGRect) {
      super.init(frame: frame)
      divider.backgroundColor = .separator
      divider.isUserInteractionEnabled = false
      divider.isHidden = true
      addSubview(divider)
      addSubview(scrolling)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ section: TabStripSection, environment: NativeViewContext) {
      let pins = section.tabs.filter(\.isPinned)
      let next = TabStripSectionLayout(
        pinnedCount: pins.count, rightToLeft: environment.layoutDirection == .rightToLeft,
        dividerWidth: 1 / max(1, environment.displayScale))
      if placement != next {
        placement = next
        semanticContentAttribute = next.rightToLeft ? .forceRightToLeft : .forceLeftToRight
        divider.isHidden = pins.isEmpty
        setNeedsLayout()
      }
      if pins.isEmpty {
        pinned?.removeFromSuperview()
        pinned = nil
      } else {
        let list = pinned ?? MobileTabStripList()
        if pinned == nil {
          insertSubview(list, belowSubview: divider)
          pinned = list
        }
        list.update(
          .init(section: section, tabs: pins, scope: scope, pinned: true), environment: environment)
      }
      scrolling.update(
        .init(
          section: section,
          tabs: pins.isEmpty ? section.tabs : section.tabs.filter { !$0.isPinned },
          scope: scope, pinned: false),
        environment: environment)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let frames = placement?.frames(in: bounds) else { return }
      if let pinned {
        if pinned.frame != frames.pinned { pinned.frame = frames.pinned }
        if divider.frame != frames.divider { divider.frame = frames.divider }
      }
      if scrolling.frame != frames.scrolling { scrolling.frame = frames.scrolling }
    }
  }

  // MARK: - MobileTabStripCell

  final class MobileTabStripCell: UICollectionViewCell {
    enum Action {
      case select, close
      case mode(SessionViewMode)
    }
    private let select = TouchPrimaryActionButton(type: .custom)
    private var close: TouchPrimaryActionButton?
    private let icon = MobileTabIcon(frame: .zero)
    private let title = UILabel()
    private var decorations: Decorations?
    private var modes: MobileTabModeSwitch?
    var perform: ((String, Action) -> Void)?
    var commands: ((String) -> [TabMenuEntry.Item])?
    private var hovered = false
    private var display: Display?
    private var environment = NativeViewContext()

    private struct Decorations {
      let pane = UILabel()
      let audio = UIImageView(image: UIImage(systemName: "speaker.wave.2.fill"))
      let status = MobileTabStripMarks(frame: .zero)

      init(in content: UIView) {
        pane.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        pane.textAlignment = .center
        pane.layer.cornerRadius = 3
        pane.clipsToBounds = true
        pane.backgroundColor = .quaternarySystemFill
        audio.contentMode = .scaleAspectFit
        audio.tintColor = .secondaryLabel
        for view in [pane, audio, status] as [UIView] {
          view.isUserInteractionEnabled = false
          view.isAccessibilityElement = false
          content.addSubview(view)
        }
      }

      func show(number: Int?, marks: TabFaceMarks, in environment: NativeViewContext) {
        pane.text = number.map(String.init)
        pane.isHidden = number == nil
        audio.isHidden = !marks.audio
        status.show(marks.status, environment: environment)
      }
    }

    private struct Display: Equatable {
      let tab: TabItemState
      let selected: Bool
      let shown: Bool
      let offersModes: Bool
      let compact: Bool
      let scheme: InterfaceScheme
      let contrast: InterfaceContrast
      let theme: OmnigentTheme
      let size: InterfaceTextSize
      let motion: Bool
      let active: Bool
      let help: String
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      select.isPointerInteractionEnabled = true
      select.addTarget(self, action: #selector(openTab), for: .primaryActionTriggered)
      title.lineBreakMode = .byTruncatingTail
      for child in [icon, title] as [UIView] {
        child.isUserInteractionEnabled = false
        child.isAccessibilityElement = false
      }
      for child in [select, icon, title] as [UIView] {
        contentView.addSubview(child)
      }
      contentView.addGestureRecognizer(
        UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
      select.accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let id = display?.tab.id else { return [] }
        return (commands?(id) ?? []).map { entry in
          UIAccessibilityCustomAction(name: entry.title) { [weak self] _ in
            guard self?.display?.tab.id == id else { return false }
            entry.run()
            return true
          }
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
      super.prepareForReuse()
      display = nil
      hovered = false
      perform = nil
      commands = nil
      accessibilityElements = nil
    }

    @objc private func openTab() { if let id = display?.tab.id { perform?(id, .select) } }
    @objc private func closeTab() { if let id = display?.tab.id { perform?(id, .close) } }
    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      setHovered(gesture.state == .began || gesture.state == .changed)
    }
    func setHovered(_ inside: Bool) {
      guard hovered != inside else { return }
      hovered = inside
      updateMarks()
    }

    func isAccessory(at point: CGPoint) -> Bool {
      (close.map { !$0.isHidden && $0.frame.contains(point) } == true)
        || modes.map { !$0.isHidden && $0.frame.contains(point) } == true
    }

    func show(
      _ tab: TabItemState, selected: Bool, shown: Bool, offersModes: Bool,
      environment: NativeViewContext
    ) {
      self.environment = environment
      let live = selected ? environment.tabStatusDetails?.detail(of: tab.id) : nil
      let next = Display(
        tab: tab, selected: selected, shown: shown, offersModes: offersModes,
        compact: environment.usesPhoneTabMenu,
        scheme: environment.colorScheme, contrast: environment.colorSchemeContrast,
        theme: environment.omnigentTheme,
        size: environment.dynamicTypeSize, motion: environment.accessibilityReduceMotion,
        active: environment.appearsActive, help: TabItemView.help(tab, liveStatus: live))
      guard display != next else { return }
      if tab.id != display?.tab.id { hovered = false }
      display = next
      icon.apply(tab, selected: selected, environment: environment)
      title.text = tab.displayTitle
      title.isHidden = tab.isPinned
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let size = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
      title.font = .systemFont(ofSize: size, weight: selected || shown ? .medium : .regular)
      title.textColor = selected ? .label : .secondaryLabel
      select.toolTip = next.help
      select.accessibilityLabel = TabItemView.accessibilityLabel(tab)
      select.accessibilityValue = TabItemView.accessibilityValue(tab, isVisibleInOtherPane: shown)
      select.accessibilityIdentifier = "tab-\(tab.kind.rawValue)-\(tab.id)"
      select.accessibilityTraits = selected ? [.button, .selected] : [.button]
      showModes(!tab.isPinned && offersModes ? tab.viewMode : nil)
      updateMarks()
    }

    private func showModes(_ mode: SessionViewMode?) {
      icon.isHidden = mode != nil
      guard let mode else {
        modes?.isHidden = true
        return
      }
      let controls = modes ?? MobileTabModeSwitch(frame: .zero)
      if modes == nil {
        contentView.addSubview(controls)
        controls.choose = { [weak self] side in
          guard let self, let id = display?.tab.id else { return }
          perform?(id, .mode(side))
        }
        modes = controls
      }
      controls.isHidden = false
      controls.show(mode, in: environment)
    }

    private func showClose(_ shown: Bool, tab: TabItemState) {
      guard shown else {
        close?.isHidden = true
        return
      }
      let button: TouchPrimaryActionButton
      if let close {
        button = close
      } else {
        button = TouchPrimaryActionButton(type: .system)
        button.isPointerInteractionEnabled = true
        let symbol = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        button.setImage(UIImage(systemName: "xmark", withConfiguration: symbol), for: .normal)
        button.toolTip = TabCloseButton.help
        button.tintColor = .secondaryLabel
        button.addTarget(self, action: #selector(closeTab), for: .primaryActionTriggered)
        contentView.addSubview(button)
        close = button
      }
      button.isHidden = false
      button.accessibilityIdentifier = TabCloseButton.identifier(tab.id)
      button.accessibilityLabel = TabCloseButton.label(tab.displayTitle)
    }

    private func updateMarks() {
      guard let display else { return }
      let marks = TabFaceMarks(tab: display.tab, selected: display.selected, hovered: hovered)
      if decorations == nil, display.tab.paneNumber != nil || marks.audio || marks.status != .none {
        decorations = Decorations(in: contentView)
      }
      decorations?.show(number: display.tab.paneNumber, marks: marks, in: environment)
      showClose(marks.close && !display.compact, tab: display.tab)
      let surface =
        display.compact
        ? UIColor.secondarySystemFill : ThemeColor.surface.resolve(in: environment)
      select.backgroundColor = hovered ? ThemeColor.hover.resolve(in: environment) : .clear
      contentView.backgroundColor =
        display.selected ? surface : display.shown ? surface.withAlphaComponent(0.5) : .clear
      select.layer.cornerRadius = display.compact ? TabMetrics.height / 2 : Theme.Radius.small
      contentView.layer.cornerRadius = select.layer.cornerRadius
      let border = ThemeColor.border.resolve(in: environment)
      contentView.layer.borderColor =
        (display.shown ? border.withAlphaComponent(0.6) : border).cgColor
      contentView.layer.borderWidth = display.selected || display.shown ? 0.5 : 0
      var elements: [UIView] = [select]
      if let modes, !modes.isHidden { elements += modes.accessibilityButtons }
      if let close, !close.isHidden { elements.append(close) }
      accessibilityElements = elements
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let display else { return }
      let pinned = display.tab.isPinned
      let full = contentView.bounds
      select.frame = full
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      func frame(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? full.width - leading - width : leading, y: (full.height - height) / 2,
          width: width, height: height)
      }
      let iconSize = Theme.Control.icon
      let pane = decorations?.pane
      let paneWidth: CGFloat =
        pane.flatMap { $0.isHidden ? nil : max(14, $0.intrinsicContentSize.width + 6) } ?? 0
      let gap = Theme.Spacing.small - 2
      let margin = Theme.Spacing.small + 2
      var leading =
        pinned
        ? max(0, (full.width - iconSize - paneWidth - (paneWidth == 0 ? 0 : gap)) / 2) : margin
      if let pane, !pane.isHidden {
        pane.frame = frame(leading, paneWidth, 15)
        leading += paneWidth + gap
      }
      if let modes, !modes.isHidden {
        let width = TabViewModeSwitch.side.width * 2 + 2
        modes.frame = frame(leading, width, TabViewModeSwitch.side.height + 2)
        leading += width + gap
      } else {
        icon.frame = frame(leading, iconSize, iconSize)
        leading += iconSize + gap
      }
      var trailing = full.width - margin
      if let close, !close.isHidden {
        close.frame = frame(
          full.width - TabMetrics.touchTarget, TabMetrics.touchTarget, full.height)
        trailing = min(trailing, full.width - TabMetrics.touchTarget)
      }
      if let decorations {
        for mark in [decorations.status, decorations.audio] as [UIView] where !mark.isHidden {
          trailing -= 12
          mark.frame = frame(trailing, 12, 12)
          trailing -= Theme.Spacing.extraSmall
        }
      }
      title.frame = frame(leading, max(0, trailing - leading), full.height)
    }
  }

  // MARK: - MobileTabStripControls

  final class MobileTabStripControls: NativeLayoutView {
    private let primary = NativeSlot()
    private let pane = NativeSlot()
    private let overview = NativeSlot()
    private let issue = UIImageView(image: UIImage(systemName: "exclamationmark.triangle"))
    private let more = NativeSlot()
    private var primaryKind: Primary?
    private var rtl = false

    private enum Primary { case launcher, create, switcher }

    override init(frame: CGRect) {
      super.init(frame: frame)
      for view in [primary, pane, overview, more] { addSubview(view) }
      issue.isAccessibilityElement = true
      issue.accessibilityIdentifier = "tab-issue"
      issue.contentMode = .scaleAspectFit
      addSubview(issue)
    }

    func show(
      _ model: TabStripControls, in context: NativeViewContext, open: @escaping () -> Void,
      arrange: (() -> Void)?
    ) {
      rtl = context.isRightToLeft
      primary.isHidden = model.usesMoreMenu
      more.isHidden = !model.usesMoreMenu
      overview.isHidden = model.usesMoreMenu || model.showsTabSwitcher
      pane.isHidden = model.usesMoreMenu || (arrange ?? model.actions.toggleSplit) == nil
      issue.isHidden = model.usesMoreMenu || model.state.issue == nil
      if model.usesMoreMenu {
        more.content = PhoneSessionMenu(items: model.session).makeView(in: context) {
          model.workspaceMenu(in: context, open: open, arrange: arrange)
        }
      } else {
        showPrimary(model, in: context)
        if !pane.isHidden {
          showPaneButton(model, in: context, arrange: arrange)
        }
        if !overview.isHidden {
          let menu = MobileTabOverviewMenu(
            state: model.state, actions: model.actions, showAll: open)
          overview.mount(menu, in: context)
        }
        issue.accessibilityLabel = model.state.issue
        issue.accessibilityHint = model.state.issue
        issue.tintColor = Theme.warning.resolve(in: context)
      }
      requestLayout()
    }

    private func showPrimary(_ model: TabStripControls, in context: NativeViewContext) {
      if model.showsTabSwitcher {
        let source = TabSwitcherButton(state: model.state, actions: model.actions)
        if primaryKind == .switcher, let button = primary.content {
          source.update(button, in: context)
        } else {
          primary.content = source.makeView(in: context)
        }
        primaryKind = .switcher
        let menu = [
          TabMenuEntry.action(.init(title: "New Tab", symbol: "plus", run: model.actions.newTab))
        ]
        (primary.content as? UIButton)?.menu = MobileTabMenu.menu(
          menu + model.additionalActions(in: context))
      } else if let entries = model.actions.newTabEntries(
        store: context.settingsDefaults, locale: context.locale)
      {
        primary.mount(MobileNewTabMenu(entries: entries), in: context)
        primaryKind = .launcher
      } else {
        if primaryKind == .create, let button = primary.content as? ContentAction {
          button.invoke = model.actions.newTab
          button.isEnabled = context.isEnabled
        } else {
          let button = ContentAction(
            "New tab", symbol: "plus", iconOnly: true, in: context, action: model.actions.newTab)
          button.explain("New tab (Command-T)")
          primary.content = button.named("tab-new")
        }
        primaryKind = .create
      }
    }

    private func showPaneButton(
      _ model: TabStripControls, in context: NativeViewContext, arrange: (() -> Void)?
    ) {
      guard let action = arrange ?? model.actions.toggleSplit else { return }
      let symbol = arrange == nil ? "rectangle.split.2x1" : "rectangle.3.group"
      let title = arrange == nil ? model.toggleTitle : "Layout"
      let button =
        pane.content as? ContentAction
        ?? ContentAction(title, symbol: symbol, iconOnly: true, in: context, action: { action() })
      button.accessibilityIdentifier = arrange == nil ? "tab-toggle-split" : "arrange-panes"
      button.accessibilityLabel = title
      button.configuration?.image = UIImage(systemName: symbol)
      button.toolTip = arrange == nil ? title : "Arrange Panes"
      button.invoke = { action() }
      button.isEnabled = context.isEnabled
      pane.content = button
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = subviews.lazy.filter { !$0.isHidden }.reduce(CGFloat.zero) { $0 + itemWidth($1) }
      return CGSize(width: width, height: TabMetrics.touchTarget)
    }

    override func arrange(in rect: CGRect) {
      var offset: CGFloat = 0
      for child in subviews where !child.isHidden {
        let width = itemWidth(child)
        let left = rtl ? rect.maxX - offset - width : rect.minX + offset
        child.place(in: CGRect(x: left, y: rect.minY, width: width, height: rect.height))
        offset += width
      }
    }

    private func itemWidth(_ view: UIView) -> CGFloat {
      view === issue ? 20 : TabMetrics.touchTarget
    }
  }

  extension TabStripControls {
    fileprivate var toggleTitle: String {
      state.split == nil ? "Show Split View" : "Hide Split View"
    }

    fileprivate func workspaceMenu(
      in context: NativeViewContext, open: @escaping () -> Void, arrange: (() -> Void)?
    ) -> [TabMenuEntry] {
      var entries: [TabMenuEntry] = [
        .action(
          .init(
            title: "Show All Tabs (\(state.tabs.count))", symbol: "square.on.square",
            identifier: "tab-switcher", run: { open() }))
      ]
      if let arrange {
        entries.append(
          .action(
            .init(
              title: "Layout", symbol: "rectangle.3.group",
              identifier: "arrange-panes", run: { arrange() })))
      } else if let toggle = actions.toggleSplit {
        entries.append(
          .action(
            .init(
              title: toggleTitle, symbol: "rectangle.split.2x1",
              identifier: "tab-toggle-split", run: toggle)))
      }
      if let issue = state.issue {
        entries.append(
          .action(.init(title: issue, symbol: "exclamationmark.triangle", enabled: false, run: {})))
      }
      if let selected = state.selected {
        let menu = TabContextMenu(
          tab: selected, actions: actions, canCloseToRight: state.unpinned.last?.id != selected.id,
          isSplit: state.split != nil, numberedPanes: state.numberedPanes)
        entries.append(
          .submenu(
            "Tab Actions", menu.commands(copy: context.copyWithConfirmation),
            symbol: "rectangle.on.rectangle"))
      }
      return entries + additionalActions(in: context)
    }
  }

  // MARK: - MobileTabStripInteractions

  extension MobileTabStripList: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(
      _ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession,
      at path: IndexPath
    ) -> [UIDragItem] {
      guard let tab = tabID(at: path), let group,
        let cell = cellForItem(at: path) as? MobileTabStripCell,
        !cell.isAccessory(at: session.location(in: cell))
      else { return [] }
      return [TabReorderDrag(scope: group.scope, tab: tab).dragItem()]
    }

    func collectionView(
      _ collectionView: UICollectionView,
      dragSessionIsRestrictedToDraggingApplication session: any UIDragSession
    ) -> Bool { true }

    func collectionView(
      _ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession,
      withDestinationIndexPath destination: IndexPath?
    ) -> UICollectionViewDropProposal {
      guard acceptedDrop(session.items, at: destination) != nil else {
        return UICollectionViewDropProposal(operation: .cancel)
      }
      return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(
      _ collectionView: UICollectionView,
      performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {
      guard let path = coordinator.destinationIndexPath, let group,
        let drag = coordinator.items.first?.dragItem,
        let pair = acceptedDrop(coordinator.items.map(\.dragItem), at: path),
        group.section.moveDroppedTab(pair.source, pair.target)
      else { return }
      coordinator.drop(drag, toItemAt: path)
    }

    func acceptedDrop(_ items: [UIDragItem], at destination: IndexPath?) -> (
      source: String, target: String
    )? {
      guard items.count == 1, let payload = items.first?.localObject as? TabReorderDrag, let group,
        let source = TabReorderDrag.source(in: [payload], scope: group.scope),
        let destination, let target = tabID(at: destination),
        TabsState(tabs: group.section.tabs).overviewMoveIndex(for: source, onto: target) != nil
      else { return nil }
      return (source, target)
    }

    func collectionView(
      _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath],
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard paths.count == 1, let path = paths.first, let id = tabID(at: path) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        MobileTabMenu.menu(self?.entries(for: id) ?? [])
      }
    }
  }

  // MARK: - MobileTabStripMarks

  final class MobileTabStripMarks: UIView {
    private let glyph = UIImageView()
    private var activity: UIActivityIndicatorView?
    private var pulse: LoopingLayerHost?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      isAccessibilityElement = false
      glyph.contentMode = .scaleAspectFit
      addSubview(glyph)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ status: TabStatus, environment: NativeViewContext) {
      let isBusy = status == .running || status == .loading
      isHidden = status == .none
      if isBusy && !environment.accessibilityReduceMotion {
        let spinner = activity ?? UIActivityIndicatorView(style: .medium)
        if activity == nil {
          addSubview(spinner)
          activity = spinner
        }
        spinner.startAnimating()
      } else {
        activity?.removeFromSuperview()
        activity = nil
      }
      let isDot =
        status == .terminalActivity || status == .unread || status == .needsYou
        || (isBusy && activity == nil)
      if isDot {
        let host = pulse ?? LoopingLayerHost()
        if pulse == nil {
          addSubview(host)
          pulse = host
        }
        let shape = LoopingShape.dot(diameter: 7)
        let color =
          status == .needsYou ? Theme.attention : (status == .unread ? Theme.unread : Theme.running)
        host.configure(
          shape: shape, motion: .fade(low: 0.3, duration: 0.7),
          colors: LoopingColors(color, for: shape, in: environment),
          isAnimating: status == .terminalActivity && environment.appearsActive
            && !environment.accessibilityReduceMotion)
      } else {
        pulse?.removeFromSuperview()
        pulse = nil
      }
      let name = status == .failed ? "exclamationmark.triangle.fill" : "stop.circle"
      glyph.isHidden = status != .failed && status != .exited
      if !glyph.isHidden {
        glyph.image = UIImage(
          systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 10))
        glyph.tintColor =
          status == .failed ? Theme.failure.resolve(in: environment) : .secondaryLabel
      }
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      glyph.frame = bounds
      pulse?.frame = bounds
      if let activity {
        activity.center = CGPoint(x: bounds.midX, y: bounds.midY)
        activity.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
      }
    }
  }
#endif
