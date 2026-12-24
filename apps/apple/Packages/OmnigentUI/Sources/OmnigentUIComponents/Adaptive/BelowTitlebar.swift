#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// AppKit owns the divider and sidebar collapse. Each column sizes only its own content.
  final class WorkspaceColumns: NativeLayoutView {
    let columns: ShellColumns
    let detail = BelowTitlebar(frame: .zero)
    private let sidebar = BelowTitlebar(frame: .zero)
    private let controller = NSSplitViewController()
    private let peek = NativeSlot(frame: .zero)
    private let tracking = LeadingEdgePointerTracker()
    private let titlebar: WorkspaceToolbar
    private var collapse: NSKeyValueObservation?
    private var slide: SidebarSlide?
    private var isPeeking = SidebarLaunchState.current == .peek
    private var measured = LayoutWidth.regular
    private var sidebarSpan = AppShellMetrics.sidebarIdealWidth
    private var compact = false
    private var pending = false
    var onLayoutChange: (() -> Void)?
    var onPeekChange: (() -> Void)?

    init(columns: ShellColumns) {
      self.columns = columns
      titlebar = WorkspaceToolbar(split: controller.splitView, space: columns.stripSpace)
      super.init(frame: .zero)
      let split = controller.splitView
      split.isVertical = true
      split.dividerStyle = .thin
      split.wantsLayer = true
      split.frame = CGRect(x: 0, y: 0, width: 1100, height: 700)
      sidebar.frame = CGRect(x: 0, y: 0, width: AppShellMetrics.sidebarIdealWidth, height: 700)
      sidebar.wantsLayer = true
      let leading = NSViewController()
      leading.view = sidebar
      let list = NSSplitViewItem(sidebarWithViewController: leading)
      list.minimumThickness = AppShellMetrics.sidebarMinWidth
      list.maximumThickness = AppShellMetrics.sidebarMaxWidth
      list.canCollapse = true
      list.automaticallyAdjustsSafeAreaInsets = false
      list.isCollapsed = columns.visibility == .detailOnly
      let content = NSViewController()
      detail.wantsLayer = true
      // The detail measures at its last width. Let the split controller fit the window
      // before honoring that measurement, especially after a move to a smaller display.
      detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      detail.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
      content.view = detail
      let page = NSSplitViewItem(viewController: content)
      page.minimumThickness = UnmeasuredMinimum.column.width
      page.automaticallyAdjustsSafeAreaInsets = false
      controller.splitViewItems = [list, page]
      columns.sidebar = list
      // Loading the controller's root installs both pane views in its split view.
      addSubview(controller.view)
      addSubview(peek)
      addSubview(tracking)
      peek.identify("sidebar-peek")
      peek.isHidden = !isPeeking
      tracking.isHidden = !list.isCollapsed
      tracking.panelWidth = AppShellMetrics.sidebarIdealWidth + Theme.Spacing.small * 2
      tracking.peek = SidebarPeek(isShown: isPeeking)
      tracking.visibility = NativeValue(
        get: { [weak self] in self?.isPeeking ?? false },
        set: { [weak self] in self?.setPeeking($0) })
      titlebar.toggle = { [weak self] in self?.toggle() }
      detail.widthChanged = { [weak self] width in self?.measure(width) }
      if SidebarSlideMode.launchValue != .animated {
        slide = SidebarSlide(controller, mode: SidebarSlideMode.launchValue)
      }
      observeSidebar(list)
    }

    private func observeSidebar(_ list: NSSplitViewItem) {
      let options: NSKeyValueObservingOptions = [.prior, .old, .new]
      collapse = list.observe(\.isCollapsed, options: options) { [weak self] _, change in
        let expanding = change.isPrior && change.oldValue == true
        let hidden = change.newValue
        MainActor.assumeIsolated {
          guard let self else { return }
          if expanding {
            self.titlebar.prepareForSidebar(span: self.sidebarSpan)
          } else if let hidden {
            self.collapsed(hidden)
          }
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow next: NSWindow?) {
      if next == nil {
        slide?.finish()
        titlebar.uninstall()
      }
      super.viewWillMove(toWindow: next)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      installToolbarIfNeeded()
    }

    func installToolbarIfNeeded() {
      if let window = unsafe window, window.styleMask.contains(.titled) {
        titlebar.install(in: window)
      }
    }

    func toggle() {
      guard let item = columns.sidebar else { return }
      if SidebarSlideMode.launchValue == .animated {
        controller.toggleSidebar(nil)
      } else {
        item.isCollapsed.toggle()
      }
    }

    private func collapsed(_ hidden: Bool) {
      columns.visibility = hidden ? .detailOnly : .all
      columns.stripSpace.isSidebarHidden = hidden
      tracking.isHidden = !hidden
      if !hidden {
        tracking.peek = SidebarPeek()
        setPeeking(false)
      }
      requestLayout()
    }

    private func setPeeking(_ shown: Bool) {
      guard isPeeking != shown, !shown || columns.sidebar?.isCollapsed == true else { return }
      isPeeking = shown
      peek.isHidden = !shown
      if shown { onPeekChange?() } else { peek.content = nil }
    }

    func prepare(in context: NativeViewContext) {
      tracking.isRightToLeft = context.isRightToLeft
      compact = context.layoutWidth == .compact
    }

    func destination(_ selection: NativeValue<SidebarDestination?>) -> NativeValue<
      SidebarDestination?
    > {
      selection
    }

    func selected(_ destination: SidebarDestination?) {
      // Removing the tab strip exposes the window title left by the previous tab.
      switch destination {
      case .newSession: titlebar.title("New Session", subtitle: "")
      case .nestedSession: titlebar.title("Add Nested Agent", subtitle: "")
      default: break
      }
    }

    func showSidebar(_ input: SidebarView, in context: NativeViewContext) {
      sidebar.showSidebar(input, in: context)
      if isPeeking {
        if let surface = peek.content as? SidebarPeekSurface {
          surface.update(input, in: context)
        } else {
          peek.content = SidebarPeekSurface(input, in: context)
        }
      }
    }

    func showTabs(_ tabs: TabStripContent?, in context: NativeViewContext) {
      titlebar.show(tabs, compact: compact, in: context)
    }

    func detailContext(_ context: NativeViewContext) -> NativeViewContext {
      var result = context
      result.tabsInTitlebar = titlebar.showsStrip
      result.layoutWidth = compact ? .compact : measured
      return result
    }

    func showConversation(_ items: ConversationToolbarItems?) { titlebar.conversation(items) }

    func title(_ title: String, subtitle: String) { titlebar.title(title, subtitle: subtitle) }

    private func measure(_ width: CGFloat) {
      guard width > 0 else { return }
      let space = columns.stripSpace
      let span = controller.splitView.bounds.width - width
      if !space.isSidebarHidden, span >= AppShellMetrics.sidebarMinWidth {
        sidebarSpan = span
      }
      if width != space.detailWidth { space.detailWidth = width }
      let next = LayoutWidth.measuring(width, compactBelow: 560, previous: measured)
      guard next != measured else { return }
      measured = next
      guard !pending else { return }
      pending = true
      Task { @MainActor [weak self] in
        self?.pending = false
        self?.onLayoutChange?()
      }
    }

    override func arrange(in rect: CGRect) {
      controller.view.place(in: rect)
      tracking.place(in: rect)
      let margin = Theme.Spacing.small
      let width = min(AppShellMetrics.sidebarIdealWidth, max(0, rect.width - margin * 2))
      let top = safeAreaInsets.top + margin
      peek.place(
        in: CGRect(
          x: isLayoutRightToLeft ? rect.maxX - margin - width : margin,
          y: top, width: width, height: max(0, rect.height - top - margin)))
    }
  }

  final class BelowTitlebar: NativeSlot {
    var widthChanged: ((CGFloat) -> Void)?
    private var titlebar: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      titlebar = unsafe window?.observe(\.contentLayoutRect) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.needsLayout = true }
      }
      needsLayout = true
    }

    override func arrange(in rect: CGRect) {
      // Leave one pixel below the toolbar so scroll views don't add its inset again.
      let covered =
        unsafe window.map { window in
          let height = convert(rect, to: nil).maxY - window.contentLayoutRect.maxY
          return height > 0 ? height + 1 / window.backingScaleFactor : 0
        } ?? 0
      let top = min(rect.height, max(safeAreaInsets.top, covered))
      if let sidebar = content as? SidebarPane {
        sidebar.titlebarInset = top
        sidebar.place(in: rect)
      } else {
        content?.place(
          in: CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: rect.height - top)
        )
      }
      widthChanged?(rect.width)
    }
  }

  private final class SidebarPeekSurface: NativeLayoutView {
    private let glass: ThemeBackdrop
    private let panel = NativeSlot(frame: .zero)

    init(_ input: SidebarView, in context: NativeViewContext) {
      glass = ThemeBackdrop(.glass(), in: context, radius: Theme.Radius.large)
      super.init(frame: .zero)
      addSubview(glass)
      addSubview(panel)
      update(input, in: context)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(_ input: SidebarView, in context: NativeViewContext) {
      panel.showSidebar(input, in: context.setting(\.isSidebarPeek, true))
    }
  }

  extension NSView {
    /// Prevent an enclosing system split view from placing detail content beneath the sidebar.
    func detailBesideSidebar() -> Self {
      if !subviews.contains(where: { $0 is DetailColumnProbe }) {
        addSubview(DetailColumnProbe(frame: .zero))
      }
      return self
    }
  }

  private final class DetailColumnProbe: NSView {
    private var configurationPending = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      scheduleConfiguration()
    }

    func scheduleConfiguration() {
      guard !configurationPending, unsafe window != nil else { return }
      configurationPending = true
      // Adjust the safe area outside the current layout pass.
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.configurationPending = false
          guard unsafe self.window != nil, let item = DetailBesideSidebarItem.item(holding: self),
            item.automaticallyAdjustsSafeAreaInsets
          else { return }
          item.automaticallyAdjustsSafeAreaInsets = false
        }
      }
    }
  }
  /// The split view item a view is in.
  enum DetailBesideSidebarItem {
    /// The item of the nearest enclosing split view controller whose view holds `view`.
    static func item(holding view: NSView) -> NSSplitViewItem? {
      // AppKit declares `superview` unowned(unsafe); the chain is only walked here, not kept.
      var ancestor = unsafe view.superview
      while let current = ancestor {
        if let split = current as? NSSplitView,
          let controller = split.delegate as? NSSplitViewController
        {
          return controller.splitViewItems.first { view.isDescendant(of: $0.viewController.view) }
        }
        ancestor = unsafe current.superview
      }
      return nil
    }
  }

  /// Measures the room up to the controls after the tab strip's flexible space.
  @MainActor
  final class TitlebarControlMeasurement: NSObject {
    private weak var anchor: TitlebarStripAnchorView?
    private var controls: [NSView] = []
    private var pending = false

    init(anchor: TitlebarStripAnchorView, window: NSWindow) {
      self.anchor = anchor
      super.init()
      if let toolbar = window.toolbar {
        for name in [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification] {
          NotificationCenter.default.addObserver(
            self, selector: #selector(layoutChanged(_:)), name: name, object: toolbar)
        }
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(layoutChanged(_:)), name: NSWindow.didEndLiveResizeNotification,
        object: window)
      schedule()
    }

    @objc private func layoutChanged(_ notification: Notification) {
      schedule()
    }

    /// Item frames change inside AppKit layout. Coalesce those notifications after its commit.
    func schedule() {
      guard anchor != nil, !pending else { return }
      pending = true
      MainRunLoop.performAfterDisplay { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.pending = false
          self.measure()
        }
      }
    }

    private func measure() {
      guard let anchor, let space = anchor.space, let window = unsafe anchor.window,
        !window.inLiveResize, let items = window.toolbar?.items,
        let stripIndex = items.firstIndex(where: { $0.view.map(anchor.isDescendant(of:)) == true }),
        let strip = items[stripIndex].view,
        let spacer = items[(stripIndex + 1)...].firstIndex(where: {
          $0.itemIdentifier == .flexibleSpace
        })
      else { return }
      let trailing = items[(spacer + 1)...]
      observe(trailing.compactMap(\.view))
      guard let reserved = reservation(beside: trailing, strip: strip, space: space) else {
        if space.measuredRoom != nil { space.measuredRoom = nil }
        return
      }
      if space.measuredRoom?.reserved != reserved
        || space.measuredRoom?.sidebarHidden != anchor.isSidebarHidden
      {
        space.measuredRoom = (reserved, anchor.isSidebarHidden)
      }
    }

    /// The clear space before New Tab includes the toolbar's native group padding.
    private func reservation(
      beside trailing: ArraySlice<NSToolbarItem>, strip: NSView, space: TitlebarStripSpace
    ) -> CGFloat? {
      guard let first = trailing.first, let control = first.view, first.isVisible,
        trailing.count > 1 || space.trailingItems == 0, trailing.allSatisfy({ $0.view != nil }),
        space.detailWidth > 0, unsafe control.window === strip.window
      else { return nil }
      let stripFrame = strip.convert(strip.bounds, to: nil)
      let firstFrame = control.convert(control.bounds, to: nil)
      let distance =
        strip.userInterfaceLayoutDirection == .rightToLeft
        ? stripFrame.maxX - firstFrame.maxX : firstFrame.minX - stripFrame.minX
      guard distance > 0 else { return nil }

      // Overflowed and compressed controls still have fitting sizes, including the viewer stack.
      var needed: CGFloat = 0
      for item in trailing {
        guard let view = item.view else { continue }
        let ideal = view.fittingSize.width
        needed +=
          item.isVisible
          ? max(0, ideal - view.frame.width) : ideal + Theme.Spacing.small
      }
      return (space.detailWidth - distance + needed + Theme.Spacing.extraLarge).rounded(.up)
    }

    private func observe(_ views: [NSView]) {
      guard controls != views else { return }
      let center = NotificationCenter.default
      for view in controls {
        center.removeObserver(self, name: NSView.frameDidChangeNotification, object: view)
      }
      controls = views
      for view in views {
        center.addObserver(
          self, selector: #selector(layoutChanged(_:)), name: NSView.frameDidChangeNotification,
          object: view)
      }
    }
  }

  /// Sits in the strip and resizes its toolbar item with the window. The toolbar fits its items
  /// before the detail column is measured, so a strip still at its old width would fold a
  /// trailing item or show a folded one for that pass.
  final class TitlebarStripAnchorView: NSView {
    var space: TitlebarStripSpace?
    var isSidebarHidden = false {
      didSet {
        if oldValue != isSidebarHidden { settleSidebarWidth() }
      }
    }

    private var room: TitlebarControlMeasurement?
    private var waitsForSidebarLayout = false
    private var contentWidth: CGFloat?
    /// The strip's width at the last sizing, in or out of the toolbar.
    private var lastWidth: CGFloat?
    private var itemWidth: NSLayoutConstraint?

    /// Prefer the live width while still allowing a toolbar in a narrow window to compress it.
    static let itemWidthPriority = NSLayoutConstraint.Priority(999.95)

    /// How long a strip the toolbar left out waits, after its width last changed, to be offered
    /// again.
    static var offerDelay: TimeInterval = 0.3

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
      room = nil
      guard let window = unsafe window, let content = window.contentView else { return }
      cancelOffer()
      space?.offeredWidth = nil
      contentWidth = content.frame.width
      center.addObserver(
        self, selector: #selector(contentResized(_:)), name: NSView.frameDidChangeNotification,
        object: content)
      room = TitlebarControlMeasurement(anchor: self, window: window)
      sizeItem()
    }

    /// The toolbar still reserves the sidebar's old space inside the collapse. A wider strip
    /// there would fold and remount its trailing controls before AppKit lays out the titlebar.
    private func settleSidebarWidth() {
      guard unsafe window != nil, !waitsForSidebarLayout else { return }
      waitsForSidebarLayout = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.waitsForSidebarLayout = false
          if unsafe self.window != nil { self.sizeItem() }
        }
      }
    }

    @objc private func contentResized(_ notification: Notification) {
      guard let content = notification.object as? NSView else { return }
      let width = content.frame.width
      defer { contentWidth = width }
      guard let space, let before = contentWidth, before != width else { return }
      // The window's columns other than the detail keep their widths through a resize.
      space.detailWidth += width - before
      sizeItem()
    }

    /// The toolbar folds away an item too wide for it and does not look at it again when it
    /// narrows: a strip sized while the window's columns were still settling at launch stayed
    /// out. One that narrowed while left out is offered again, as a new item, once it settles.
    private func scheduleOffer() {
      cancelOffer()
      perform(#selector(offerAgain), with: nil, afterDelay: Self.offerDelay, inModes: [.common])
    }

    func cancelOffer() {
      NSObject.cancelPreviousPerformRequests(
        withTarget: self, selector: #selector(offerAgain), object: nil)
    }

    /// One offer per width: a strip the window is too narrow for is not offered over and over.
    @objc private func offerAgain() {
      guard unsafe window == nil, let space, space.offeredWidth != stripWidth,
        isFoldedOnScreen(self)
      else { return }
      space.offeredWidth = stripWidth
      space.stripOffer += 1
    }

    /// Whether a toolbar on screen holds this strip's item and has folded it away. Replaced in
    /// tests, whose windows are never on screen.
    var isFoldedOnScreen: @MainActor (TitlebarStripAnchorView) -> Bool = { anchor in
      // coverage:off a toolbar folds its strip only in a window on screen; the relaunch flow
      for window in NSApp.windows where window.occlusionState.contains(.visible) {
        guard let toolbar = window.toolbar, toolbar.isVisible else { continue }
        let item = toolbar.items.first { item in
          item.view.map { anchor.isDescendant(of: $0) } ?? false
        }
        if let item { return !(toolbar.visibleItems ?? []).contains(item) }
      }
      // coverage:on
      return false
    }

    private var stripWidth: CGFloat? {
      space?.stripWidth(sidebarHidden: isSidebarHidden)
    }

    func narrow(to width: CGFloat) {
      guard let itemWidth, itemWidth.isActive, width < itemWidth.constant else { return }
      itemWidth.constant = width
    }

    /// Gives the strip's toolbar item the strip's width now, before the column's next layout.
    func sizeItem() {
      guard let width = stripWidth else { return }
      let narrowed = lastWidth.map { width < $0 } ?? false
      lastWidth = width
      guard unsafe window != nil else {
        if narrowed { scheduleOffer() }
        return
      }
      if !waitsForSidebarLayout { room?.schedule() }
      if let itemWidth, itemWidth.isActive {
        if waitsForSidebarLayout, width > itemWidth.constant, unsafe window?.inLiveResize == false {
          return
        }
        if itemWidth.constant != width { itemWidth.constant = width }
        return
      }
      let item = unsafe window?.toolbar?.items.compactMap(\.view).first { isDescendant(of: $0) }
      guard let item else { return }
      let constraint = item.widthAnchor.constraint(equalToConstant: width)
      constraint.priority = Self.itemWidthPriority
      constraint.isActive = true
      itemWidth = constraint
    }
  }

  struct TitlebarStripAnchor: NativeControlConfiguration {
    let space: TitlebarStripSpace
    let isSidebarHidden: Bool
    /// The strip's width, so a change to it updates the item.
    let width: CGFloat

    typealias Coordinator = Void
    typealias Control = TitlebarStripAnchorView
    func makeControl(context: Context) -> TitlebarStripAnchorView {
      let view = TitlebarStripAnchorView()
      refresh(view, context: context)
      return view
    }

    func refresh(_ view: TitlebarStripAnchorView, context: Context) {
      view.space = space
      view.isSidebarHidden = isSidebarHidden
      view.sizeItem()
    }

    static func releaseControl(_ view: TitlebarStripAnchorView, coordinator: ()) {
      view.cancelOffer()
    }
  }
#endif
