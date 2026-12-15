public import AppKit
public import OmnigentPlatform

/// The status item and popover used by the app and the desktop example.
public typealias OmnigentMenuBarExtra = OmnigentStatusItem

extension OmnigentStatusItem {
  /// The system may write the same insertion state more than once.
  static func isInserted(_ preferences: LocalServerPreferences) -> NativeValue<Bool> {
    NativeValue(
      get: { preferences.showsMenuBarExtra },
      set: { if preferences.showsMenuBarExtra != $0 { preferences.showsMenuBarExtra = $0 } })
  }
}

/// What the menu bar icon shows.
nonisolated struct MenuBarLabelState: Equatable, Sendable {
  /// Whether the local server is running.
  var isServerRunning: Bool
  /// Sessions that need the user.
  var unreadCount: Int
}

/// The icon in the menu bar, with the unread count when there is one.
@MainActor
enum OmnigentMenuBarLabel {
  static func state(for desktop: DesktopController, sessions: (any MenuBarSessionSource)?)
    -> MenuBarLabelState
  {
    MenuBarLabelState(
      isServerRunning: desktop.localServer.server.endpoint != nil,
      unreadCount: sessions?.unreadCount ?? 0)
  }

  static func update(_ button: NSButton, state: MenuBarLabelState) {
    button.image = icon(isServerRunning: state.isServerRunning)
    let count = state.unreadCount
    button.title = count > 0 ? count.formatted() : ""
    button.imagePosition = count > 0 ? .imageLeading : .imageOnly
    button.setAccessibilityLabel(
      count > 0 ? String(localized: "Omnigent, \(count) need you") : "Omnigent")
  }

  /// Reusing the same image avoids another layout of the system status bar.
  static func icon(isServerRunning: Bool) -> NSImage {
    isServerRunning ? running : stopped
  }

  private static let running = symbol("circle.hexagongrid.fill")
  private static let stopped = symbol("circle.hexagongrid")

  private static func symbol(_ name: String) -> NSImage {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: "Omnigent") ?? NSImage()
    image.isTemplate = true
    return image
  }
}

/// A standalone host for the status panel and its controller.
public final class OmnigentMenuBarContent: NativeLayoutView {
  private let panel: StatusPanelController

  /// Creates a status panel with optional workspace and settings actions.
  public init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)?,
    openWorkspace: ((ServerWindowID) -> Void)? = nil, showSettings: (() -> Void)? = nil
  ) {
    let router = desktop.router
    panel = StatusPanelController(
      desktop: desktop, sessions: sessions,
      openWorkspace: openWorkspace ?? router.primaryWindowOpener ?? { [weak router] _ in
        router?.requestWindow()
      },
      showSettings: showSettings ?? { [weak router] in router?.showSettings() })
    super.init(frame: .zero)
    addSubview(panel.view)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    panel.preferredContentSize
  }
}
