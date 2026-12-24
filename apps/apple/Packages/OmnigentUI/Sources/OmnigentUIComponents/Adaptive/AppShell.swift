import CoreGraphics
public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

#if os(iOS)
  typealias WindowSizeClass = UIUserInterfaceSizeClass
#else
  nonisolated enum WindowSizeClass { case compact, regular }
#endif

extension LayoutWidth {
  /// Points past the threshold a compact layout must grow before it is regular again: the
  /// compact layout can be a little narrower (a scroll bar, a column's minimum), and without
  /// the slack the class would flip on every layout pass at the threshold.
  nonisolated static let regularSlack: CGFloat = 24

  /// The class of a container `width` points wide, after `previous`.
  nonisolated static func measuring(_ width: CGFloat, compactBelow: CGFloat, previous: Self) -> Self
  {
    let threshold = previous == .compact ? compactBelow + regularSlack : compactBelow
    return width < threshold ? .compact : .regular
  }
}

nonisolated enum ShortWindowLayout {
  /// The horizontal size class to lay out by: compact whenever the window is short.
  static func horizontalClass(
    horizontal: WindowSizeClass?, vertical: WindowSizeClass?
  ) -> WindowSizeClass? {
    vertical == .compact ? .compact : horizontal
  }
}

typealias UnmeasuredMinimum = MinimumSizeLayout

extension UnmeasuredMinimum {
  /// With the narrowest sidebar and inspector this column still fits the smallest window.
  nonisolated static let column = CGSize(width: 240, height: 200)
}

extension NativeViewContext {
  /// Reports how many trailing controls the active pane needs beside its tabs.
  public var titlebarTrailingItems: (@MainActor (Int?) -> Void)? {
    get { self[TrailingItemsKey.self] }
    set { self[TrailingItemsKey.self] = newValue }
  }

  private enum TrailingItemsKey: NativeContextKey {
    static let defaultValue: (@MainActor (Int?) -> Void)? = nil
  }
}

nonisolated enum SidebarVisibility: Equatable { case automatic, detailOnly, doubleColumn, all }

/// Shows or hides a window's sidebar from outside ``AppShell`` (the palette's Toggle Sidebar and
/// its Option-Command-[ alias), where iPad has no responder-chain action for it. The shell fills
/// in ``toggle`` on each update. Keep one per window.
@MainActor
public final class SidebarToggle {
  var toggle: (@MainActor () -> Void)?

  /// Creates an empty toggle.
  public init() {}

  /// Shows the sidebar when hidden, and hides it otherwise.
  public func callAsFunction() { toggle?() }

  /// The visibility after a toggle: a hidden sidebar shows, a shown one hides.
  /// - Parameter visibility: The current visibility.
  /// - Returns: The new visibility.
  nonisolated static func toggled(_ visibility: SidebarVisibility)
    -> SidebarVisibility
  {
    visibility == .detailOnly ? .all : .detailOnly
  }
}

extension NativeViewContext {
  /// The window's sidebar toggle, for ``AppShell`` to drive; `nil` where nothing toggles it.
  public var sidebarToggle: SidebarToggle? {
    get { self[SidebarToggleOption.self] }
    set { self[SidebarToggleOption.self] = newValue }
  }

  private enum SidebarToggleOption: NativeContextKey {
    static let defaultValue: SidebarToggle? = nil
  }
}

/// A restored window keeps its own sidebar. Fresh windows inherit the last choice on this Mac.
@MainActor
public final class WindowSidebarVisibility {
  private static let key = "omnigent:workspace-sidebar-hidden"
  private let defaults: UserDefaults
  /// Whether this window opens with only its detail column visible.
  public private(set) var isHidden: Bool
  /// Tells the owning window to refresh its restoration data after a user change.
  public var didChange: (() -> Void)?

  /// Loads the most recent sidebar choice from the workspace preferences.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    isHidden = defaults.bool(forKey: Self.key)
  }

  /// Reads window restoration data without changing the default for new windows.
  public func restore(isHidden: Bool) {
    self.isHidden = isHidden
  }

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
  /// The desktop workspace's sidebar choice across content and window restoration.
  public var windowSidebarVisibility: WindowSidebarVisibility? {
    get { self[WindowSidebarVisibilityOption.self] }
    set { self[WindowSidebarVisibilityOption.self] = newValue }
  }

  private enum WindowSidebarVisibilityOption: NativeContextKey {
    static let defaultValue: WindowSidebarVisibility? = nil
  }
}

/// How the sidebar starts, for UI tests and screenshots: `-OmnigentSidebar collapsed` or
/// `-OmnigentSidebar peek` (collapsed, peeking until the pointer moves over the window).
enum SidebarLaunchState: String {
  case collapsed
  case peek

  static let defaultsKey = "OmnigentSidebar"
  static let current = read(.standard)

  /// How the launch arguments in `defaults` ask the sidebar to start.
  static func read(_ defaults: UserDefaults) -> Self? {
    defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:))
  }
}

// The parts of the shell that read what the window shows, each in a body of its own: the
// selection and the tabs then render the part that shows them, and not the shell.

