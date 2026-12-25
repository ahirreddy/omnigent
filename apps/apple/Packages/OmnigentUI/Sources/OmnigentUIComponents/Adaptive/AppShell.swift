import CoreGraphics
public import Foundation
import Observation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  nonisolated enum WindowSizeClass { case compact, regular }
#else
  public import UIKit
  typealias WindowSizeClass = UIUserInterfaceSizeClass
#endif

/// Fold state of the display hosting the current window.
nonisolated public enum HingePosture: Equatable, Sendable {
  /// The device has no hinge or does not report posture.
  case unavailable
  /// Folded shut.
  case closed
  /// Partly open.
  case partiallyOpen
  /// Flat.
  case fullyOpen
}
extension LayoutWidth {
  nonisolated static let regularSlack: CGFloat = 24
  nonisolated static func measuring(_ width: CGFloat, compactBelow: CGFloat, previous: Self) -> Self
  {
    width < (previous == .compact ? compactBelow + regularSlack : compactBelow)
      ? .compact : .regular
  }
}
nonisolated enum ShortWindowLayout {
  static func horizontalClass(
    horizontal: WindowSizeClass?, vertical: WindowSizeClass?
  ) -> WindowSizeClass? { vertical == .compact ? .compact : horizontal }
}
typealias UnmeasuredMinimum = MinimumSizeLayout
extension UnmeasuredMinimum {
  nonisolated static let column = CGSize(width: 240, height: 200)
}
nonisolated enum SidebarVisibility: Equatable { case automatic, detailOnly, doubleColumn, all }
/// Shows or hides a window's sidebar from outside ``AppShell``.
@MainActor
public final class SidebarToggle {
  var toggle: (@MainActor () -> Void)?
  /// Creates an empty toggle.
  public init() {}
  /// Shows the sidebar when hidden, and hides it otherwise.
  public func callAsFunction() { toggle?() }
  nonisolated static func toggled(_ visibility: SidebarVisibility) -> SidebarVisibility {
    visibility == .detailOnly ? .all : .detailOnly
  }
}
/// Persists the workspace sidebar visibility for fresh and restored windows.
@MainActor
public final class WindowSidebarVisibility {
  private static let key = "omnigent:workspace-sidebar-hidden"
  private let defaults: UserDefaults
  /// Whether this window opens with only its detail column visible.
  public private(set) var isHidden: Bool
  /// Notifies the owning window to refresh restoration data after a user change.
  public var didChange: (() -> Void)?
  /// Loads the most recent sidebar choice from workspace preferences.
  public init(defaults: UserDefaults = .standard) {
    (self.defaults, isHidden) = (defaults, defaults.bool(forKey: Self.key))
  }
  /// Restores window sidebar state without changing the default for new windows.
  public func restore(isHidden: Bool) { self.isHidden = isHidden }
  func remember(_ visibility: SidebarVisibility) {
    guard visibility == .detailOnly || visibility == .all else { return }
    let hidden = visibility == .detailOnly
    guard hidden != isHidden else { return }
    isHidden = hidden
    defaults.set(hidden, forKey: Self.key)
    didChange?()
  }
}
extension NativeViewContext {
  /// The hinge posture of the display hosting this view.
  public var hingePosture: HingePosture {
    get { self[HingePostureOption.self] }
    set { self[HingePostureOption.self] = newValue }
  }
  /// Reports how many trailing controls the active pane needs beside its tabs.
  public var titlebarTrailingItems: (@MainActor (Int?) -> Void)? {
    get { self[TrailingItemsKey.self] }
    set { self[TrailingItemsKey.self] = newValue }
  }
  /// The window's sidebar toggle, for ``AppShell`` to drive.
  public var sidebarToggle: SidebarToggle? {
    get { self[SidebarToggleOption.self] }
    set { self[SidebarToggleOption.self] = newValue }
  }
  /// The desktop workspace's sidebar visibility choice.
  public var windowSidebarVisibility: WindowSidebarVisibility? {
    get { self[WindowSidebarVisibilityOption.self] }
    set { self[WindowSidebarVisibilityOption.self] = newValue }
  }
  /// Opens the session chooser on pages without a tab strip.
  public var sessionlessNewTab: (@MainActor (NativeViewContext) -> NativeView)? {
    get { self[NewTabButton.self] }
    set { self[NewTabButton.self] = newValue }
  }
  var hasDeviceHinge: Bool { hingePosture != .unavailable }
  private enum HingePostureOption: NativeContextKey {
    static let defaultValue: HingePosture = .unavailable
  }
  private enum TrailingItemsKey: NativeContextKey {
    static let defaultValue: (@MainActor (Int?) -> Void)? = nil
  }
  private enum SidebarToggleOption: NativeContextKey {
    static let defaultValue: SidebarToggle? = nil
  }
  private enum WindowSidebarVisibilityOption: NativeContextKey {
    static let defaultValue: WindowSidebarVisibility? = nil
  }
  private enum NewTabButton: NativeContextKey {
    static let defaultValue: (@MainActor (NativeViewContext) -> NativeView)? = nil
  }
}
enum SidebarLaunchState: String {
  case collapsed, peek
  static let defaultsKey = "OmnigentSidebar"
  static let current = read(.standard)
  static func read(_ defaults: UserDefaults) -> Self? {
    defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:))
  }
}
enum AppShellMetrics {
  static let sidebarMinWidth: CGFloat = 220
  static let sidebarIdealWidth: CGFloat = 248
  static let sidebarMaxWidth: CGFloat = 320
}
/// Titlebar tab state source for the active window.
public struct ShellTabs {
  let isShown: () -> Bool
  let content: () -> TabStripContent
  /// Creates the window's titlebar tab state source.
  public init(isShown: @escaping () -> Bool, content: @escaping () -> TabStripContent) {
    (self.isShown, self.content) = (isShown, content)
  }
}
@MainActor
final class ShellColumns {
  var visibility: SidebarVisibility { didSet { saved?.remember(visibility) } }
  private let saved: WindowSidebarVisibility?
  let stripSpace: TitlebarStripSpace
  #if os(macOS)
    weak var sidebar: NSSplitViewItem?
    func applySidebarRequest(_ visibility: SidebarVisibility, in window: NSWindow?) -> Bool {
      guard let window, window.isVisible, !window.inLiveResize,
        visibility == .all || visibility == .detailOnly,
        let sidebar, sidebar.canCollapse, SidebarSlide.collapsesAtOnce(sidebar),
        !splitViewShows(visibility),
        let controller = sidebar.viewController.parent as? NSSplitViewController
      else { return false }
      controller.toggleSidebar(nil)
      return splitViewShows(visibility)
    }
    func needsLayoutAroundToggle(
      to visibility: SidebarVisibility, holdsAnimations: Bool, liveResize: Bool
    ) -> Bool { liveResize || !holdsAnimations || !splitViewShows(visibility) }
    func splitViewShows(_ visibility: SidebarVisibility) -> Bool {
      sidebar.map { $0.isCollapsed == (visibility == .detailOnly) } ?? false
    }
  #else
    func splitViewShows(_ visibility: SidebarVisibility) -> Bool { false }
  #endif
  init(_ visibility: SidebarVisibility, saved: WindowSidebarVisibility? = nil) {
    self.visibility = visibility
    stripSpace = TitlebarStripSpace(isSidebarHidden: visibility == .detailOnly)
    self.saved = saved
  }
  convenience init(launchingWith saved: WindowSidebarVisibility?) {
    let override = SidebarLaunchState.current != nil
    let hidden = override || saved?.isHidden == true
    self.init(hidden ? .detailOnly : .all, saved: override ? nil : saved)
  }
}
@MainActor
@Observable
final class TitlebarStripSpace {
  var detailWidth: CGFloat = 0
  var isSidebarHidden: Bool
  var trailingItems: Int?
  var controlWidth: CGFloat = 0
  var stripOffer = 0
  @ObservationIgnored var offeredWidth: CGFloat?
  #if os(macOS)
    var measuredRoom: (reserved: CGFloat, sidebarHidden: Bool)?
  #endif
  init(isSidebarHidden: Bool = false) { self.isSidebarHidden = isSidebarHidden }
  func stripWidth(sidebarHidden: Bool) -> CGFloat {
    #if os(macOS)
      if let room = measuredRoom, room.sidebarHidden == sidebarHidden {
        return max(TitlebarMetrics.minimumStrip, (detailWidth - room.reserved).rounded(.down))
      }
    #endif
    return TitlebarMetrics.stripWidth(
      detailWidth: detailWidth, isSidebarHidden: sidebarHidden, trailingItems: trailingItems,
      controlWidth: controlWidth)
  }
}
enum TitlebarMetrics {
  #if os(macOS)
    static let collapsedLeading: CGFloat = 150
    static let trailingReserve: CGFloat = 236
    static func trailingWidth(items: Int) -> CGFloat { 32 + 36 * CGFloat(items) }
  #else
    static let collapsedLeading: CGFloat = 64
    static let trailingReserve: CGFloat = 300
    static func trailingWidth(items: Int) -> CGFloat { trailingReserve }
  #endif
  static let minimumStrip: CGFloat = 220
  static let newTabControls: CGFloat = 64
  static func stripWidth(
    detailWidth: CGFloat, isSidebarHidden: Bool, trailingItems: Int?, controlWidth: CGFloat = 0
  ) -> CGFloat {
    let leading = isSidebarHidden ? collapsedLeading : 0
    let trailing = trailingItems.map { trailingWidth(items: $0) } ?? trailingReserve
    let width = detailWidth - leading - max(trailing + newTabControls, controlWidth)
    return max(minimumStrip, width.rounded(.down))
  }
}
enum TitlebarTrailingItems {
  static let defaultValue: Int? = nil
  static func reduce(value: inout Int?, nextValue: () -> Int?) { value = nextValue() ?? value }
}
/// The tabs in the current pane and the actions they offer.
public typealias TabStripContent = (state: TabsState, actions: TabActions)
/// A window with independently updating navigation, tabs and selected content.
public struct AppShell {
  fileprivate let sidebar: () -> SidebarViewState
  fileprivate let selection: NativeValue<SidebarDestination?>
  fileprivate let searchText: () -> NativeValue<String>
  fileprivate let actions: SidebarActions
  fileprivate let tabs: ShellTabs?
  fileprivate let visibility: WindowSidebarVisibility?
  fileprivate let detail: (SidebarDestination?, NativeViewContext) -> NativeView
  fileprivate let updateDetail: ((NativeView, SidebarDestination?, NativeViewContext) -> Void)?
  /// Creates a shell for a sidebar snapshot.
  public init(
    sidebar: SidebarViewState, selection: NativeValue<SidebarDestination?>,
    searchText: NativeValue<String>, actions: SidebarActions, tabs: TabStripContent? = nil,
    updateDetail: ((NativeView, SidebarDestination?, NativeViewContext) -> Void)? = nil,
    detail: @escaping (SidebarDestination?, NativeViewContext) -> NativeView
  ) {
    self.sidebar = { sidebar }
    self.selection = selection
    self.searchText = { searchText }
    self.actions = actions
    self.tabs = tabs.map { snapshot in ShellTabs(isShown: { true }, content: { snapshot }) }
    visibility = nil
    (self.detail, self.updateDetail) = (detail, updateDetail)
  }
  /// Creates a shell whose detail maintains its own mounted pages when selection changes.
  public init(
    sidebar: @escaping () -> SidebarViewState, selection: NativeValue<SidebarDestination?>,
    searchText: @escaping () -> NativeValue<String>, actions: SidebarActions,
    tabs: ShellTabs? = nil, sidebarVisibility: WindowSidebarVisibility? = nil,
    updateDetail: ((NativeView, NativeViewContext) -> Void)? = nil,
    detail: @escaping (NativeViewContext) -> NativeView
  ) {
    (self.sidebar, self.selection, self.searchText) = (sidebar, selection, searchText)
    (self.actions, self.tabs, visibility) = (actions, tabs, sidebarVisibility)
    self.detail = { _, context in detail(context) }
    self.updateDetail = updateDetail.map { update in { view, _, context in update(view, context) } }
  }
  /// Mounts the columns once for the lifetime of a window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let shell = ShellBody(
      columns: ShellColumns(launchingWith: visibility ?? context.windowSidebarVisibility))
    shell.apply(self, in: context)
    return shell
  }
  /// Rebinds the existing window without replacing its split controller.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ShellBody)?.apply(self, in: context)
  }
}
private final class ShellBody: NativeLayoutView {
  private let panes: WorkspaceColumns
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let (sidebar, selection) = (NativeObservation(), NativeObservation())
  private let (strip, overview) = (NativeObservation(), SessionOverviewSpace())
  private let (drag, toggle) = (TabDragTracker(), SidebarToggle())
  private var input: AppShell?
  private var context = NativeViewContext()
  private var (activeCommands, currentTabs): (NativeViewContext?, TabStripContent?) = (nil, nil)
  private var initialStrip = false
  private var currentSidebar: SidebarViewState?
  private var previousDestination: SidebarDestination?
  init(columns: ShellColumns) {
    panes = WorkspaceColumns(columns: columns)
    super.init(frame: .zero)
    panes.installCanvas(canvas)
    addSubview(panes)
    panes.installInShell(self)
    panes.onLayoutChange = { [weak self] in self?.refreshLayout() }
    panes.onPeekChange = { [weak self] in self?.showSidebar() }
  }
  func apply(_ shell: AppShell, in context: NativeViewContext) {
    #if DEBUG
      FrameMonitor.count("shell")
      RenderTally.count("shell")
    #endif
    (input, self.context) = (shell, context)
    canvas.configure(.canvas, in: context)
    self.context.presentationAnchor = context.presentationAnchor ?? self
    self.context.tabDragTracker = drag
    self.context.sessionOverviewSpace = overview
    self.context.sidebarToggle = context.sidebarToggle ?? toggle
    self.context.sidebarToggle?.toggle = { [weak panes] in panes?.toggle() }
    self.context.workspaceCommands = { [weak self] commands in
      guard let self else { return }
      self.activeCommands = commands
      self.publishCommands(in: context)
    }
    self.context.publishConversationToolbar = { [weak panes] items in panes?.showConversation(items)
    }
    self.context.titlebarTrailingItems = { [weak panes] count in
      guard let space = panes?.columns.stripSpace, space.trailingItems != count else { return }
      space.trailingItems = count
    }
    self.context.sessionTitle = { [weak panes] title, subtitle in
      panes?.title(title, subtitle: subtitle)
    }
    panes.prepare(in: self.context)
    observe(shell, in: context)
  }
  private func observe(_ shell: AppShell, in context: NativeViewContext) {
    sidebar.bind {
      shell.sidebar()
    } update: { [weak self] state in
      guard let self else { return }
      self.currentSidebar = state
      self.context.setSessionListCommands(state, actions: shell.actions)
      self.showSidebar()
      self.publishCommands(in: context)
    }
    selection.cancel()
    initialStrip = true
    strip.start {
      guard let tabs = shell.tabs, tabs.isShown() else { return nil as TabStripContent? }
      return tabs.content()
    } deliver: { [weak self] tabs in
      guard let self else { return }
      let visibilityChanged = (self.currentTabs == nil) != (tabs == nil)
      self.currentTabs = tabs
      self.showTabs()
      if !self.initialStrip, visibilityChanged { self.showDetail() }
    }
    initialStrip = false
    selection.bind {
      shell.selection.value
    } update: { [weak self] destination in
      guard let self else { return }
      self.panes.selected(destination)
      self.showDetail()
    }
  }
  private func publishCommands(in context: NativeViewContext) {
    var commands = activeCommands ?? self.context
    commands.sessionListCommands = self.context.sessionListCommands
    context.workspaceCommands?(commands)
  }
  private func refreshLayout() {
    showTabs()
    showSidebar()
    showDetail()
  }
  private func showTabs() {
    #if DEBUG
      if currentTabs != nil {
        FrameMonitor.count("strip")
        RenderTally.count("strip")
      }
    #endif
    panes.showTabs(currentTabs, in: context)
  }
  private func showDetail() {
    guard let input else { return }
    let destination = input.selection.value
    let values = panes.detailContext(context)
    defer { previousDestination = destination }
    if let view = panes.detail.content, let update = input.updateDetail {
      update(view, destination, values)
    } else if panes.detail.content != nil, previousDestination == destination {
      return
    } else {
      panes.detail.content = input.detail(destination, values)
    }
  }
  private func showSidebar() {
    guard let state = currentSidebar, let input else { return }
    #if DEBUG
      FrameMonitor.count("sidebar")
      RenderTally.count("sidebar")
    #endif
    let sidebar = SidebarView(
      state: state, selection: panes.destination(input.selection),
      searchText: input.searchText(), actions: input.actions)
    panes.showSidebar(sidebar, in: context)
  }
  override func arrange(in rect: CGRect) {
    if overview.isWide != (rect.width >= 1280) { overview.isWide = rect.width >= 1280 }
    panes.placeInShell(rect)
  }
}
extension NativeSlot {
  func showSidebar(_ sidebar: SidebarView, in context: NativeViewContext) {
    if let content {
      sidebar.update(content, in: context)
    } else {
      content = sidebar.makeView(in: context)
    }
  }
  func showStrip(_ tabs: TabStripContent?, in context: NativeViewContext) {
    guard let tabs else {
      content = nil
      return
    }
    let strip = TabStrip(
      state: tabs.state, actions: tabs.actions, isInTitlebar: true, includesControls: false)
    if let content {
      strip.update(content, in: context)
    } else {
      content = strip.makeView(in: context)
    }
  }
  func showConversation(_ items: ConversationToolbarItems?, in context: NativeViewContext) {
    guard let items else {
      content = nil
      return
    }
    let controls = ConversationToolbar(items: items)
    if let content {
      controls.update(content, in: context)
    } else {
      content = controls.makeView(in: context)
    }
  }
}
#if os(macOS)

  final class WorkspaceColumns: NativeLayoutView {
    let columns: ShellColumns
    let detail = BelowTitlebar(frame: .zero)
    private let sidebar = BelowTitlebar(frame: .zero)
    private let (controller, peek) = (NSSplitViewController(), NativeSlot())
    private let tracking = LeadingEdgePointerTracker()
    private let titlebar: WorkspaceToolbar
    private var (collapse, slide): (NSKeyValueObservation?, SidebarSlide?) = (nil, nil)
    private var (isPeeking, measured) = (SidebarLaunchState.current == .peek, LayoutWidth.regular)
    private var sidebarSpan = AppShellMetrics.sidebarIdealWidth
    private var (compact, pending) = (false, false)
    var onLayoutChange: (() -> Void)?
    var onPeekChange: (() -> Void)?
    init(columns: ShellColumns) {
      self.columns = columns
      titlebar = WorkspaceToolbar(split: controller.splitView, space: columns.stripSpace)
      super.init(frame: .zero)
      let split = controller.splitView
      (split.isVertical, split.dividerStyle, split.wantsLayer) = (true, .thin, true)
      split.frame = CGRect(x: 0, y: 0, width: 1100, height: 700)
      sidebar.frame = CGRect(x: 0, y: 0, width: AppShellMetrics.sidebarIdealWidth, height: 700)
      sidebar.wantsLayer = true
      let leading = NSViewController()
      leading.view = sidebar
      let list = NSSplitViewItem(sidebarWithViewController: leading)
      list.minimumThickness = AppShellMetrics.sidebarMinWidth
      list.maximumThickness = AppShellMetrics.sidebarMaxWidth
      (list.canCollapse, list.automaticallyAdjustsSafeAreaInsets, list.isCollapsed) = (
        true, false, columns.visibility == .detailOnly
      )
      let content = NSViewController()
      detail.wantsLayer = true
      detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      detail.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
      content.view = detail
      let page = NSSplitViewItem(viewController: content)
      page.minimumThickness = UnmeasuredMinimum.column.width
      page.automaticallyAdjustsSafeAreaInsets = false
      controller.splitViewItems = [list, page]
      columns.sidebar = list
      for child in [controller.view, peek, tracking] { addSubview(child) }
      peek.identify("sidebar-peek")
      (peek.isHidden, tracking.isHidden) = (!isPeeking, !list.isCollapsed)
      tracking.panelWidth = AppShellMetrics.sidebarIdealWidth + Theme.Spacing.small * 2
      tracking.peek = SidebarPeek(isShown: isPeeking)
      tracking.visibility = NativeValue(
        { [weak self] in self?.isPeeking ?? false },
        { [weak self] in self?.setPeeking($0) })
      titlebar.toggle = { [weak self] in self?.toggle() }
      detail.widthChanged = { [weak self] width in self?.measure(width) }
      if SidebarSlideMode.launchValue != .animated {
        slide = SidebarSlide(controller, mode: SidebarSlideMode.launchValue)
      }
      collapse = list.observe(\.isCollapsed, options: [.prior, .old, .new]) {
        [weak self] _, change in
        let (expanding, hidden) = (change.isPrior && change.oldValue == true, change.newValue)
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
      (columns.stripSpace.isSidebarHidden, tracking.isHidden) = (hidden, !hidden)
      if !hidden {
        tracking.peek = SidebarPeek()
        setPeeking(false)
      }
      requestLayout()
    }
    private func setPeeking(_ shown: Bool) {
      guard isPeeking != shown, !shown || columns.sidebar?.isCollapsed == true else { return }
      (isPeeking, peek.isHidden) = (shown, !shown)
      if shown { onPeekChange?() } else { peek.content = nil }
    }
    func installCanvas(_ canvas: ThemeBackdrop) {
      detail.addSubview(canvas)
      canvas.frame = detail.bounds
    }
    func installInShell(_ shell: NativeView) {}
    func placeInShell(_ rect: CGRect) { place(in: rect) }
    func prepare(in context: NativeViewContext) {
      installToolbarIfNeeded()
      (tracking.isRightToLeft, compact) = (context.isRightToLeft, context.layoutWidth == .compact)
    }
    func destination(_ selection: NativeValue<SidebarDestination?>)
      -> NativeValue<SidebarDestination?>
    { selection }
    func selected(_ destination: SidebarDestination?) {
      switch destination {
      case .newSession: titlebar.title("New Session", subtitle: "")
      case .nestedSession: titlebar.title("Add Nested Agent", subtitle: "")
      default: break
      }
    }
    func showSidebar(_ input: SidebarView, in context: NativeViewContext) {
      sidebar.showSidebar(input, in: context)
      guard isPeeking else { return }
      if let surface = peek.content as? SidebarPeekSurface {
        surface.update(input, in: context)
      } else {
        peek.content = SidebarPeekSurface(input, in: context)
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
      if !space.isSidebarHidden, span >= AppShellMetrics.sidebarMinWidth { sidebarSpan = span }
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
          x: isLayoutRightToLeft ? rect.maxX - margin - width : margin, y: top,
          width: width, height: max(0, rect.height - top - margin)))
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
    private let panel = NativeSlot()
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
  @MainActor
  final class TitlebarControlMeasurement: NSObject {
    private weak var anchor: TitlebarStripAnchorView?
    private var controls: [NSView] = []
    private var pending = false
    init(anchor: TitlebarStripAnchorView, window: NSWindow) {
      self.anchor = anchor
      super.init()
      let center = NotificationCenter.default
      if let toolbar = window.toolbar {
        for name in [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification] {
          center.addObserver(
            self, selector: #selector(layoutChanged(_:)), name: name, object: toolbar)
        }
      }
      center.addObserver(
        self, selector: #selector(layoutChanged(_:)), name: NSWindow.didEndLiveResizeNotification,
        object: window)
      schedule()
    }
    @objc private func layoutChanged(_ notification: Notification) { schedule() }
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
      var needed: CGFloat = 0
      for item in trailing {
        guard let view = item.view else { continue }
        let ideal = view.fittingSize.width
        needed += item.isVisible ? max(0, ideal - view.frame.width) : ideal + Theme.Spacing.small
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
  final class TitlebarStripAnchorView: NSView {
    var space: TitlebarStripSpace?
    var isSidebarHidden = false {
      didSet { if oldValue != isSidebarHidden { settleSidebarWidth() } }
    }
    private var room: TitlebarControlMeasurement?
    private var waitsForSidebarLayout = false
    private var (contentWidth, lastWidth): (CGFloat?, CGFloat?) = (nil, nil)
    private var itemWidth: NSLayoutConstraint?
    static let itemWidthPriority = NSLayoutConstraint.Priority(999.95)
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
      space.detailWidth += width - before
      sizeItem()
    }
    private func scheduleOffer() {
      cancelOffer()
      perform(#selector(offerAgain), with: nil, afterDelay: Self.offerDelay, inModes: [.common])
    }
    func cancelOffer() {
      NSObject.cancelPreviousPerformRequests(
        withTarget: self, selector: #selector(offerAgain), object: nil)
    }
    @objc private func offerAgain() {
      guard unsafe window == nil, let space, space.offeredWidth != stripWidth,
        isFoldedOnScreen(self)
      else { return }
      (space.offeredWidth, space.stripOffer) = (stripWidth, space.stripOffer + 1)
    }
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
    private var stripWidth: CGFloat? { space?.stripWidth(sidebarHidden: isSidebarHidden) }
    func narrow(to width: CGFloat) {
      guard let itemWidth, itemWidth.isActive, width < itemWidth.constant else { return }
      itemWidth.constant = width
    }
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
      (constraint.priority, constraint.isActive, itemWidth) = (
        Self.itemWidthPriority, true, constraint
      )
    }
  }
#endif
