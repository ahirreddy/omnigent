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
  private let options: NewTabOptionsLoading
  private let defaults = SettingsDefaultsMonitor()
  private let account = NativeObservation()
  private let offers = NativeObservation()
  private let edits = NativeObservation()
  private let forms = NativeObservation()
  private let fork = PageAdapterSheet()
  private var attached = false
  private var showingError = false

  init(_ window: ConnectedServerView, in context: NativeViewContext) {
    input = window
    session = window.session
    recent = window.recentSessionsSwitching
    gadgets = GadgetsPresentation(connection: window.connection)
    options = NewTabOptionsLoading(session: window.session)
    palette = PaletteAdapter(
      session: session, selection: window.selectionBinding,
      sessionMatches: window.sidebar.paletteMatches)
    copy = CopyConfirmationHost(in: context)
    let requests = window.session.forkRequests
    workspace = copy.transientBanner(
      requests.currentBanner, in: context, duration: .seconds(10),
      dismissible: true
    ) { [session] banner in
      requests.open(banner, using: { session.tabs.showChat($0) })
    }
    super.init(frame: .zero)
    addSubview(workspace)
    addSubview(effects.anchor)
    attachmentDidChange = { [weak self] in self?.mounted($0) }
    apply(window, in: context)
  }

  override func arrange(in rect: CGRect) {
    workspace.place(in: rect)
    recent.arrange(in: rect)
  }

  func apply(_ window: ConnectedServerView, in context: NativeViewContext) {
    var next = window
    next.sidebar = input.sidebar
    next.sidebarMemo = input.sidebarMemo
    next.failure = input.failure
    next.tabEffects = effects
    next.context = context
    next.context.presentationAnchor = self
    input = next
    defaults.watch(context.settingsDefaults) { [weak self] in self?.readSettings() }
    readSettings()
    if attached { refresh() }
  }

  private func readSettings() {
    let defaults = input.context.settingsDefaults
    session.tabs.setTilingEnabled(defaults.bool(forKey: InterfacePreferences.tabTilingKey))
  }

  private func mounted(_ visible: Bool) {
    guard visible != attached else { return }
    attached = visible
    if visible {
      account.bind { [session] in
        session.connection.connectedServer?.accountId
      } update: {
        [session] _ in
        session.designOutbox.restoreSaved()
      }
      options.start()
      refresh()
    } else {
      options.stop()
      for observation in [account, offers, forms, edits] { observation.cancel() }
      fork.dismiss()
      recent.stop()
      sidebar.stop()
      gadgets.stop()
      effects.stop()
    }
  }

  private func refresh() {
    let window = input
    let connection = window.connection
    offers.start { [weak self] in
      var context = window.context
      context.tabStatusDetails = TabAdapter.statusDetails(window.session)
      context.transcriptFocus = window.session.transcriptFocus
      let offered = connection.pages?.offered
      context.offersSessionOverview = offered?.sessionOverview == true
      let gridAccount = offered?.sessionGrids == true ? connection.connectedServer?.accountId : nil
      self?.gadgets.update(in: &context)
      let views = window.savedViewAccount.map(window.sidebar.savedViews.views) ?? []
      return (context, gridAccount, views)
    } deliver: { [weak self] snapshot in
      guard let self else { return }
      if AppPlatform.isMac { session.tabs.useGrids(account: snapshot.1) }
      palette.savedViews = snapshot.2
      copy.update(snapshot.0)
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
    palette.savedViewActions = window.savedViewActions
    palette.windowTabs = tabs
    palette.update(&context)
    context.sessionPaletteActions(
      state: { window.sidebarState }, actions: window.sidebarActions, row: window.paletteRow)
    var current = window
    current.context = context
    sidebar.update(current)
    if let shell = copy.content {
      current.shell.update(shell, in: context)
    } else {
      copy.content = current.shell.makeView(in: context)
    }
    forms.observe { [weak self] in
      let form = window.sidebar.fork
      if let state = form.viewState {
        self?.fork.show(
          ForkSheet(state: state, actions: window.sidebarForkActions),
          id: ObjectIdentifier(form),
          layout: (state.title, ForkSheet.preferredSize), in: context,
          onDismiss: { form.cancel() })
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

// MARK: - Window Page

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

final class WindowPage: NativeLayoutView {
  private let body = NativeSlot(frame: .zero)
  private let banner = NativeSlot(frame: .zero)
  private let changes = NativeObservation()
  private let notices = NativeObservation()
  private var screen: (any PageContent)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let column = NativeStack(views: [banner])
    column.append(body, share: 1)
    addSubview(column)
  }

  func apply(
    in context: NativeViewContext,
    notice: @escaping @MainActor () -> NativeView? = { nil },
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
      if let screen = self.screen, type(of: screen) == type(of: next), let view = self.body.content
      {
        next.update(view, in: context)
      } else {
        self.body.content = next.makeView(in: context)
      }
      self.screen = next
    }
  }
}

// MARK: - Recent Sessions Switching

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
    self.connection = connection
    self.active = active
    self.visited = visited
    self.sidebarOrder = sidebarOrder
    self.open = open
  }

  @MainActor static func rows(_ list: SessionListStore, visited: [String], sidebar: [String])
    -> [RecentSessionRow]
  {
    var seen = Set<String>()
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
      let actions = windowActions
      context.paletteRecentSessions = actions
      context.recentSessions = actions
      platform.visits.observe { [weak self] in
        guard let self else { return }
        let account = connection.connectedServer?.accountId
        if platform.account != account {
          platform.account = account
          platform.lastVisit = nil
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

    private var windowActions: RecentSessionsAction {
      var actions = RecentSessionsAction { [weak self] in self?.begin($0, holding: true) }
      actions.choose = { [weak self] in self?.begin(1, holding: false) }
      actions.canChoose = { [weak self] in
        guard let self else { return false }
        return sessionRows().contains { $0.id != active() }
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
      return actions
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
      // A fast Control-Tab may finish before the window installs its key monitor.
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
      state = nil
      pending = nil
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

// MARK: - Recent Session Visits

@MainActor
enum RecentSessionVisits {
  static func read(account: String?, defaults: UserDefaults = .standard) -> [String] {
    guard let account else { return [] }
    return defaults.stringArray(forKey: "sessionVisits." + account) ?? []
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