/// The shell's column sizes.
enum AppShellMetrics {
  static let sidebarMinWidth: CGFloat = 220
  static let sidebarIdealWidth: CGFloat = 248
  static let sidebarMaxWidth: CGFloat = 320
}

/// The window's tabs, for the views that show them to read.
public struct ShellTabs {
  let isShown: () -> Bool
  let content: () -> TabStripContent

  /// Creates the tabs.
  /// - Parameters:
  ///   - isShown: Whether the window shows tabs now; a page without a session has none.
  ///   - content: The tabs and their actions, read by the strip and its controls.
  public init(isShown: @escaping () -> Bool, content: @escaping () -> TabStripContent) {
    self.isShown = isShown
    self.content = content
  }
}

/// Where the shell keeps the sidebar's visibility, for the split view's binding to read and
/// write. It is not observed: the shell's body renders for a change only when the split view
/// has yet to show it, and the views that show the visibility read
/// ``TitlebarStripSpace/isSidebarHidden``.
@MainActor
final class ShellColumns {
  var visibility: SidebarVisibility {
    didSet { saved?.remember(visibility) }
  }
  private let saved: WindowSidebarVisibility?
  let stripSpace: TitlebarStripSpace
  #if os(macOS)
    /// The split view's sidebar, once the shell is in a window (``SidebarSlideAnchor``).
    weak var sidebar: NSSplitViewItem?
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

  #if os(macOS)
    /// Applies a toolbar request to this window's one-step sidebar, just as its View menu does.
    func applySidebarRequest(_ visibility: SidebarVisibility, in window: NSWindow?)
      -> Bool
    {
      guard let window, window.isVisible, !window.inLiveResize,
        visibility == .all || visibility == .detailOnly,
        let sidebar, sidebar.canCollapse, SidebarSlide.collapsesAtOnce(sidebar),
        !splitViewShows(visibility),
        let controller = sidebar.viewController.parent as? NSSplitViewController
      else { return false }
      controller.toggleSidebar(nil)
      return splitViewShows(visibility)
    }

    /// A requested change or a concurrent resize must settle safely on both sides of the write.
    func needsLayoutAroundToggle(
      to visibility: SidebarVisibility, holdsAnimations: Bool, liveResize: Bool
    ) -> Bool {
      liveResize || !holdsAnimations || !splitViewShows(visibility)
    }
  #endif

  /// The split view can finish a collapse before its owner receives the new visibility.
  func splitViewShows(_ visibility: SidebarVisibility) -> Bool {
    #if os(macOS)
      guard let sidebar else { return false }
      return sidebar.isCollapsed == (visibility == .detailOnly)
    #else
      return false
    #endif
  }
}

extension NativeViewContext {
  var hasDeviceHinge: Bool { hingePosture != .unavailable }
}

@MainActor
@Observable
final class TitlebarStripSpace {
  /// The detail column's width.
  var detailWidth: CGFloat = 0
  /// Whether the sidebar is hidden, which the strip and the sidebar's peek read.
  var isSidebarHidden: Bool
  /// The button widths the shown screen's trailing toolbar items take, if it reports them.
  var trailingItems: Int?
  /// Minimum space for the mounted controls before AppKit lays out their groups.
  var controlWidth: CGFloat = 0
  #if os(macOS)
    /// The part of the detail width outside the strip after AppKit placed the toolbar.
    var measuredRoom: (reserved: CGFloat, sidebarHidden: Bool)?
  #endif

  /// Uses the estimate until the toolbar has laid out its controls in this sidebar state.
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

  /// Counts the times the strip was offered to the toolbar again, as a new item, after the
  /// toolbar left it out. Only the titlebar's items read it.
  var stripOffer = 0
  /// The strip width the last offer was made at, until the toolbar takes the strip.
  @ObservationIgnored var offeredWidth: CGFloat?

  init(isSidebarHidden: Bool = false) {
    self.isSidebarHidden = isSidebarHidden
  }
}

/// Room around the tab strip in the titlebar row.
enum TitlebarMetrics {
  #if os(macOS)
    /// Traffic lights and the sidebar toggle, when the sidebar is hidden.
    static let collapsedLeading: CGFloat = 150
    /// The trailing cluster (viewers, Info, the session menu, the right-panel toggle) and the
    /// toolbar's own margins.
    static let trailingReserve: CGFloat = 236
  #else
    static let collapsedLeading: CGFloat = 64
    /// The navigation bar's trailing group needs more room than the Mac toolbar's.
    static let trailingReserve: CGFloat = 300
  #endif
  /// The strip never gets narrower than this; the toolbar then moves trailing items to its
  /// overflow menu.
  static let minimumStrip: CGFloat = 220
  /// New Tab and the overview menu, beside the trailing items.
  static let newTabControls: CGFloat = 64

