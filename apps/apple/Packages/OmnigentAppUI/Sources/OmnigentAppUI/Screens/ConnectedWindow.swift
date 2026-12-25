import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
final class ConnectedWindow: NativeLayoutView {
  let session: ServerSession
  private var input: ConnectedServerView
  private let copy: CopyConfirmationHost
  private let workspace: NativeView
  private let palette: PaletteAdapter
  private let effects = WindowTabEffects()
  private let sidebar = ConnectedSidebarEffects()
  private let recent: RecentSessionsSwitching
  private let gadgets: GadgetsPresentation
  private let optionsWatch = NativeObservation()
  private var optionsTask: Task<Void, Never>?
  private let defaults = SettingsDefaultsMonitor()
  private let account = NativeObservation()
  private let offers = NativeObservation()
  private let edits = NativeObservation()
  private let forms = NativeObservation()
  private let fork = PageAdapterSheet()
  private var attached = false
  private var showingError = false
  private struct OptionsLoad: Equatable {
    let sessionID: String?
    let accountID: String?
    let reconnections: Int
  }
  init(_ window: ConnectedServerView, in context: NativeViewContext) {
    (input, session, recent) = (window, window.session, window.recentSessionsSwitching)
    gadgets = GadgetsPresentation(connection: window.connection)
    palette = PaletteAdapter(
      session: session, selection: window.selectionBinding,
      sessionMatches: window.sidebar.paletteMatches)
    copy = CopyConfirmationHost(in: context)
    let requests = window.session.forkRequests
    workspace = copy.transientBanner(
      requests.currentBanner, in: context, duration: .seconds(10), dismissible: true
    ) { [session] banner in requests.open(banner, using: { session.tabs.showChat($0) }) }
    super.init(frame: .zero)
    addSubview(workspace)
    addSubview(effects.anchor)
    attachmentDidChange = { [weak self] in self?.mounted($0) }
    apply(window, in: context)
  }
  isolated deinit { optionsTask?.cancel() }
  override func arrange(in rect: CGRect) {
    workspace.place(in: rect)
    recent.arrange(in: rect)
  }
  func apply(_ window: ConnectedServerView, in context: NativeViewContext) {
    var next = window
    (next.sidebar, next.sidebarMemo, next.failure, next.tabEffects, next.context) = (
      input.sidebar, input.sidebarMemo, input.failure, effects, context
    )
    next.context.presentationAnchor = self
    input = next
    defaults.watch(context.settingsDefaults) { [weak self] in self?.readSettings() }
    readSettings()
    if attached { refresh() }
  }
  private func readSettings() {
    session.tabs.setTilingEnabled(
      input.context.settingsDefaults.bool(forKey: InterfacePreferences.tabTilingKey))
  }
  private func mounted(_ visible: Bool) {
    guard visible != attached else { return }
    attached = visible
    if visible {
      account.bind { [session] in
        session.connection.connectedServer?.accountId
      } update: { [session] _ in
        session.designOutbox.restoreSaved()
      }
      optionsWatch.bind { [session] in
        OptionsLoad(
          sessionID: session.tabs.currentSessionID,
          accountID: session.connection.connectedServer?.accountId,
          reconnections: session.connection.health.reconnections)
      } update: { [weak self, session] load in
        self?.optionsTask?.cancel()
        self?.optionsTask = Task { await session.loadRemoteBrowserProfiles(load.sessionID) }
      }
      refresh()
    } else {
      optionsTask?.cancel()
      optionsTask = nil
      for observation in [optionsWatch, account, offers, forms, edits] { observation.cancel() }
      fork.dismiss()
      recent.stop()
      sidebar.stop()
      gadgets.stop()
      effects.stop()
    }
  }
  private func refresh() {
    let (window, connection) = (input, input.connection)
    offers.start { [weak self] in
      var context = window.context
      (context.tabStatusDetails, context.transcriptFocus) = (
        TabAdapter.statusDetails(window.session), window.session.transcriptFocus
      )
      let offered = connection.pages?.offered
      context.offersSessionOverview = offered?.sessionOverview == true
      let gridAccount = offered?.sessionGrids == true ? connection.connectedServer?.accountId : nil
      self?.gadgets.update(in: &context)
      return (
        context, gridAccount, window.savedViewAccount.map(window.sidebar.savedViews.views) ?? []
      )
    } deliver: { [weak self] context, gridAccount, views in
      guard let self else { return }
      if AppPlatform.isMac { session.tabs.useGrids(account: gridAccount) }
      palette.savedViews = views
      copy.update(context)
      bind(window, in: copy.context)
    }
  }
  private func bind(_ window: ConnectedServerView, in values: NativeViewContext) {
    #if DEBUG
      FrameMonitor.count("window")
    #endif
    let tabs = window.windowTabs
    var context = values
    context.sessionlessNewTab = { [weak effects] local in
      effects?.newTabButton(in: local) ?? NativeView()
    }
    effects.update(
      tabs: tabs, selection: window.selectionBinding, focused: window.isWindowFocused,
      context: &context,
      actions: .init(
        restored: window.restore, report: window.report, rename: window.renameSessionOfTab))
    recent.update(&context, window: window)
    (palette.savedViewActions, palette.windowTabs) = (window.savedViewActions, tabs)
    palette.update(&context)
    context.sessionPaletteActions(
      state: { window.sidebarState }, actions: window.sidebarActions, row: window.paletteRow)
    var current = window
    current.context = context
    sidebar.update(current)
    if let view = copy.content {
      current.shell.update(view, in: context)
    } else {
      copy.content = current.shell.makeView(in: context)
    }
    forms.observe { [weak self] in
      let form = window.sidebar.fork
      if let state = form.viewState {
        self?.fork.show(
          ForkSheet(state: state, actions: window.sidebarForkActions), id: ObjectIdentifier(form),
          layout: (state.title, ForkSheet.preferredSize), in: context, onDismiss: { form.cancel() })
      } else {
        self?.fork.dismiss()
      }
    }
    edits.observe { [weak self] in self?.presentError(in: context) }
  }
  private func presentError(in context: NativeViewContext) {
    let list = session.connection.sessionList
    guard let message = list.editError?.message, !showingError else { return }
    let retry = list.editRetry
    let finish: @MainActor () -> Void = { [weak self] in
      self?.showingError = false
      if list.editError?.message == message {
        list.dismissEditError()
      } else {
        self?.presentError(in: context)
      }
    }
    showingError = context.confirm(
      retry?.title ?? "Could Not Update the Session", message: message,
      accept: retry == nil ? nil : "Retry", cancel: "OK", onCancel: finish
    ) {
      finish()
      retry?.run()
    }
  }
}
extension NewTabPage: PageContent {}
struct WaitingPage: PageContent {
  var title: String
  var identifier: String?
  func makeView(in context: NativeViewContext) -> NativeView {
    let view = LoadingCaptionView(title: title)
    view.identify(identifier)
    return view
  }
  func update(_ view: NativeView, in context: NativeViewContext) {}
}
struct UnavailablePage: PageContent {
  let title: String
  let symbol: String
  let message: String
  var showSessions: (@MainActor () -> Void)?
  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: 8, insets: .init(16), alignment: .center)
    stack.appendSpace()
    stack.append(contentCaption(title, symbol: symbol, in: context))
    stack.append(context.formDetail(message))
    if let showSessions {
      stack.append(ContentAction("Show Sessions", in: context, action: showSessions))
    }
    stack.appendSpace()
    return stack
  }
  func update(_ view: NativeView, in context: NativeViewContext) {}
}
final class WindowPage: NativeSlot {
  private let body = NativeSlot(content: nil)
  private let banner = NativeSlot(content: nil)
  private let changes = NativeObservation()
  private let notices = NativeObservation()
  private var screen: (any PageContent)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    let column = NativeStack(views: [banner])
    column.append(body, share: 1)
    content = column
  }
  func apply(
    in context: NativeViewContext, notice: @escaping @MainActor () -> NativeView? = { nil },
    page: @escaping @MainActor () -> any PageContent
  ) {
    if context.isTabContentHidden {
      changes.cancel()
      notices.cancel()
      if let view = body.content { screen?.update(view, in: context) }
      return
    }
    notices.observe { [weak self] in self?.banner.content = notice() }
    changes.start(page) { [weak self] next in
      guard let self else { return }
      if let screen, type(of: screen) == type(of: next), let view = body.content {
        next.update(view, in: context)
      } else {
        body.content = next.makeView(in: context)
      }
      screen = next
    }
  }
}
@MainActor final class RecentSessionsSwitching {
  let connection: ConnectionStore
  let active: @MainActor () -> String?
  let visited: @MainActor () -> [String]
  let sidebarOrder: @MainActor () -> [String]
  let open: @MainActor (String) -> Void
  fileprivate struct PendingSwitch {
    let first: Int
    var additional = 0
    var released = false
  }
  fileprivate var pending: PendingSwitch?
  fileprivate var direction = 1
  fileprivate var holding = true
  fileprivate var state: RecentSessionsSwitcherState?
  fileprivate let platform = RecentSessionsPlatform()
  init(
    connection: ConnectionStore, active: @escaping @MainActor () -> String?,
    visited: @escaping @MainActor () -> [String], sidebarOrder: @escaping @MainActor () -> [String],
    open: @escaping @MainActor (String) -> Void
  ) {
    (self.connection, self.active, self.visited, self.sidebarOrder, self.open) = (
      connection, active, visited, sidebarOrder, open
    )
  }
  @MainActor static func rows(_ list: SessionListStore, visited: [String], sidebar: [String])
    -> [RecentSessionRow]
  {
    var seen: Set<String> = []
    return (visited + sidebar).compactMap { id in
      guard seen.insert(id).inserted, let row = list.session(id), !row.isArchived else {
        return nil
      }
      return RecentSessionRow(
        id: id, title: row.title, agent: row.agentName.isEmpty ? "Other" : row.agentName)
    }
  }
}
#if os(macOS)
  @MainActor private final class RecentSessionsPlatform {
    let monitor = SwitcherKeyMonitor()
    let keys = SidebarSessionKeyView()
    var context = NativeViewContext()
    let visits = NativeObservation()
    let availability = NativeObservation()
    var account: String?
    var lastVisit: String?
    var overlay: NSView?
  }
  extension RecentSessionsSwitching {
    private var isQuickPickEnabled: Bool { connection.pages?.quickPickEnabled == true }
    func update(_ context: inout NativeViewContext, window: ConnectedServerView) {
      platform.context = context
      platform.keys.numbered = SidebarSessionShortcuts(open: window.openNumberedSession)
      platform.keys.step = { [weak self] offset in
        guard let self, isQuickPickEnabled else { return false }
        begin(offset, holding: true)
        return true
      }
      platform.keys.resign = { [weak self] in self?.cancel() }
      if let anchor = context.presentationAnchor, platform.keys.parentView !== anchor {
        anchor.addSubview(platform.keys)
      }
      var actions = RecentSessionsAction { [weak self] in self?.begin($0, holding: true) }
      actions.choose = { [weak self] in self?.begin(1, holding: false) }
      actions.canChoose = { [weak self] in
        self?.sessionRows().contains { $0.id != self?.active() } == true
      }
      actions.canStepSidebar = { [weak self, active, sidebarOrder] in
        self?.isQuickPickEnabled == true
          && SidebarNavigationOrder.step(from: active(), by: 1, in: sidebarOrder()) != nil
      }
      actions.stepSidebar = { [active, sidebarOrder, open] offset in
        if let id = SidebarNavigationOrder.step(from: active(), by: offset, in: sidebarOrder()) {
          open(id)
        }
      }
      (context.paletteRecentSessions, context.recentSessions) = (actions, actions)
      platform.visits.observe { [weak self] in
        guard let self else { return }
        let account = connection.connectedServer?.accountId
        if platform.account != account {
          (platform.account, platform.lastVisit) = (account, nil)
          cancel()
        }
        let current = active()
        guard current != platform.lastVisit else { return }
        platform.lastVisit = current
        RecentSessionVisits.record(
          current, account: account, defaults: platform.context.settingsDefaults)
      }
      refreshOverlay()
    }
    func arrange(in rect: CGRect) {
      guard let overlay = platform.overlay else { return }
      let width = max(0, min(480, rect.width - 48))
      let top = pending != nil ? rect.minY + 16 : rect.minY + rect.height / 4
      let height = pending != nil ? 54 : overlay.contentSizeThatFits(width: width).height
      overlay.place(
        in: CGRect(
          x: rect.midX - width / 2, y: top, width: width,
          height: min(max(0, rect.maxY - top), height)))
    }
    func stop() {
      platform.visits.cancel()
      platform.keys.numbered = nil
      platform.keys.removeFromSuperview()
      cancel()
    }
    private func begin(_ offset: Int, holding: Bool) {
      let starting = state == nil && pending == nil
      if starting { self.holding = holding }
      step(offset)
      guard starting, state != nil || pending != nil else { return }
      platform.monitor.start { [weak self] in self?.handle($0) ?? false }
      platform.availability.observe { [weak self] in
        guard let self else { return }
        _ = connection.sessionList.placementRevision
        if pending != nil { resumePending() } else { reconcile() }
        refreshOverlay()
      }
      if holding && !NSEvent.modifierFlags.contains(.control) { commit() }
    }
    private func refreshOverlay() {
      guard let anchor = platform.context.presentationAnchor else { return }
      if let state {
        let panel = RecentSessionsSwitcherView(
          state: state,
          select: { [weak self] index in
            guard let self, self.state?.selected != index else { return }
            self.state?.selected = index
            refreshOverlay()
          }, commit: { [weak self] in self?.commit() })
        if let overlay = platform.overlay, !(overlay is LoadingCaptionView) {
          panel.update(overlay, in: platform.context)
        } else {
          platform.overlay?.removeFromSuperview()
          platform.overlay = panel.makeView(in: platform.context)
        }
      } else if pending != nil {
        if platform.overlay == nil {
          let loading = LoadingCaptionView(title: String(localized: "Loading sessions…"))
          loading.setSurface(background: .windowBackground, cornerRadius: 10, continuous: false)
          platform.overlay = loading
        }
      } else {
        cancel()
        return
      }
      if let overlay = platform.overlay, overlay.parentView !== anchor {
        anchor.addSubview(overlay)
      }
      arrange(in: anchor.bounds)
    }
    private func sessionRows() -> [RecentSessionRow] {
      let list = connection.sessionList
      if isQuickPickEnabled {
        let history = RecentSessionVisits.read(
          account: connection.connectedServer?.accountId,
          defaults: platform.context.settingsDefaults)
        return Self.rows(list, visited: history + visited(), sidebar: sidebarOrder())
      }
      let active = list.sessionsByID.values.filter { !$0.isArchived }.sorted {
        $0.updatedAt > $1.updatedAt
      }
      return Self.rows(
        list, visited: [], sidebar: active.prefix(RecentSessionsSwitcherState.limit).map(\.id))
    }
    private func step(_ offset: Int) {
      if pending != nil {
        pending?.additional += offset
        return
      }
      let list = connection.sessionList
      if isQuickPickEnabled, !list.isLoaded, list.lastError == nil, list.sessionsByID.isEmpty {
        pending = PendingSwitch(first: offset)
        return
      }
      if state == nil {
        direction = offset
        state = RecentSessionsSwitcherState(rows: sessionRows(), active: active(), offset: offset)
      } else {
        state?.step(by: offset)
        refreshOverlay()
      }
    }
    private func cancel() {
      (state, pending) = (nil, nil)
      platform.monitor.stop()
      platform.availability.cancel()
      platform.overlay?.removeFromSuperview()
      platform.overlay = nil
    }
    private func resumePending() {
      guard let pending, connection.sessionList.isLoaded || connection.sessionList.lastError != nil
      else { return }
      self.pending = nil
      step(pending.first)
      state?.step(by: pending.additional)
      if pending.released { commit() }
    }
    private func reconcile() {
      guard var switcher = state else { return }
      let list = connection.sessionList
      switcher.keepAvailable(direction: direction) { list.session($0)?.isArchived == false }
      state = switcher.rows.isEmpty ? nil : switcher
    }
    private func commit() {
      if pending != nil {
        pending?.released = true
        return
      }
      reconcile()
      let target = state?.selectedID
      cancel()
      if let target, target != active() { open(target) }
    }
    private func handle(_ event: NSEvent) -> Bool {
      if event.type == .flagsChanged {
        if holding && !event.modifierFlags.contains(.control) { commit() }
        return false
      }
      switch event.keyCode {
      case 30, 33:
        guard isQuickPickEnabled,
          event.modifierFlags.intersection([.command, .shift, .option, .control]) == .control
        else { return false }
        step(event.keyCode == 30 ? 1 : -1)
      case 48: step(event.modifierFlags.contains(.shift) ? -1 : 1)
      case 125: step(1)
      case 126: step(-1)
      case 36, 76: commit()
      case 53: cancel()
      default: return false
      }
      return true
    }
  }
  @MainActor final class SwitcherKeyMonitor {
    private var token: Any?
    isolated deinit { stop() }
    func start(_ handle: @escaping @MainActor (NSEvent) -> Bool) {
      stop()
      token = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
        MainActor.assumeIsolated { handle(event) } ? nil : event
      }
    }
    func stop() {
      if let token { NSEvent.removeMonitor(token) }
      token = nil
    }
  }
