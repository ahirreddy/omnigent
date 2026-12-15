import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#endif

/// Control-Tab's recent-sessions switcher on the Mac (web `RecentSessionsSwitcher`): Control-Tab
/// opens it on the session after the open one, each further Tab moves down (Shift up), and
/// releasing Control opens the selection; Esc, or the window losing focus, cancels.
@MainActor final class RecentSessionsSwitching {
  let connection: ConnectionStore
  /// The open session.
  let active: @MainActor () -> String?
  let visited: @MainActor () -> [String]
  let sidebarOrder: @MainActor () -> [String]
  let open: @MainActor (String) -> Void
  private struct PendingSwitch {
    let first: Int
    var additional = 0
    var released = false
  }

  private var pending: PendingSwitch?
  private var direction = 1
  private var holding = true
  private var state: RecentSessionsSwitcherState?
  #if os(macOS)
    private let monitor = SwitcherKeyMonitor()
    private let keys = SidebarSessionKeyView()
    private var context = NativeViewContext()
    private let visits = NativeObservation()
    private let availability = NativeObservation()
    private var account: String?
    private var lastVisit: String?
    private var overlay: NSView?
  #endif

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

  /// Live visits first, then the sidebar's remaining rows in their displayed order.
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

  func update(_ context: inout NativeViewContext, window: ConnectedServerView) {
    #if os(macOS)
      self.context = context
      keys.numbered = SidebarSessionShortcuts(open: window.openNumberedSession)
      keys.step = { [weak self] offset in
        guard let self, connection.pages?.quickPickEnabled == true else { return false }
        begin(offset, holding: true)
        return true
      }
      keys.resign = { [weak self] in self?.cancel() }
      if let anchor = context.presentationAnchor, unsafe keys.superview !== anchor {
        anchor.addSubview(keys)
      }
      let actions = windowActions
      context.paletteRecentSessions = actions
      context.recentSessions = actions
      visits.observe { [weak self] in
        guard let self else { return }
        let account = connection.connectedServer?.accountId
        if self.account != account {
          self.account = account
          lastVisit = nil
          cancel()
        }
        let current = active()
        guard current != lastVisit else { return }
        lastVisit = current
        RecentSessionVisits.record(
          current, account: account, defaults: self.context.settingsDefaults)
      }
      refreshOverlay()
    #endif
  }

  func arrange(in rect: CGRect) {
    #if os(macOS)
      guard let overlay else { return }
      let width = max(0, min(480, rect.width - 48))
      let top = pending != nil ? rect.minY + 16 : rect.minY + rect.height / 4
      let height = pending != nil ? 54 : overlay.contentSizeThatFits(width: width).height
      overlay.place(
        in: CGRect(
          x: rect.midX - width / 2, y: top, width: width,
          height: min(max(0, rect.maxY - top), height)))
    #endif
  }

  func stop() {
    #if os(macOS)
      visits.cancel()
      keys.numbered = nil
      keys.removeFromSuperview()
      cancel()
    #endif
  }

}
extension RecentSessionsSwitching {
  #if os(macOS)
    private var windowActions: RecentSessionsAction {
      var actions = RecentSessionsAction { [weak self] in self?.begin($0, holding: true) }
      actions.choose = { [weak self] in self?.begin(1, holding: false) }
      actions.canChoose = { [weak self] in
        guard let self else { return false }
        return sessionRows().contains { $0.id != active() }
      }
      actions.canStepSidebar = { [connection, active, sidebarOrder] in
        connection.pages?.quickPickEnabled == true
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
      monitor.start { [weak self] in self?.handle($0) ?? false }
      availability.observe { [weak self] in
        guard let self else { return }
        _ = connection.sessionList.placementRevision
        if pending != nil { resumePending() } else { reconcile() }
        refreshOverlay()
      }
      // A fast Control-Tab may finish before the window installs its key monitor.
      if holding && !NSEvent.modifierFlags.contains(.control) { commit() }
    }

    private func refreshOverlay() {
      guard let anchor = context.presentationAnchor else { return }
      if let state {
        let panel = RecentSessionsSwitcherView(
          state: state,
          select: { [weak self] index in
            guard let self, self.state?.selected != index else { return }
            self.state?.selected = index
            refreshOverlay()
          }, commit: { [weak self] in self?.commit() })
        if let overlay, !(overlay is LoadingCaptionView) {
          panel.update(overlay, in: context)
        } else {
          overlay?.removeFromSuperview()
          overlay = panel.makeView(in: context)
        }
      } else if pending != nil {
        if overlay == nil {
          let loading = LoadingCaptionView(title: String(localized: "Loading sessions…"))
          loading.wantsLayer = true
          loading.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
          loading.layer?.cornerRadius = 10
          overlay = loading
        }
      } else {
        cancel()
        return
      }
      if let overlay, unsafe overlay.superview !== anchor { anchor.addSubview(overlay) }
      arrange(in: anchor.bounds)
    }

    private func sessionRows() -> [RecentSessionRow] {
      let list = connection.sessionList
      if connection.pages?.quickPickEnabled == true {
        let history = RecentSessionVisits.read(
          account: connection.connectedServer?.accountId, defaults: context.settingsDefaults)
        return Self.rows(list, visited: history + visited(), sidebar: sidebarOrder())
      } else {
        let active = list.sessionsByID.values.filter { !$0.isArchived }.sorted {
          $0.updatedAt > $1.updatedAt
        }
        return Self.rows(
          list, visited: [], sidebar: active.prefix(RecentSessionsSwitcherState.limit).map(\.id))
      }
    }

    private func step(_ offset: Int) {
      if pending != nil {
        pending?.additional += offset
        return
      }
      let list = connection.sessionList
      if connection.pages?.quickPickEnabled == true, !list.isLoaded, list.lastError == nil,
        list.sessionsByID.isEmpty
      {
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
      monitor.stop()
      availability.cancel()
      overlay?.removeFromSuperview()
      overlay = nil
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

    /// While the switcher shows: Control's release opens the selection, Tab and the arrows move
    /// it, Return opens it and Esc cancels.
    private func handle(_ event: NSEvent) -> Bool {
      if event.type == .flagsChanged {
        if holding && !event.modifierFlags.contains(.control) { commit() }
        return false
      }
      switch event.keyCode {
      case 30, 33:
        guard connection.pages?.quickPickEnabled == true,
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
  #endif
}

#if os(macOS)
  /// The key monitor the switcher holds while it shows.
  @MainActor final class SwitcherKeyMonitor {
    private var token: Any?

    isolated deinit { stop() }

    /// Watches key presses and Control; `handle` returns whether it took the event.
    func start(_ handle: @escaping @MainActor (NSEvent) -> Bool) {
      stop()
      token = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
        MainActor.assumeIsolated { handle(event) } ? nil : event
      }
    }

    /// Stops watching.
    func stop() {
      if let token { NSEvent.removeMonitor(token) }
      token = nil
    }
  }
#endif
