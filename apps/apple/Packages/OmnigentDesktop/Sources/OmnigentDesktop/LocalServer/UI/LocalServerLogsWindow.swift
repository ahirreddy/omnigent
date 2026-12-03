import AppKit
public import SwiftUI

/// A Server Logs scene for clients that use SwiftUI's named-window action.
public struct LocalServerLogsWindow: Scene {
  /// The window's scene ID.
  public static let id = "omnigent.local-server.logs"

  private let manager: LocalServerManager
  private let router: DesktopRouter?

  /// Creates the scene.
  /// - Parameters:
  ///   - manager: Whose logs to show.
  ///   - router: Gets this window's opener, so links still open while it is the only window.
  public init(manager: LocalServerManager, router: DesktopRouter? = nil) {
    self.manager = manager
    self.router = router
  }

  /// The window. It is not restored at launch: alone it would stand in for the server window, and
  /// links would wait for a window that never opens.
  public var body: some Scene {
    Window("Server Logs", id: Self.id) {
      LocalServerLogsView(manager: manager)
        .modifier(RouterWindowOpener(router: router))
    }
    .defaultSize(width: 860, height: 520)
    .restorationBehavior(.disabled)
    // A cold launch by an `omnigent://` link otherwise opens this window for the URL too;
    // links go to `DesktopRouter`.
    .handlesExternalEvents(matching: [])
  }
}

/// Gives the router this scene's `openWindow`, so queued links open server windows from it.
struct RouterWindowOpener: ViewModifier {
  let router: DesktopRouter?
  @Environment(\.openWindow) private var openWindow

  func body(content: Content) -> some View {
    content.onAppear {
      guard let router else { return }
      let openWindow = openWindow
      router.attachWindowOpener { openWindow(value: $0) }
    }
  }
}

/// The server's and host's recent output, newest at the bottom.
public struct LocalServerLogsView: View {
  private let manager: LocalServerManager

  /// Creates the view.
  /// - Parameter manager: Whose logs to show.
  public init(manager: LocalServerManager) {
    self.manager = manager
  }

  /// The log and its controls.
  public var body: some View {
    LogPane(manager: manager)
      .id(ObjectIdentifier(manager))
      .frame(minWidth: 520, minHeight: 280)
      .navigationTitle("Server Logs")
  }
}

private struct LogPane: NSViewRepresentable {
  let manager: LocalServerManager

  func makeNSView(context: Context) -> MacServerLogsView { MacServerLogsView(manager: manager) }
  func updateNSView(_ nsView: MacServerLogsView, context: Context) {}
}