#else
  @MainActor private struct RecentSessionsPlatform {}
  extension RecentSessionsSwitching {
    func update(_ context: inout NativeViewContext, window: ConnectedServerView) {}
    func arrange(in rect: CGRect) {}
    func stop() {}
  }
#endif
@MainActor enum RecentSessionVisits {
  static func read(account: String?, defaults: UserDefaults = .standard) -> [String] {
    account.flatMap { defaults.stringArray(forKey: "sessionVisits." + $0) } ?? []
  }
  static func record(_ id: String?, account: String?, defaults: UserDefaults = .standard) {
    guard let id, let account else { return }
    let previous = read(account: account, defaults: defaults)
    guard previous.first != id else { return }
    let updated =
      [id] + previous.filter { $0 != id }.prefix(RecentSessionsSwitcherState.historyLimit - 1)
    defaults.set(Array(updated), forKey: "sessionVisits." + account)
  }
}
private struct PaneHeaderState: Equatable {
  let id: String
  let number: Int
  let title: String
  let symbol: String
  let focused: Bool
  let canClose: Bool
  var closeLabel: String {
    canClose ? String(localized: "Close \(title)") : String(localized: "Close pane \(number)")
  }
}
private enum PaneHeaderAction: Int {
  case splitRight, splitDown, hide, close
  var title: String {
    switch self {
    case .splitRight: String(localized: "Split Right")
    case .splitDown: String(localized: "Split Down")
    case .hide: String(localized: "Hide Pane")
    case .close: String(localized: "Close Pane")
    }
  }
  var symbol: String {
    switch self {
    case .splitRight: "rectangle.split.2x1"
    case .splitDown: "rectangle.split.1x2"
    case .hide: "minus.square"
    case .close: "xmark"
    }
  }
}
@MainActor private struct PaneHeaderControls {
  let state: PaneHeaderState
  let store: TabStore
  let resolve: (AppTab, SideChatNumbers?) -> TabItemState
  func perform(_ action: PaneHeaderAction) {
    switch action {
    case .splitRight: store.splitPane(state.id, axis: .columns)
    case .splitDown: store.splitPane(state.id, axis: .rows)
    case .hide: store.hidePane(state.id)
    case .close: store.requestClosePane(state.id)
    }
  }
}
struct WorkspacePane: PageContent {
  let tab: AppTab
  let store: TabStore?
  let session: ServerSession
  let browser: (any BrowserTabHosting)?
  var updateContent: @MainActor (NativeView, NativeViewContext) -> Void = { _, _ in }
  let content: @MainActor (NativeViewContext) -> NativeView
  func makeView(in context: NativeViewContext) -> NativeView { PaneSurface(self, in: context) }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PaneSurface)?.apply(self, in: context)
  }
  fileprivate func header() -> PaneHeaderControls? {
    guard let store, let number = store.splitLayout?.paneNumbers[tab.id] else { return nil }
    let numbers: SideChatNumbers? =
      if case .sideChatSession = tab.content { SideChatNumbers(store.tabs) } else { nil }
    let item = TabAdapter.item(tab, session: session, browser: browser, sideChats: numbers)
    let state = PaneHeaderState(
      id: tab.id, number: number, title: item.displayTitle, symbol: item.kind.systemImage,
      focused: store.selectedID == tab.id, canClose: store.canClose(tab.id))
    return PaneHeaderControls(state: state, store: store) { [session, browser] candidate, numbers in
      TabAdapter.item(candidate, session: session, browser: browser, sideChats: numbers)
    }
  }
}
private final class PaneSurface: NativeLayoutView {
  private let observation = NativeObservation()
  fileprivate var pane: WorkspacePane
  fileprivate var context: NativeViewContext
  fileprivate var body: NativeView
  private var header: PaneHeaderBar?
  init(_ pane: WorkspacePane, in context: NativeViewContext) {
    (self.pane, self.context) = (pane, context)
    body = pane.content(context).countsRenders("tab")
    super.init(frame: .zero)
    addSubview(body)
    installPlatformObservers()
    registerPreview()
    attachmentDidChange = { [weak self] attached in
      if attached { self?.refreshHeader() } else { self?.observation.cancel() }
    }
    refreshHeader()
  }
  func apply(_ next: WorkspacePane, in context: NativeViewContext) {
    let replace =
      next.tab.id != pane.tab.id || next.tab.content != pane.tab.content
      || next.session !== pane.session
    (pane, self.context) = (next, context)
    if replace {
      body.removeFromSuperview()
      body = next.content(context).countsRenders("tab")
      addSubview(body)
      requestLayout()
    } else {
      next.updateContent(body, context)
    }
    registerPreview()
    refreshHeader()
  }
  fileprivate func refreshHeader() {
    guard !context.isTabContentHidden else {
      observation.cancel()
      return
    }
    observation.observe { [weak self] in
      guard let self else { return }
      guard !isCompactHorizontal, let model = pane.header() else {
        header?.removeFromSuperview()
        header = nil
        requestLayout()
        return
      }
      if let header {
        header.show(model, mirrored: context.isRightToLeft, enabled: context.isEnabled)
      } else {
        let header = PaneHeaderBar(frame: .zero)
        header.show(model, mirrored: context.isRightToLeft, enabled: context.isEnabled)
        self.header = header
        addSubview(header)
      }
      requestLayout()
    }
  }
  override func arrange(in rect: CGRect) {
    let height = header == nil ? 0 : min(rect.height, headerExtent)
    header?.place(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height))
    body.place(
      in: CGRect(
        x: rect.minX, y: rect.minY + height, width: rect.width, height: rect.height - height))
  }
}
private final class PaneHeaderBar: NativeLayoutView {
  private var controls: PaneHeaderControls?
  fileprivate let platform = PaneHeaderPlatform()
  fileprivate let badge = NativeLabel("", lines: 1)
  fileprivate let picker = PaneMenuTrigger(frame: .zero)
  fileprivate let more = PaneMenuTrigger(frame: .zero)
  fileprivate let right = NativeButton(
    PaneHeaderAction.splitRight.title, symbol: PaneHeaderAction.splitRight.symbol, iconOnly: true)
  fileprivate let down = NativeButton(
    PaneHeaderAction.splitDown.title, symbol: PaneHeaderAction.splitDown.symbol, iconOnly: true)
  fileprivate let hide = NativeButton(
    PaneHeaderAction.hide.title, symbol: PaneHeaderAction.hide.symbol, iconOnly: true)
  fileprivate let close = NativeButton(
    PaneHeaderAction.close.title, symbol: PaneHeaderAction.close.symbol, iconOnly: true)
  fileprivate let rule = NativeView(frame: .zero)
  fileprivate var mirrored = false
  private var visibleButtons: [NativeView] = []
  override init(frame: CGRect) {
    super.init(frame: frame)
    rule.setInteractionEnabled(false)
    badge.align(.center)
    badge.configureAccessibility(isElement: true)
    for (button, command): (NativeButton, PaneHeaderAction) in [
      (right, .splitRight), (down, .splitDown), (hide, .hide), (close, .close),
    ] {
      button.onPress = { [weak self] in self?.controls?.perform(command) }
      button.setHelp(command.title)
      button.configureAccessibility(isElement: true)
      button.applyCompactChrome()
    }
    configurePlatformChrome(actionsLabel: String(localized: "Pane Actions"))
    for view in [badge, picker, right, down, hide, more, close, rule] as [NativeView] {
      addSubview(view)
    }
    picker.items = { [weak self] in self?.tabMenuItems() ?? [] }
    more.items = { [weak self] in self?.actionMenuItems() ?? [] }
    configureAccessibility(role: .group)
    onAppearanceChange { [weak self] in self?.updateAppearance() }
    updateAppearance()
  }
  func show(_ next: PaneHeaderControls, mirrored: Bool, enabled: Bool) {
    let previous = controls?.state
    (controls, _) = (next, setInteractionEnabled(enabled))
    let state = next.state
    if picker.isEnabled != enabled {
      for button in [right, down, hide, close] { button.isEnabled = enabled }
      (picker.isEnabled, more.isEnabled) = (enabled, enabled)
    }
    guard state != previous || self.mirrored != mirrored else { return }
    self.mirrored = mirrored
    if previous?.focused != state.focused {
      picker.configureAccessibility(selected: state.focused)
      updateAppearance()
    }
    badge.value = String(state.number)
    badge.configureAccessibility(label: String(localized: "Pane \(state.number)"))
    updatePicker(state, previous: previous)
    let tabHelp = String(localized: "Choose a tab for pane \(state.number)")
    picker.configureAccessibility(
      id: "workspace-pane-tab-\(state.id)",
      label: String(localized: "Pane \(state.number), \(state.title)"), help: tabHelp)
    picker.setToolTip(tabHelp)
    let moreHelp = String(localized: "Actions for pane \(state.number)")
    more.configureAccessibility(id: "workspace-pane-actions-\(state.id)", help: moreHelp)
    more.setToolTip(moreHelp)
    let hideHelp = String(localized: "Hide pane \(state.number) and keep its tab open")
    hide.configureAccessibility(id: "workspace-pane-hide-\(state.id)", help: hideHelp)
    hide.setHelp(hideHelp)
    let closeHelp =
      state.canClose
      ? state.closeLabel : String(localized: "Close this pane and keep the session tab open")
    close.configureAccessibility(
      id: "workspace-pane-close-\(state.id)", label: state.closeLabel, help: closeHelp)
    close.setHelp(closeHelp)
    requestLayout()
  }
  fileprivate func updateAppearance() {
    badge.setSurface(background: .quaternaryFill, cornerRadius: 3, continuous: false)
    rule.setSurface(background: controls?.state.focused == true ? .controlAccent : .separator)
  }
  override func arrange(in rect: CGRect) {
    let layout = arrangePlatform(in: rect)
    guard let state = controls?.state else { return }
    let buttons: [NativeView] =
      layout.collapsed
      ? [more, close] : (state.canClose ? [right, down, hide, close] : [right, down, close])
    if buttons != visibleButtons {
      visibleButtons = buttons
      for button in [right, down, hide, more, close] as [NativeView] {
        let visible = buttons.contains(button)
        button.isHidden = !visible
        button.configureAccessibility(isElement: visible)
      }
      setAccessibleElements([badge, picker] + buttons)
    }
    let width = max(0, rect.width - 16)
    let actionWidth = min(max(27, rect.height), width / CGFloat(buttons.count + 1))
    let actionStart = 8 + width - CGFloat(buttons.count) * actionWidth
    let badgeSize = badge.intrinsicContentSize
    let (badgeW, badgeH) = (
      min(max(14, badgeSize.width + 6), width / 5), min(rect.height, max(15, badgeSize.height))
    )
    let pickerStart = 8 + badgeW + 4
    func place(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: layout.rtl ? rect.width - leading - width : leading, y: top, width: width, height: height
      )
    }
    badge.place(in: place(8, (rect.height - badgeH) / 2, badgeW, badgeH))
    picker.place(in: place(pickerStart, 0, max(0, actionStart - pickerStart), rect.height))
    for (index, button) in buttons.enumerated() {
      button.place(
        in: place(actionStart + CGFloat(index) * actionWidth, 0, actionWidth, rect.height))
    }
    rule.place(in: CGRect(x: 0, y: rect.height - 1, width: rect.width, height: 1))
  }
  private func tabMenuItems() -> [NativeMenuItem] {
    guard let controls else { return [] }
    let (paneID, store) = (controls.state.id, controls.store)
    let (numbers, sideChats) = (store.splitLayout?.paneNumbers ?? [:], SideChatNumbers(store.tabs))
    return store.tabs.map { tab in
      let item = controls.resolve(tab, sideChats)
      let title = numbers[tab.id].map { "Pane \($0) · \(item.displayTitle)" } ?? item.displayTitle
      return NativeMenuItem(
        title: title, symbol: item.kind.systemImage, identifier: tab.id,
        isSelected: tab.id == paneID
      ) { [weak self] in
        guard let self, picker.isEnabled, self.controls?.state.id == paneID else { return }
        self.controls?.store.showTab(tab.id, inPane: paneID)
      }
    }
  }
  private func actionMenuItems() -> [NativeMenuItem] {
    guard let controls else { return [] }
    let paneID = controls.state.id
    let commands: [PaneHeaderAction] =
      controls.state.canClose ? [.splitRight, .splitDown, .hide] : [.splitRight, .splitDown]
    return commands.map { command in
      NativeMenuItem(title: command.title, symbol: command.symbol) { [weak self] in
        guard let self, picker.isEnabled, self.controls?.state.id == paneID else { return }
        self.controls?.perform(command)
      }
    }
  }
}
#if os(macOS)
  extension PaneSurface {
    fileprivate func installPlatformObservers() {}
    fileprivate func registerPreview() {}
    fileprivate var headerExtent: CGFloat { 27 }
  }
  private final class PaneMenuButton: NSButton {
    var items: @MainActor () -> [NativeMenuItem] = { [] }
    override init(frame: NSRect) {
      super.init(frame: frame)
      (title, isBordered, controlSize) = ("", false, .small)
      (imagePosition, imageScaling, target, action) = (
        .imageOnly, .scaleProportionallyDown, self, #selector(openMenu)
      )
      setAccessibilityRole(.popUpButton)
      setAccessibilityElement(true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func menu(for event: NSEvent) -> NSMenu? {
      isEnabled ? NativeMenu.makeNSMenu(items()) : nil
    }
    override func accessibilityPerformPress() -> Bool {
      isEnabled && !isHiddenOrHasHiddenAncestor && sendAction(action, to: target)
    }
    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, !isHiddenOrHasHiddenAncestor else { return false }
      NativeMenu.makeNSMenu(items()).popUp(
        positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
      return true
    }
    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }
  }
  private typealias PaneMenuTrigger = PaneMenuButton
  @MainActor private struct PaneHeaderPlatform { let backdrop = NativeBlurSurface(style: .popover) }
  extension PaneHeaderBar {
    fileprivate func configurePlatformChrome(actionsLabel: String) {
      (platform.backdrop.effectView.material, platform.backdrop.effectView.blendingMode) = (
        .headerView, .withinWindow
      )
      addSubview(platform.backdrop)
      picker.cell?.lineBreakMode = .byTruncatingTail
      more.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      more.configureAccessibility(label: actionsLabel)
      badge.font = .monospacedDigit(
        size: NativeFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
    }
    fileprivate func updatePicker(_ state: PaneHeaderState, previous: PaneHeaderState?) {
      if previous?.symbol != state.symbol {
        picker.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)
      }
      if previous?.title != state.title { picker.title = state.title }
      (picker.alignment, picker.imagePosition) = (
        mirrored ? .right : .left, mirrored ? .imageRight : .imageLeft
      )
    }
    fileprivate func arrangePlatform(in rect: CGRect) -> (collapsed: Bool, rtl: Bool) {
      platform.backdrop.place(in: rect)
      return (rect.width < 280, mirrored)
    }
  }
#else
  extension PaneSurface {
    fileprivate func installPlatformObservers() {
      registerForTraitChanges([
        UITraitHorizontalSizeClass.self, UITraitPreferredContentSizeCategory.self,
      ]) { (view: Self, _) in view.refreshHeader() }
    }
    fileprivate func registerPreview() {
      let content = pane.tab.content
      let allowed =
        content.kind.allowsOverviewPicture
        && content.conversationID.map { pane.session.tabs.viewMode($0) != .terminal } != false
      context.registerTabPreview(of: body, id: pane.tab.id, allowed: allowed)
    }
    fileprivate var headerExtent: CGFloat {
      UIFontMetrics(forTextStyle: .caption1).scaledValue(for: 27, compatibleWith: traitCollection)
    }
  }
  private typealias PaneMenuTrigger = NativeMenuButton
  @MainActor private struct PaneHeaderPlatform {}
  extension PaneHeaderBar {
    fileprivate func configurePlatformChrome(actionsLabel: String) {
      setSurface(background: .surfaceFill)
      (badge.clipsToBounds, picker.contentHorizontalAlignment) = (true, .leading)
      more.show(actionsLabel, symbol: "ellipsis.circle", iconOnly: true)
      updateTouchFonts()
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
        view.updateTouchFonts()
        view.requestLayout()
      }
    }
    fileprivate func updatePicker(_ state: PaneHeaderState, previous: PaneHeaderState?) {
      guard previous?.title != state.title || previous?.symbol != state.symbol else { return }
      picker.show(state.title, symbol: state.symbol)
      picker.configuration?.titleLineBreakMode = .byTruncatingTail
      updateTouchFonts()
    }
    fileprivate func arrangePlatform(in rect: CGRect) -> (collapsed: Bool, rtl: Bool) {
      (
        rect.width < 280 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
        isLayoutRightToLeft
      )
    }
    private func updateTouchFonts() {
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      badge.font = .monospacedDigit(size: caption.pointSize, weight: .semibold)
      let pickerFont = UIFont.preferredFont(
        forTextStyle: .subheadline, compatibleWith: traitCollection)
      let symbols = UIImage.SymbolConfiguration(font: caption)
      picker.configuration?.titleTextAttributesTransformer =
        UIConfigurationTextAttributesTransformer {
          var attributes = $0
          attributes.font = pickerFont
          return attributes
        }
      for button in [picker, right, down, hide, more, close] as [UIButton] {
        button.configuration?.preferredSymbolConfigurationForImage = symbols
      }
    }
    override func tintColorDidChange() {
      super.tintColorDidChange()
      updateAppearance()
    }
  }
#endif
