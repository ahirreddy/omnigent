import Foundation
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Commands and presentation follow the window, independent of the selected tab's lifetime.
final class WindowTabEffects: NSObject {
  let anchor = NativeLayoutView(frame: .zero)
  private let overview = NativeSlot(frame: .zero)
  private let picker = NativeSlot(frame: .zero)
  private let presenter = TabOverviewPresenter()
  private let showingOverview = NativeValue.local(
    ProcessInfo.processInfo.arguments.contains("-OmnigentShowTabOverview"))
  private let choosingSession = NativeValue.local(false)
  private let commands = NativeObservation()
  private let relay = FocusedActionsRelay<TabCommandActions>()
  private var published: TabCommandActions?
  private var reportCommands: (@MainActor (TabCommandActions?) -> Void)?
  private let viewed = ViewedSessionReport()
  private let navigation = WindowPageNavigation()
  private let closing = NativeObservation()
  private var closeTarget: TabPageOwner?
  private var closeTask: Task<Void, Never>?
  private weak var owner: ServerSession?
  private var restoration: Task<Void, Never>?

  override init() {
    super.init()
    anchor.addSubview(overview)
    anchor.addSubview(picker)
    presenter.open = { [weak self] in self?.showOverview() }
    #if os(iOS)
      NotificationCenter.default.addObserver(
        self, selector: #selector(memoryWarning),
        name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    #endif
  }

  deinit {
    closeTask?.cancel()
    restoration?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  func showOverview() { showingOverview.value = true }
  func chooseNewTabSession() { choosingSession.value = true }

  func newTabButton(in context: NativeViewContext) -> NativeView {
    let button = ContentAction(
      "New Tab", symbol: "plus", iconOnly: true, in: context,
      action: { [weak self] in self?.chooseNewTabSession() })
    button.explain("New tab (Command-T)")
    return button.named("tab-new-without-session")
  }

  struct Actions {
    let restored: @MainActor (SidebarDestination?) -> Void
    let report: @MainActor () -> Void
    let rename: @MainActor (String) -> Void
  }

  func update(
    tabs: WindowTabs, selection: NativeValue<SidebarDestination?>, focused: Bool,
    context: inout NativeViewContext, actions: Actions
  ) {
    if owner != nil, owner !== tabs.session { stop() }
    owner = tabs.session
    syncNavigation(
      tabs, selection: selection, focused: focused, owned: context.windowRestoresTabs,
      actions: actions)
    reportCommands = tabs.context.reportCommands
    commands.observe { [weak self] in
      guard let self else { return }
      let fresh = self.relay.publish(tabs.commands)
      if self.published?.menuSignature != fresh?.menuSignature {
        self.published = fresh
        self.reportCommands?(fresh)
      }
    }
    context.tabCommands = published
    context.tabOverviewPresenter = presenter
    #if os(iOS)
      context.tabPreviewCapture = tabs.groups.previews
    #endif
    let values = context
    closing.observe { [weak self] in self?.confirmClosures(tabs, in: values) }
    mount(
      WindowTabOverview(tabs: tabs, isPresented: showingOverview, renameSession: actions.rename),
      on: overview, in: values)
    mount(SessionlessNewTab(tabs: tabs, isPresented: choosingSession), on: picker, in: values)
  }

  private func syncNavigation(
    _ tabs: WindowTabs, selection: NativeValue<SidebarDestination?>, focused: Bool,
    owned: Bool, actions: Actions
  ) {
    if owned {
      navigation.stop()
      restoration?.cancel()
      restoration = nil
    } else {
      navigation.update(selection: selection, tabs: tabs.groups, report: actions.report)
      if restoration == nil {
        let binding = TabRestorationBinding(
          session: tabs.session, context: tabs.context, restored: actions.restored)
        restoration = Task { await binding.observe() }
      }
    }
    let connection = tabs.session.connection
    viewed.update(tabs: tabs.groups, focused: focused, initial: owned) { id, focused in
      connection.setView(sessionID: id, focused: focused)
    }
  }

  private func mount(
    _ content: some PageContent, on host: NativeSlot, in context: NativeViewContext
  ) {
    if let view = host.content {
      content.update(view, in: context)
    } else {
      host.content = content.makeView(in: context)
    }
  }

  private func confirmClosures(_ tabs: WindowTabs, in context: NativeViewContext) {
    if let failure = tabs.groups.sideChatStopFailure {
      tabs.groups.sideChatStopFailure = nil
      tabs.fail(failure)
    }
    let target = tabs.store?.closingShell.map { TabPageOwner(tabs.store, "", $0) }
    guard target != closeTarget else { return }
    closeTask?.cancel()
    closeTarget = target
    guard target != nil else { return }
    let prompt = CloseShellConfirmation(session: tabs.session, fail: tabs.fail)
    closeTask = Task { await prompt.present(in: context) }
  }

  #if os(iOS)
    @objc private func memoryWarning() { owner?.tabs.previews.removePictures() }
  #endif

  func stop() {
    commands.cancel()
    _ = relay.publish(nil)
    published = nil
    reportCommands?(nil)
    reportCommands = nil
    closing.cancel()
    closeTask?.cancel()
    closeTask = nil
    closeTarget = nil
    viewed.stop()
    navigation.stop()
    restoration?.cancel()
    restoration = nil
    #if os(iOS)
      if !showingOverview.value { owner?.tabs.previews.clear() }
    #endif
    owner = nil
    overview.content = nil
    picker.content = nil
    showingOverview.value = false
    choosingSession.value = false
  }
}

extension TabOverviewPresentation: PageContent {}

struct WindowTabOverview: PageAdapter {
  let tabs: WindowTabs
  let isPresented: NativeValue<Bool>
  let renameSession: @MainActor (String) -> Void
  var local: Void = ()
  var identity: AnyHashable { ObjectIdentifier(tabs.groups) }

  func render(in page: PageAdapterContent<Self>) {
    let strip = isPresented.value ? tabs.strip : nil
    var actions = strip?.actions ?? TabActions()
    actions.renameSession = { tabID in
      isPresented.value = false
      renameSession(tabID)
    }
    page.show(
      TabOverviewPresentation(
        isPresented: isPresented, state: strip?.state ?? TabsState(), actions: actions))
  }
}

/// Reports only changes to the visible chat or to the window's focus.
final class ViewedSessionReport {
  private let observation = NativeObservation()
  private var previous: Viewed?

  private struct Viewed: Equatable {
    let sessionID: String?
    let focused: Bool
  }

  func update(
    tabs: SessionTabGroups, focused: Bool, initial: Bool,
    report: @escaping @MainActor (String?, Bool) -> Void
  ) {
    observation.bind {
      Viewed(sessionID: tabs.viewedSessionID, focused: focused)
    } update: { [weak self] current in
      guard let self, previous != current else { return }
      let shouldReport = initial || previous != nil
      previous = current
      if shouldReport { report(current.sessionID, current.focused) }
    }
  }

  func stop() {
    observation.cancel()
    previous = nil
  }
}

/// Standalone hosts supply their own selection without a native restoration owner.
final class WindowPageNavigation {
  private let observation = NativeObservation()
  private var previous: WindowPages?

  func update(
    selection: NativeValue<SidebarDestination?>, tabs: SessionTabGroups,
    report: @escaping @MainActor () -> Void
  ) {
    observation.bind {
      WindowPages(selected: selection.value, shown: tabs.page)
    } update: { [weak self] current in
      guard let self else { return }
      let prior = previous
      previous = current
      guard let prior, prior != current else { return }
      current.reconcile(from: prior, tabs: tabs) { destination in
        selection.value = destination
        // A second tab change can arrive before the selection observer runs again.
        previous = WindowPages(selected: selection.value, shown: current.shown)
      }
      if current.shown == tabs.page, current.shown != prior.shown { report() }
    }
  }

  func stop() {
    observation.cancel()
    previous = nil
  }
}

extension SessionTabGroups {
  /// The session whose chat is on screen, for notification suppression.
  var viewedSessionID: String? {
    if currentGrid != nil { return currentSessionID }
    guard let tabs = current else { return quickViewSessionID }
    let visible = tabs.visibleIDs.compactMap(tabs.tab)
    return visible.lazy.compactMap { tab -> String? in
      if case .chat(let id) = tab.content { return id }
      return nil
    }.first
  }
}
