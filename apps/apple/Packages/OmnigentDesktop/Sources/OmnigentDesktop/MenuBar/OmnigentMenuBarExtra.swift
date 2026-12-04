import AppKit
public import SwiftUI

/// The Omnigent menu bar extra: local server and host status with start and stop, sessions
/// that need attention, and quick actions. Settings > Local Server > Show Omnigent in the menu
/// bar inserts or removes it.
///
/// ```swift
/// OmnigentMenuBarExtra(desktop: desktop, sessions: sessionSource)
/// ```
public struct OmnigentMenuBarExtra: Scene {
  private let desktop: DesktopController
  private let sessions: (any MenuBarSessionSource)?
  private let showSettings: (() -> Void)?
  /// The icon's state, republished after window layout rather than during it.
  @State private var label: DeferredObservedValue<MenuBarLabelState>

  /// Creates the scene.
  /// - Parameters:
  ///   - desktop: The shell services.
  ///   - sessions: Sessions that need attention; `nil` hides that section.
  ///   - showSettings: The panel's Settings, for an app that shows Settings in its windows;
  ///     `nil` opens a `Settings` scene.
  public init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)? = nil,
    showSettings: (() -> Void)? = nil
  ) {
    self.desktop = desktop
    self.sessions = sessions
    self.showSettings = showSettings
    let manager = desktop.localServer
    _label = State(
      initialValue: DeferredObservedValue {
        MenuBarLabelState(
          isServerRunning: manager.server.endpoint != nil,
          unreadCount: sessions?.unreadCount ?? 0)
      })
  }

  /// The extra.
  public var body: some Scene {
    MenuBarExtra(isInserted: Self.isInserted(desktop.localServerPreferences)) {
      OmnigentMenuBarContent(desktop: desktop, sessions: sessions, showSettings: showSettings)
    } label: {
      OmnigentMenuBarLabel(state: label.value)
    }
    .menuBarExtraStyle(.window)
  }
}

extension OmnigentMenuBarExtra {
  /// SwiftUI writes the status item's visibility back on every scene update, which follows
  /// every window's layout; only a real change may reach the preference and its observers.
  static func isInserted(_ preferences: LocalServerPreferences) -> Binding<Bool> {
    Binding(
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
struct OmnigentMenuBarLabel: View {
  let state: MenuBarLabelState

  var body: some View {
    let image = Self.icon(isServerRunning: state.isServerRunning)
    let unreadCount = state.unreadCount
    if unreadCount > 0 {
      Label {
        Text("Omnigent, \(unreadCount) need you")
      } icon: {
        Image(nsImage: image).accessibilityHidden(true)
      }
      .labelStyle(.titleAndIcon)
      .accessibilityLabel("Omnigent, \(unreadCount) need you")
    } else {
      Image(nsImage: image).accessibilityLabel("Omnigent")
    }
  }

  /// The icon, one object per state. SwiftUI resets the status item's image whenever the app's
  /// scenes update, often during a window's layout; AppKit re-lays out the status bar only when
  /// the image object changes, and throws when that happens too often in one layout pass.
  /// - Parameter isServerRunning: Whether the local server is running.
  /// - Returns: The template image.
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

/// The menu bar extra's panel. Public so the app can preview or embed it.
public struct OmnigentMenuBarContent: View {
  private let desktop: DesktopController
  private let sessions: (any MenuBarSessionSource)?
  private let showSettings: (() -> Void)?
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings

  /// Creates the panel.
  /// - Parameters:
  ///   - desktop: The shell services.
  ///   - sessions: Sessions that need attention.
  ///   - showSettings: Shows Settings in a window; `nil` opens a `Settings` scene.
  public init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)?,
    showSettings: (() -> Void)? = nil
  ) {
    self.desktop = desktop
    self.sessions = sessions
    self.showSettings = showSettings
  }

  /// The same native panel used by the application's status item.
  public var body: some View {
    Panel(
      desktop: desktop, sessions: sessions,
      openWorkspace: { [openWindow] in openWindow(value: $0) },
      showSettings: showSettings ?? { [openSettings] in openSettings() }
    )
    .id(Source(desktop: ObjectIdentifier(desktop), sessions: sessions.map { ObjectIdentifier($0) }))
    .fixedSize()
  }

  private struct Source: Hashable {
    let desktop: ObjectIdentifier
    let sessions: ObjectIdentifier?
  }

  private struct Panel: NSViewControllerRepresentable {
    let desktop: DesktopController
    let sessions: (any MenuBarSessionSource)?
    let openWorkspace: (ServerWindowID) -> Void
    let showSettings: () -> Void

    func makeNSViewController(context: Context) -> StatusPanelController {
      StatusPanelController(
        desktop: desktop, sessions: sessions, openWorkspace: openWorkspace,
        showSettings: showSettings)
    }

    func updateNSViewController(_ controller: StatusPanelController, context: Context) {
      controller.openWorkspace = openWorkspace
      controller.showSettings = showSettings
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsViewController: StatusPanelController, context: Context
    ) -> CGSize? {
      nsViewController.view.fittingSize
    }
  }
}
