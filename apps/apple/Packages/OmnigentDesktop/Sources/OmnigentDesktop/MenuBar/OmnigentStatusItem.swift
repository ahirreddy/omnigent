public import AppKit
import Observation

/// The menu bar icon follows service and unread state independently of workspace layout.
@MainActor
public final class OmnigentStatusItem: NSObject, NSPopoverDelegate {
  private let desktop: DesktopController
  private let sessions: any MenuBarSessionSource
  private let openWorkspace: (ServerWindowID) -> Void
  private let showSettings: () -> Void
  private var visibility: NSKeyValueObservation?
  private(set) var item: NSStatusItem?
  private(set) var panel: NSPopover?
  private var label: MenuBarLabelState?

  /// Installs the item when the user's menu bar preference is enabled.
  public init(
    desktop: DesktopController, sessions: any MenuBarSessionSource,
    openWorkspace: @escaping (ServerWindowID) -> Void, showSettings: @escaping () -> Void
  ) {
    self.desktop = desktop
    self.sessions = sessions
    self.openWorkspace = openWorkspace
    self.showSettings = showSettings
    super.init()
    observe()
  }

  isolated deinit {
    visibility?.invalidate()
    if let item { NSStatusBar.system.removeStatusItem(item) }
  }

  private func observe() {
    let state = withObservationTracking {
      guard desktop.localServerPreferences.showsMenuBarExtra else {
        return nil as MenuBarLabelState?
      }
      return MenuBarLabelState(
        isServerRunning: desktop.localServer.server.endpoint != nil,
        unreadCount: sessions.unreadCount)
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    guard label != state else { return }
    label = state
    guard let state else {
      visibility?.invalidate()
      visibility = nil
      panel?.close()
      panel = nil
      if let item { NSStatusBar.system.removeStatusItem(item) }
      item = nil
      return
    }
    let button = (item ?? install()).button
    button?.image = OmnigentMenuBarLabel.icon(isServerRunning: state.isServerRunning)
    let count = state.unreadCount
    button?.title = count > 0 ? count.formatted() : ""
    button?.imagePosition = count > 0 ? .imageLeading : .imageOnly
    button?.setAccessibilityLabel(
      count > 0 ? String(localized: "Omnigent, \(count) need you") : "Omnigent")
  }

  private func install() -> NSStatusItem {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    self.item = item
    item.autosaveName = "Omnigent"
    item.behavior = .removalAllowed
    item.isVisible = true
    item.button?.target = self
    item.button?.action = #selector(toggle)
    visibility = item.observe(\.isVisible, options: .new) { [weak self] _, _ in
      Task { @MainActor in
        guard let self, self.item?.isVisible == false else { return }
        self.desktop.localServerPreferences.showsMenuBarExtra = false
      }
    }
    return item
  }

  @objc private func toggle() {
    if let panel, panel.isShown {
      panel.performClose(nil)
      return
    }
    guard let button = item?.button else { return }
    let content = StatusPanelController(
      desktop: desktop, sessions: sessions, openWorkspace: openWorkspace, showSettings: showSettings
    )
    let panel = NSPopover()
    panel.behavior = .transient
    panel.delegate = self
    content.loadViewIfNeeded()
    panel.contentViewController = content
    panel.contentSize = content.preferredContentSize
    self.panel = panel
    panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
  }

  /// A new status-item press can open a panel as soon as dismissal starts.
  public func popoverWillClose(_ notification: Notification) {
    if notification.object as? NSPopover === panel { panel = nil }
  }
}
