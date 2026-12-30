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
  nonisolated static func measuring(_ width: CGFloat, compactBelow: CGFloat, previous: Self) -> Self {
    width < (previous == .compact ? compactBelow + regularSlack : compactBelow) ? .compact : .regular
  }
}
nonisolated enum ShortWindowLayout {
  static func horizontalClass(horizontal: WindowSizeClass?, vertical: WindowSizeClass?) -> WindowSizeClass? {
    vertical == .compact ? .compact : horizontal
  }
}
typealias UnmeasuredMinimum = MinimumSizeLayout
extension UnmeasuredMinimum { nonisolated static let column = CGSize(width: 240, height: 200) }
nonisolated enum SidebarVisibility: Equatable { case automatic, detailOnly, doubleColumn, all }
/// Shows or hides a window's sidebar from outside ``AppShell``.
@MainActor public final class SidebarToggle {
  var toggle: (@MainActor () -> Void)?
  /// Creates an empty toggle.
  public init() {}
  /// Shows the sidebar when hidden, and hides it otherwise.
  public func callAsFunction() { toggle?() }
  nonisolated static func toggled(_ visibility: SidebarVisibility) -> SidebarVisibility { visibility == .detailOnly ? .all : .detailOnly }
}
/// Persists the workspace sidebar visibility for fresh and restored windows.
@MainActor public final class WindowSidebarVisibility {
  private static let key = "omnigent:workspace-sidebar-hidden"
  private let defaults: UserDefaults
  /// Whether this window opens with only its detail column visible.
  public private(set) var isHidden: Bool
  /// Notifies the owning window to refresh restoration data after a user change.
  public var didChange: (() -> Void)?
  /// Loads the most recent sidebar choice from workspace preferences.
  public init(defaults: UserDefaults = .standard) { (self.defaults, isHidden) = (defaults, defaults.bool(forKey: Self.key)) }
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
/// Window-level connection status and issues displayed inside the phone top status pill.
public struct WorkspaceHeaderAlert {
  public struct Problem: Equatable, Sendable {
    public let title: String
    public let detail: String?
    public init(title: String, detail: String? = nil) { (self.title, self.detail) = (title, detail) }
  }
  public var connection: ConnectionBannerState?
  public var problems: [Problem]
  public var retry: (@MainActor () -> Void)?
  public var dismissProblems: (@MainActor () -> Void)?
  public var isEmpty: Bool { connection == nil && problems.isEmpty }
  public init(
    connection: ConnectionBannerState? = nil, problems: [Problem] = [],
    retry: (@MainActor () -> Void)? = nil, dismissProblems: (@MainActor () -> Void)? = nil
  ) {
    (self.connection, self.problems, self.retry, self.dismissProblems) = (connection, problems, retry, dismissProblems)
  }
}
extension NativeViewContext {
  private enum HingePostureOption: NativeContextKey { static let defaultValue = HingePosture.unavailable }
  private enum TrailingItemsTag {}
  private enum NewTabButtonTag {}
  private enum HeaderAlertTag {}
  /// The hinge posture of the display hosting this view.
  public var hingePosture: HingePosture { get { self[HingePostureOption.self] } set { self[HingePostureOption.self] = newValue } }
  /// Reports how many trailing controls the active pane needs beside its tabs.
  public var titlebarTrailingItems: (@MainActor (Int?) -> Void)? { get { self[NilContextKey<TrailingItemsTag, @MainActor (Int?) -> Void>.self] } set { self[NilContextKey<TrailingItemsTag, @MainActor (Int?) -> Void>.self] = newValue } }
  /// The window's sidebar toggle, for ``AppShell`` to drive.
  public var sidebarToggle: SidebarToggle? { get { self[NilContextKey<SidebarToggle, SidebarToggle>.self] } set { self[NilContextKey<SidebarToggle, SidebarToggle>.self] = newValue } }
  /// The desktop workspace's sidebar visibility choice.
  public var windowSidebarVisibility: WindowSidebarVisibility? { get { self[NilContextKey<WindowSidebarVisibility, WindowSidebarVisibility>.self] } set { self[NilContextKey<WindowSidebarVisibility, WindowSidebarVisibility>.self] = newValue } }
  /// Opens the session chooser on pages without a tab strip.
  public var sessionlessNewTab: (@MainActor (NativeViewContext) -> NativeView)? { get { self[NilContextKey<NewTabButtonTag, @MainActor (NativeViewContext) -> NativeView>.self] } set { self[NilContextKey<NewTabButtonTag, @MainActor (NativeViewContext) -> NativeView>.self] = newValue } }
  /// Publishes window-level connection and error status into the mobile top pill.
  public var publishHeaderAlert: (@MainActor (WorkspaceHeaderAlert?) -> Void)? { get { self[NilContextKey<HeaderAlertTag, @MainActor (WorkspaceHeaderAlert?) -> Void>.self] } set { self[NilContextKey<HeaderAlertTag, @MainActor (WorkspaceHeaderAlert?) -> Void>.self] = newValue } }
  var hasDeviceHinge: Bool { hingePosture != .unavailable }
}
enum SidebarLaunchState: String {
  case collapsed, peek
  static let defaultsKey = "OmnigentSidebar"
  static let current = read(.standard)
  static func read(_ defaults: UserDefaults) -> Self? { defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) }
}
enum AppShellMetrics {
  static let (sidebarMinWidth, sidebarIdealWidth, sidebarMaxWidth): (CGFloat, CGFloat, CGFloat) = (220, 248, 320)
}
/// Titlebar tab state source for the active window.
public struct ShellTabs {
  let isShown: () -> Bool
  let content: () -> TabStripContent
  /// Creates the window's titlebar tab state source.
  public init(isShown: @escaping () -> Bool, content: @escaping () -> TabStripContent) { (self.isShown, self.content) = (isShown, content) }
}
@MainActor final class ShellColumns {
  var visibility: SidebarVisibility { didSet { saved?.remember(visibility) } }
  private let saved: WindowSidebarVisibility?
  let stripSpace: TitlebarStripSpace
  #if os(macOS)
    weak var sidebar: NSSplitViewItem?
  #endif
  init(_ visibility: SidebarVisibility, saved: WindowSidebarVisibility? = nil) {
    (self.visibility, stripSpace, self.saved) = (visibility, TitlebarStripSpace(isSidebarHidden: visibility == .detailOnly), saved)
  }
  convenience init(launchingWith saved: WindowSidebarVisibility?) {
    let override = SidebarLaunchState.current != nil
    self.init(override || saved?.isHidden == true ? .detailOnly : .all, saved: override ? nil : saved)
  }
}
@MainActor @Observable final class TitlebarStripSpace {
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
      if let room = measuredRoom, room.sidebarHidden == sidebarHidden { return max(TitlebarMetrics.minimumStrip, (detailWidth - room.reserved).rounded(.down)) }
    #endif
    return TitlebarMetrics.stripWidth(detailWidth: detailWidth, isSidebarHidden: sidebarHidden, trailingItems: trailingItems, controlWidth: controlWidth)
  }
}
enum TitlebarMetrics {
  static let collapsedLeading: CGFloat = platformValue(mac: 150, ios: 64)
  static let trailingReserve: CGFloat = platformValue(mac: 184, ios: 300)
  static let (minimumStrip, newTabControls): (CGFloat, CGFloat) = (220, 52)
  static func trailingWidth(items: Int) -> CGFloat { platformValue(mac: 24 + 26 * CGFloat(items), ios: trailingReserve) }
  static func stripWidth(detailWidth: CGFloat, isSidebarHidden: Bool, trailingItems: Int?, controlWidth: CGFloat = 0) -> CGFloat {
    let leading = isSidebarHidden ? collapsedLeading : 0
    let trailing = trailingItems.map { trailingWidth(items: $0) } ?? trailingReserve
    return max(minimumStrip, (detailWidth - leading - max(trailing + newTabControls, controlWidth)).rounded(.down))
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
  public init(sidebar: SidebarViewState, selection: NativeValue<SidebarDestination?>, searchText: NativeValue<String>, actions: SidebarActions, tabs: TabStripContent? = nil, updateDetail: ((NativeView, SidebarDestination?, NativeViewContext) -> Void)? = nil, detail: @escaping (SidebarDestination?, NativeViewContext) -> NativeView) {
    (self.sidebar, self.selection, self.searchText, self.actions, visibility) = ({ sidebar }, selection, { searchText }, actions, nil)
    self.tabs = tabs.map { snapshot in ShellTabs(isShown: { true }, content: { snapshot }) }
    (self.detail, self.updateDetail) = (detail, updateDetail)
  }
  /// Creates a shell whose detail maintains its own mounted pages when selection changes.
  public init(sidebar: @escaping () -> SidebarViewState, selection: NativeValue<SidebarDestination?>, searchText: @escaping () -> NativeValue<String>, actions: SidebarActions, tabs: ShellTabs? = nil, sidebarVisibility: WindowSidebarVisibility? = nil, updateDetail: ((NativeView, NativeViewContext) -> Void)? = nil, detail: @escaping (NativeViewContext) -> NativeView) {
    (self.sidebar, self.selection, self.searchText, self.actions, self.tabs, visibility) = (sidebar, selection, searchText, actions, tabs, sidebarVisibility)
    self.detail = { _, context in detail(context) }
    self.updateDetail = updateDetail.map { update in { view, _, context in update(view, context) } }
  }
  /// Mounts the columns once for the lifetime of a window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let shell = ShellBody(columns: ShellColumns(launchingWith: visibility ?? context.windowSidebarVisibility))
    shell.apply(self, in: context)
    return shell
  }
  /// Rebinds the existing window without replacing its split controller.
  public func update(_ view: NativeView, in context: NativeViewContext) { (view as? ShellBody)?.apply(self, in: context) }
}
private final class ShellBody: NativeLayoutView {
  private let panes: WorkspaceColumns
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let (sidebar, selection, strip) = (NativeObservation(), NativeObservation(), NativeObservation())
  private let (overview, drag, toggle) = (SessionOverviewSpace(), TabDragTracker(), SidebarToggle())
  private var (input, context, initialStrip): (AppShell?, NativeViewContext, Bool) = (nil, .init(), false)
  private var (activeCommands, currentTabs, currentSidebar, previousDestination): (NativeViewContext?, TabStripContent?, SidebarViewState?, SidebarDestination?) = (nil, nil, nil, nil)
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
    self.context.publishConversationToolbar = { [weak panes] items in panes?.showConversation(items) }
    self.context.titlebarTrailingItems = { [weak panes] count in
      guard let space = panes?.columns.stripSpace, space.trailingItems != count else { return }
      space.trailingItems = count
    }
    self.context.sessionTitle = { [weak panes] title, subtitle in panes?.title(title, subtitle: subtitle) }
    #if !os(macOS)
      self.context.publishHeaderAlert = { [weak panes] alert in panes?.showHeaderAlert(alert) }
    #endif
    panes.prepare(in: self.context)
    observe(shell, in: context)
  }
  private func observe(_ shell: AppShell, in context: NativeViewContext) {
    sidebar.bind(key: 0, { shell.sidebar() }, update: { [weak self] state in
      guard let self else { return }
      currentSidebar = state
      self.context.setSessionListCommands(state, actions: shell.actions)
      showSidebar()
      publishCommands(in: context)
    })
    initialStrip = true
    strip.start(key: shell.tabs != nil, { shell.tabs.flatMap { $0.isShown() ? $0.content() : nil } }, deliver: { [weak self] tabs in
      guard let self else { return }
      let visibilityChanged = (currentTabs == nil) != (tabs == nil)
      currentTabs = tabs
      showTabs()
      if !initialStrip, visibilityChanged { showDetail() }
    })
    initialStrip = false
    selection.bind(key: 0, { shell.selection.value }, update: { [weak self] destination in
      guard let self else { return }
      syncNonSessionHeader(for: destination)
      panes.selected(destination)
      showDetail()
    })
  }
  private func syncNonSessionHeader(for destination: SidebarDestination?) {
    switch destination {
    case .session, .nestedSession:
      return
    case .newSession:
      panes.showConversation(nil)
      panes.title("New session", subtitle: "")
    case .inbox:
      panes.showConversation(nil)
      panes.title("Inbox", subtitle: "")
    case .canvas:
      panes.showConversation(nil)
      panes.title("Canvas", subtitle: "")
    case .automations:
      panes.showConversation(nil)
      panes.title("Automations", subtitle: "")
    case .workflows:
      panes.showConversation(nil)
      panes.title("Workflows", subtitle: "")
    case .usage:
      panes.showConversation(nil)
      panes.title("Usage", subtitle: "")
    case .project(let id):
      panes.showConversation(nil)
      let name = currentSidebar?.projectsByID[id]?.name ?? currentSidebar?.projects.first(where: { $0.id == id })?.name
      panes.title(name ?? "Project", subtitle: "")
    case .grid(let id):
      panes.showConversation(nil)
      let name = currentSidebar?.grids.first(where: { $0.id == id })?.title
      panes.title(name ?? "Grid", subtitle: "")
    case .extensionPage:
      panes.showConversation(nil)
      let name = currentSidebar?.extensionEntries.first(where: { $0.destination == destination })?.label
      panes.title(name ?? "Extension", subtitle: "")
    case nil:
      panes.showConversation(nil)
      panes.title("Omnigent", subtitle: "")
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
    let (destination, values) = (input.selection.value, panes.detailContext(context))
    defer { previousDestination = destination }
    if let view = panes.detail.content, let update = input.updateDetail { update(view, destination, values) }
    else if panes.detail.content == nil || previousDestination != destination { panes.detail.content = input.detail(destination, values) }
  }
  private func showSidebar() {
    guard let state = currentSidebar, let input else { return }
    #if DEBUG
      FrameMonitor.count("sidebar")
      RenderTally.count("sidebar")
    #endif
    panes.showSidebar(SidebarView(state: state, selection: panes.destination(input.selection), searchText: input.searchText(), actions: input.actions), in: context)
  }
  override func arrange(in rect: CGRect) {
    if overview.isWide != (rect.width >= 1280) { overview.isWide = rect.width >= 1280 }
    panes.placeInShell(rect)
  }
}
extension SidebarView: SlotContent {}
extension TabStrip: SlotContent {}
extension NativeSlot {
  func showSidebar(_ sidebar: SidebarView, in context: NativeViewContext) { show(sidebar, in: context) }
  func showStrip(_ tabs: TabStripContent?, in context: NativeViewContext) {
    show(tabs.map { TabStrip(state: $0.state, actions: $0.actions, isInTitlebar: true, includesControls: false) }, in: context)
  }
  @discardableResult
  func showConversation(_ items: ConversationToolbarItems?, in context: NativeViewContext) -> Bool {
    guard let items else {
      let hadContent = content != nil
      content = nil
      return hadContent
    }
    if let bar = content as? ConversationToolbarBarView {
      return bar.show(items, in: context)
    }
    show(ConversationToolbar(items: items), in: context)
    return true
  }
}
#if os(macOS)
  final class WorkspaceColumns: NativeLayoutView {
    let columns: ShellColumns
    let detail = BelowTitlebar(frame: .zero)
    private let sidebar = BelowTitlebar(frame: .zero)
    private let (controller, peek, tracking) = (NSSplitViewController(), NativeSlot(), LeadingEdgePointerTracker())
    private let titlebar: WorkspaceToolbar
    private var (collapse, slide): (NSKeyValueObservation?, SidebarSlide?) = (nil, nil)
    private var (isPeeking, measured, sidebarSpan, compact, pending) = (SidebarLaunchState.current == .peek, LayoutWidth.regular, AppShellMetrics.sidebarIdealWidth, false, false)
    var onLayoutChange: (() -> Void)?
    var onPeekChange: (() -> Void)?
    init(columns: ShellColumns) {
      self.columns = columns
      titlebar = WorkspaceToolbar(split: controller.splitView, space: columns.stripSpace)
      super.init(frame: .zero)
      let split = controller.splitView
      (split.isVertical, split.dividerStyle, split.wantsLayer, split.frame) = (true, .thin, true, CGRect(x: 0, y: 0, width: 1100, height: 700))
      (sidebar.frame, sidebar.wantsLayer) = (CGRect(x: 0, y: 0, width: AppShellMetrics.sidebarIdealWidth, height: 700), true)
      let (leading, content) = (NSViewController(), NSViewController())
      (leading.view, detail.wantsLayer, content.view) = (sidebar, true, detail)
      detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      detail.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
      let (list, page) = (NSSplitViewItem(sidebarWithViewController: leading), NSSplitViewItem(viewController: content))
      (list.minimumThickness, list.maximumThickness, list.canCollapse, list.automaticallyAdjustsSafeAreaInsets, list.isCollapsed) = (
        AppShellMetrics.sidebarMinWidth, AppShellMetrics.sidebarMaxWidth, true, false, columns.visibility == .detailOnly)
      (page.minimumThickness, page.automaticallyAdjustsSafeAreaInsets, controller.splitViewItems, columns.sidebar) = (UnmeasuredMinimum.column.width, false, [list, page], list)
      addSubviews([controller.view, peek, tracking])
      peek.identify("sidebar-peek")
      (peek.isHidden, tracking.isHidden, tracking.panelWidth, tracking.peek) = (!isPeeking, !list.isCollapsed, AppShellMetrics.sidebarIdealWidth + Theme.Spacing.small * 2, SidebarPeek(isShown: isPeeking))
      tracking.visibility = NativeValue({ [weak self] in self?.isPeeking ?? false }, { [weak self] in self?.setPeeking($0) })
      titlebar.toggle = { [weak self] in self?.toggle() }
      detail.widthChanged = { [weak self] width in self?.measure(width) }
      if SidebarSlideMode.launchValue != .animated { slide = SidebarSlide(controller, mode: SidebarSlideMode.launchValue) }
      collapse = list.observe(\.isCollapsed, options: [.prior, .old, .new]) { [weak self] _, change in
        let (expanding, hidden) = (change.isPrior && change.oldValue == true, change.newValue)
        MainActor.assumeIsolated {
          guard let self else { return }
          if expanding { self.titlebar.prepareForSidebar(span: self.sidebarSpan) } else if let hidden { self.collapsed(hidden) }
        }
      }
    }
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
    func installToolbarIfNeeded() { if let window = unsafe window, window.styleMask.contains(.titled) { titlebar.install(in: window) } }
    func toggle() {
      guard let item = columns.sidebar else { return }
      if SidebarSlideMode.launchValue == .animated { controller.toggleSidebar(nil) } else { item.isCollapsed.toggle() }
    }
    private func collapsed(_ hidden: Bool) {
      (columns.visibility, columns.stripSpace.isSidebarHidden, tracking.isHidden) = (hidden ? .detailOnly : .all, hidden, !hidden)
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
    func destination(_ selection: NativeValue<SidebarDestination?>) -> NativeValue<SidebarDestination?> { selection }
    func selected(_ destination: SidebarDestination?) {
      switch destination {
      case .newSession, nil: titlebar.title("New Session", subtitle: "")
      case .nestedSession: titlebar.title("Add Nested Agent", subtitle: "")
      default: break
      }
    }
    func showSidebar(_ input: SidebarView, in context: NativeViewContext) {
      sidebar.showSidebar(input, in: context)
      guard isPeeking else { return }
      peek.mountOrUpdate(make: { SidebarPeekSurface(input, in: context) }, update: { ($0 as? SidebarPeekSurface)?.update(input, in: context) })
    }
    func showTabs(_ tabs: TabStripContent?, in context: NativeViewContext) { titlebar.show(tabs, compact: compact, in: context) }
    func detailContext(_ context: NativeViewContext) -> NativeViewContext { context.setting(\.tabsInTitlebar, titlebar.showsStrip).setting(\.layoutWidth, compact ? .compact : measured) }
    func showConversation(_ items: ConversationToolbarItems?) { titlebar.conversation(items) }
    func title(_ title: String, subtitle: String) { titlebar.title(title, subtitle: subtitle) }
    private func measure(_ width: CGFloat) {
      guard width > 0 else { return }
      let (space, span) = (columns.stripSpace, controller.splitView.bounds.width - width)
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
      let (margin, top) = (Theme.Spacing.small, safeAreaInsets.top + Theme.Spacing.small)
      let width = min(AppShellMetrics.sidebarIdealWidth, max(0, rect.width - margin * 2))
      peek.place(in: CGRect(x: isLayoutRightToLeft ? rect.maxX - margin - width : margin, y: top, width: width, height: max(0, rect.height - top - margin)))
    }
  }
  final class BelowTitlebar: NativeSlot {
    var widthChanged: ((CGFloat) -> Void)?
    private var titlebar: NSKeyValueObservation?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      titlebar = unsafe window?.observe(\.contentLayoutRect) { [weak self] _, _ in MainActor.assumeIsolated { self?.needsLayout = true } }
      needsLayout = true
    }
    override func arrange(in rect: CGRect) {
      // Leave one pixel below the toolbar so scroll views don't add its inset again.
      let covered = unsafe window.map { window in
        let height = convert(rect, to: nil).maxY - window.contentLayoutRect.maxY
        return height > 0 ? height + 1 / window.backingScaleFactor : 0
      } ?? 0
      let top = min(rect.height, max(safeAreaInsets.top, covered))
      if let sidebar = content as? SidebarPane {
        sidebar.titlebarInset = top
        sidebar.place(in: rect)
      } else { content?.place(in: CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: rect.height - top)) }
      widthChanged?(rect.width)
    }
  }
  private final class SidebarPeekSurface: NativeLayoutView {
    private let (glass, panel): (ThemeBackdrop, NativeSlot)
    init(_ input: SidebarView, in context: NativeViewContext) {
      (glass, panel) = (ThemeBackdrop(.glass(), in: context, radius: Theme.Radius.large), NativeSlot())
      super.init(frame: .zero)
      addSubviews([glass, panel])
      update(input, in: context)
    }
    func update(_ input: SidebarView, in context: NativeViewContext) { panel.showSidebar(input, in: context.setting(\.isSidebarPeek, true)) }
  }
  @MainActor final class TitlebarControlMeasurement: NSObject {
    private weak var anchor: TitlebarStripAnchorView?
    private var (controls, pending): ([NSView], Bool) = ([], false)
    init(anchor: TitlebarStripAnchorView, window: NSWindow) {
      self.anchor = anchor
      super.init()
      let center = NotificationCenter.default
      if let toolbar = window.toolbar {
        for name in [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification] { center.addObserver(self, selector: #selector(layoutChanged(_:)), name: name, object: toolbar) }
      }
      center.addObserver(self, selector: #selector(layoutChanged(_:)), name: NSWindow.didEndLiveResizeNotification, object: window)
      schedule()
    }
    @objc private func layoutChanged(_ notification: Notification) { schedule() }
    func schedule() {
      guard anchor != nil, !pending else { return }
      pending = true
      MainRunLoop.onMainAfterDisplay { [weak self] in
        guard let self else { return }
        pending = false
        measure()
      }
    }
    private func measure() {
      guard let anchor, let space = anchor.space, let window = unsafe anchor.window, !window.inLiveResize, let items = window.toolbar?.items,
        let stripIndex = items.firstIndex(where: { $0.view.map(anchor.isDescendant(of:)) == true }), let strip = items[stripIndex].view,
        let spacer = items[(stripIndex + 1)...].firstIndex(where: { $0.itemIdentifier == .flexibleSpace })
      else { return }
      let trailing = items[(spacer + 1)...]
      observe(trailing.compactMap(\.view))
      guard let reserved = reservation(beside: trailing, strip: strip, space: space) else {
        if space.measuredRoom != nil { space.measuredRoom = nil }
        return
      }
      if space.measuredRoom?.reserved != reserved || space.measuredRoom?.sidebarHidden != anchor.isSidebarHidden { space.measuredRoom = (reserved, anchor.isSidebarHidden) }
    }
    private func reservation(beside trailing: ArraySlice<NSToolbarItem>, strip: NSView, space: TitlebarStripSpace) -> CGFloat? {
      guard let first = trailing.first, let control = first.view, first.isVisible,
        trailing.count > 1 || space.trailingItems == 0, trailing.allSatisfy({ $0.view != nil }),
        space.detailWidth > 0, unsafe control.window === strip.window
      else { return nil }
      let (stripFrame, firstFrame) = (strip.convert(strip.bounds, to: nil), control.convert(control.bounds, to: nil))
      let distance = strip.userInterfaceLayoutDirection == .rightToLeft ? stripFrame.maxX - firstFrame.maxX : firstFrame.minX - stripFrame.minX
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
      for view in controls { center.removeObserver(self, name: NSView.frameDidChangeNotification, object: view) }
      controls = views
      for view in views { center.addObserver(self, selector: #selector(layoutChanged(_:)), name: NSView.frameDidChangeNotification, object: view) }
    }
  }
  final class TitlebarStripAnchorView: NSView {
    var space: TitlebarStripSpace?
    var isSidebarHidden = false { didSet { if oldValue != isSidebarHidden { settleSidebarWidth() } } }
    private var (room, waitsForSidebarLayout): (TitlebarControlMeasurement?, Bool) = (nil, false)
    private var (contentWidth, lastWidth, itemWidth): (CGFloat?, CGFloat?, NSLayoutConstraint?) = (nil, nil, nil)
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
      center.addObserver(self, selector: #selector(contentResized(_:)), name: NSView.frameDidChangeNotification, object: content)
      room = TitlebarControlMeasurement(anchor: self, window: window)
      sizeItem()
    }
    private func settleSidebarWidth() {
      guard unsafe window != nil, !waitsForSidebarLayout else { return }
      waitsForSidebarLayout = true
      MainRunLoop.onMain { [weak self] in
        guard let self else { return }
        waitsForSidebarLayout = false
        if unsafe window != nil { sizeItem() }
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
    func cancelOffer() { NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(offerAgain), object: nil) }
    @objc private func offerAgain() {
      guard unsafe window == nil, let space, space.offeredWidth != stripWidth, isFoldedOnScreen(self) else { return }
      (space.offeredWidth, space.stripOffer) = (stripWidth, space.stripOffer + 1)
    }
    var isFoldedOnScreen: @MainActor (TitlebarStripAnchorView) -> Bool = { anchor in
      // coverage:off a toolbar folds its strip only in a window on screen; the relaunch flow
      for window in NSApp.windows where window.occlusionState.contains(.visible) {
        guard let toolbar = window.toolbar, toolbar.isVisible else { continue }
        if let item = toolbar.items.first(where: { $0.view.map { anchor.isDescendant(of: $0) } ?? false }) { return !(toolbar.visibleItems ?? []).contains(item) }
      }
      // coverage:on
      return false
    }
    private var stripWidth: CGFloat? { space?.stripWidth(sidebarHidden: isSidebarHidden) }
    func narrow(to width: CGFloat) { if let itemWidth, itemWidth.isActive, width < itemWidth.constant { itemWidth.constant = width } }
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
        if waitsForSidebarLayout, width > itemWidth.constant, unsafe window?.inLiveResize == false { return }
        if itemWidth.constant != width { itemWidth.constant = width }
        return
      }
      guard let item = unsafe window?.toolbar?.items.compactMap(\.view).first(where: { isDescendant(of: $0) }) else { return }
      let constraint = item.widthAnchor.constraint(equalToConstant: width)
      (constraint.priority, constraint.isActive, itemWidth) = (Self.itemWidthPriority, true, constraint)
    }
  }
#endif
