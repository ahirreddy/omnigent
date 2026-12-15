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

/// One owner for the window's command sources, effects and presenters. Switching tabs leaves it mounted.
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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
      } update: { [session] _ in
        session.designOutbox.restoreSaved()
      }
      options.start()
      refresh()
    } else {
      options.stop()
      account.cancel()
      offers.cancel()
      forms.cancel()
      edits.cancel()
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
      #if os(macOS)
        session.tabs.useGrids(account: snapshot.1)
      #endif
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
          layout: ("Fork Session", CGSize(width: 520, height: 460)), in: context,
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
