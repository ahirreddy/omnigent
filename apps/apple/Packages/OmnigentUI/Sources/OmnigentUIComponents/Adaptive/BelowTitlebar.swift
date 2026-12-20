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
#endif