  /// Toolbar items take their ideal width, so the strip is given the detail column's width less
  /// what sits around it: the traffic lights and sidebar toggle when the sidebar is hidden, and
  /// the screen's trailing items (as many as it reports, else room for all of them).
  /// - Parameters:
  ///   - detailWidth: The detail column's width.
  ///   - isSidebarHidden: The sidebar is hidden.
  ///   - trailingItems: The screen's trailing button widths, if it reports them.
  ///   - controlWidth: The mounted controls including the toolbar margins.
  /// - Returns: The strip's width.
  static func stripWidth(
    detailWidth: CGFloat, isSidebarHidden: Bool, trailingItems: Int?, controlWidth: CGFloat = 0
  ) -> CGFloat {
    let leading = isSidebarHidden ? collapsedLeading : 0
    let trailing = trailingItems.map { trailingWidth(items: $0) } ?? trailingReserve
    let width = detailWidth - leading - max(trailing + newTabControls, controlWidth)
    return max(minimumStrip, width.rounded(.down))
  }

  /// Room for `items` trailing toolbar buttons and the toolbar's margins.
  /// - Parameter items: Button widths (a viewer stack counts as two).
  /// - Returns: The width to keep clear of the strip.
  static func trailingWidth(items: Int) -> CGFloat {
    #if os(macOS)
      32 + 36 * CGFloat(items)
    #else
      trailingReserve
    #endif
  }
}

/// How many button widths the detail's trailing toolbar items take, so the titlebar's tab strip
/// reaches them instead of stopping short. `nil` when the detail does not say.
enum TitlebarTrailingItems {
  static let defaultValue: Int? = nil

  static func reduce(value: inout Int?, nextValue: () -> Int?) {
    value = nextValue() ?? value
  }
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
    self.detail = detail
    self.updateDetail = updateDetail
  }

  /// Creates a shell whose detail maintains its own mounted pages when selection changes.
  public init(
    sidebar: @escaping () -> SidebarViewState, selection: NativeValue<SidebarDestination?>,
    searchText: @escaping () -> NativeValue<String>, actions: SidebarActions,
    tabs: ShellTabs? = nil, sidebarVisibility: WindowSidebarVisibility? = nil,
    updateDetail: ((NativeView, NativeViewContext) -> Void)? = nil,
    detail: @escaping (NativeViewContext) -> NativeView
  ) {
    self.sidebar = sidebar
    self.selection = selection
    self.searchText = searchText
    self.actions = actions
    self.tabs = tabs
    visibility = sidebarVisibility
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
  private let sidebar = NativeObservation()
  private let selection = NativeObservation()
  private let strip = NativeObservation()
  private let overview = SessionOverviewSpace()
  private let drag = TabDragTracker()
  private let toggle = SidebarToggle()
  private var input: AppShell?
  private var context = NativeViewContext()
  private var activeCommands: NativeViewContext?
  private var currentTabs: TabStripContent?
  private var initialStrip = false
  private var currentSidebar: SidebarViewState?
  private var previousDestination: SidebarDestination?

  init(columns: ShellColumns) {
    panes = WorkspaceColumns(columns: columns)
    super.init(frame: .zero)
    #if os(iOS)
      panes.page.insertSubview(canvas, at: 0)
      canvas.frame = panes.page.bounds
    #else
      panes.detail.addSubview(canvas)
      canvas.frame = panes.detail.bounds
    #endif
    addSubview(panes)
    #if os(iOS)
      keyboardLayoutGuide.usesBottomSafeArea = false
      panes.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        panes.leadingAnchor.constraint(equalTo: leadingAnchor),
        panes.trailingAnchor.constraint(equalTo: trailingAnchor),
        panes.topAnchor.constraint(equalTo: topAnchor),
        panes.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
      ])
    #endif
    panes.onLayoutChange = { [weak self] in self?.refreshLayout() }
    #if os(macOS)
      panes.onPeekChange = { [weak self] in self?.showSidebar() }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ shell: AppShell, in context: NativeViewContext) {
    #if DEBUG
      FrameMonitor.count("shell")
      RenderTally.count("shell")
    #endif
    input = shell
    self.context = context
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
    #if os(macOS)
      panes.installToolbarIfNeeded()
    #endif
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
    var sidebar = SidebarView(
      state: state, selection: panes.destination(input.selection),
      searchText: input.searchText(), actions: input.actions)
    #if os(iOS)
      if context.hasDeviceHinge {
        sidebar = sidebar.phoneNavigation(panes.section) { [weak panes] in panes?.closeSidebar() }
      }
    #endif
    panes.showSidebar(sidebar, in: context)
  }

  override func arrange(in rect: CGRect) {
    if overview.isWide != (rect.width >= 1280) { overview.isWide = rect.width >= 1280 }
    #if os(macOS)
      panes.place(in: rect)
    #endif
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

extension NativeViewContext {
  /// Opens the session chooser on pages without a tab strip.
  public var sessionlessNewTab: (@MainActor (NativeViewContext) -> NativeView)? {
    get { self[NewTabButton.self] }
    set { self[NewTabButton.self] = newValue }
  }

  private enum NewTabButton: NativeContextKey {
    static let defaultValue: (@MainActor (NativeViewContext) -> NativeView)? = nil
  }
}
