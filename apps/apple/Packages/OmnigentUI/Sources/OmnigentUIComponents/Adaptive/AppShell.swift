public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
