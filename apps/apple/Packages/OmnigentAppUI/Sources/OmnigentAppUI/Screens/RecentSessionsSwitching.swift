import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// Control-Tab's recent-sessions switcher on the Mac (web `RecentSessionsSwitcher`): Control-Tab
/// opens it on the session after the open one, each further Tab moves down (Shift up), and
/// releasing Control opens the selection; Esc, or the window losing focus, cancels.
struct RecentSessionsSwitching: ViewModifier {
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

  @State private var pending: PendingSwitch?
  @State private var direction = 1
  @State private var holding = true
  @State private var state: RecentSessionsSwitcherState?
  #if os(macOS)
    @State private var monitor = SwitcherKeyMonitor()
  #endif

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

  private var windowActions: RecentSessionsAction {
    var actions = RecentSessionsAction { begin($0, holding: true) }
    actions.choose = { begin(1, holding: false) }
    actions.canChoose = { sessionRows().contains { $0.id != active() } }
    actions.canStepSidebar = {
      connection.pages?.quickPickEnabled == true
        && SidebarNavigationOrder.step(from: active(), by: 1, in: sidebarOrder()) != nil
    }
    actions.stepSidebar = { offset in
      if let id = SidebarNavigationOrder.step(from: active(), by: offset, in: sidebarOrder()) {
        open(id)
      }
    }
    return actions
  }

  func body(content: Content) -> some View {
    #if os(macOS)
      content
        .environment(\.paletteRecentSessions, windowActions)
        .background {
          RecentSessionVisitRecorder(account: connection.connectedServer?.accountId, active: active)
        }
        .onKeyPress(keys: ["[", "]"]) { press in
          guard connection.pages?.quickPickEnabled == true, press.modifiers == .control else {
            return .ignored
          }
          begin(press.key == "]" ? 1 : -1, holding: true)
          return .handled
        }
        .focusedSceneValue(\.recentSessions, windowActions)
        .overlay(alignment: .top) {
          if pending != nil {
            ProgressView("Loading sessions…").padding().background(
              .regularMaterial, in: .rect(cornerRadius: 10))
          } else if let state {
            GeometryReader { geometry in
              RecentSessionsSwitcherView(
                state: state, select: { self.state?.selected = $0 }, commit: commit
              )
              .onChange(of: connection.sessionList.placementRevision) { reconcile() }
              .padding(.horizontal, 24)
              .frame(maxWidth: .infinity)
              .padding(.top, geometry.size.height / 4)
            }
          }
        }
        .onChange(of: connection.sessionList.isLoaded) { resumePending() }
        .onChange(of: connection.sessionList.lastError) { resumePending() }
        .onChange(of: connection.connectedServer?.accountId) { cancel() }
        .onChange(of: state != nil || pending != nil) { _, isOpen in
          guard isOpen else { return monitor.stop() }
          monitor.start(handle)
          // Control may be up already after a quick Control-Tab.
          if holding && !NSEvent.modifierFlags.contains(.control) { commit() }
        }
        .onReceive(Self.windowResigned) { _ in cancel() }
        .onDisappear { monitor.stop() }
    #else
      content
    #endif
  }

  private func begin(_ offset: Int, holding: Bool) {
    if state == nil, pending == nil { self.holding = holding }
    step(offset)
  }

  private func sessionRows() -> [RecentSessionRow] {
    let list = connection.sessionList
    if connection.pages?.quickPickEnabled == true {
      let history = RecentSessionVisits.read(account: connection.connectedServer?.accountId)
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
    }
  }

  private func cancel() {
    state = nil
    pending = nil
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
    state = nil
    if let target, target != active() { open(target) }
  }

  #if os(macOS)
    /// A window losing focus cancels the switcher.
    private static var windowResigned: NotificationCenter.Publisher {
      NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)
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
