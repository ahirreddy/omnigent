public import SwiftUI

/// Opens a validated terminal link using the surrounding app's route.
public struct TerminalLinkOpener {
  let open: @MainActor (URL) async -> Bool

  /// Installs the route used for this terminal.
  public init(_ open: @escaping @MainActor (URL) async -> Bool) { self.open = open }
}

extension EnvironmentValues {
  /// The enclosing window's link route for a terminal in this pane.
  @Entry public var openTerminalURL: TerminalLinkOpener?
}

/// Owned by the mounted view so a cached surface doesn't retain its window.
final class TerminalLinkHandler {
  var open: (@MainActor (URL) async -> Bool)?
}

/// Hosts the controller's platform view in SwiftUI. The same view instance is reused, so the
/// screen and scrollback survive SwiftUI re-renders.
struct TerminalSurfaceRepresentable {
  let controller: TerminalSurfaceController

  func makeCoordinator() -> TerminalLinkHandler { TerminalLinkHandler() }

  func updateLinkHandler(_ handler: TerminalLinkHandler, environment: EnvironmentValues) {
    handler.open = environment.openTerminalURL?.open
    controller.linkHandler = handler
  }
}

#if os(macOS)
  extension TerminalSurfaceRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> TerminalSurfaceNSView { controller.view }
    func updateNSView(_ view: TerminalSurfaceNSView, context: Context) {
      updateLinkHandler(context.coordinator, environment: context.environment)
    }
  }
#else
  extension TerminalSurfaceRepresentable: UIViewRepresentable {
    func makeUIView(context: Context) -> TerminalSurfaceUIView { controller.view }
    func updateUIView(_ view: TerminalSurfaceUIView, context: Context) {
      updateLinkHandler(context.coordinator, environment: context.environment)
    }
  }
#endif

/// Creates the surface controller for a connection.
typealias TerminalControllerMaker =
  (any TerminalConnection) throws(GhosttyError) -> TerminalSurfaceController

/// Creates a surface controller once per view identity.
@MainActor
@Observable
final class TerminalControllerHolder {
  var result: Result<TerminalSurfaceController, GhosttyError>?

  func load(
    _ connection: any TerminalConnection,
    make: TerminalControllerMaker = { connection throws(GhosttyError) in
      try TerminalSurfaceController(connection: connection)
    }
  ) {
    guard result == nil else { return }
    do {
      result = .success(try make(connection))
    } catch {
      result = .failure(error)
    }
  }
}

/// An attached terminal: the libghostty surface plus its connection status, find bar, read-only
/// badge and clipboard consent. Drops into any SwiftUI container; the session view shows it as
/// the "Terminal" mode of a native-harness session, and the terminal list shows it for shells.
///
/// Prefer ``init(controller:)`` with a controller the session store keeps: switching away and
/// back then keeps the screen and scrollback. ``init(connection:)`` owns its controller and
/// starts blank each time the view is recreated.
public struct SessionTerminalView: View {
  private enum Source {
    case controller(TerminalSurfaceController)
    case connection(any TerminalConnection)
  }

  private let source: Source
  @State private var holder = TerminalControllerHolder()
  @Environment(\.colorScheme) private var colorScheme
  @AppStorage(TerminalThemeMode.key) private var terminalTheme = TerminalThemeMode.auto.rawValue

  /// A view of an existing controller.
  public init(controller: TerminalSurfaceController) {
    source = .controller(controller)
  }

  /// A view that creates its own controller for `connection`.
  public init(connection: any TerminalConnection) {
    source = .connection(connection)
  }

  /// The view's content.
  public var body: some View {
    Group {
      switch source {
      case .controller(let controller):
        AttachedTerminal(controller: controller)
      case .connection(let connection):
        switch holder.result {
        case .success(let controller):
          AttachedTerminal(controller: controller)
        case .failure(let error):
          TerminalUnavailableView(message: error.description)
        case nil:
          ProgressView().onAppear { holder.load(connection) }
        }
      }
    }
    .onChange(of: resolvedScheme, initial: true) { _, scheme in
      applyColorScheme(scheme)
    }
  }

  /// The app's light or dark mode, unless Settings › Appearance pins the terminal's.
  private var resolvedScheme: TerminalColorScheme {
    TerminalThemeMode(stored: terminalTheme).resolved(app: colorScheme == .dark ? .dark : .light)
  }

  private func applyColorScheme(_ scheme: TerminalColorScheme) {
    let controller: TerminalSurfaceController
    switch (source, holder.result) {
    case (.controller(let value), _): controller = value
    case (.connection, .success(let value)): controller = value
    case (.connection, .failure), (.connection, nil): return
    }
    var appearance = controller.runtime.appearance
    appearance.colorScheme = scheme
    do {
      try controller.runtime.update(appearance: appearance)
    } catch {
      controller.report(error.description)
    }
  }
}

#if os(iOS)
  private typealias AttachedTerminal = MobileAttachedTerminal
#else
  /// The surface with its overlays.
  private struct AttachedTerminal: View {
    let controller: TerminalSurfaceController

    var body: some View {
      TerminalSurfaceRepresentable(controller: controller)
        .background(Color(white: controller.runtime.appearance.colorScheme == .dark ? 0.04 : 1))
        .overlay(alignment: .top) {
          // The badge shares this stack so it can't sit on top of a banner's buttons.
          VStack(spacing: 8) {
            if case .attached(readOnly: true) = controller.state {
              Label("Read-only", systemImage: "eye")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.thinMaterial, in: Capsule())
                .accessibilityLabel("Read-only terminal")
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if controller.search != nil {
              TerminalFindBar(controller: controller)
            }
            if let pending = controller.pendingClipboard {
              ClipboardConsentBanner(controller: controller, pending: pending)
            }
            if let error = controller.lastError {
              TerminalErrorBanner(message: error) { controller.clearError() }
            }
          }
          .padding(8)
        }
        .overlay {
          TerminalStatusOverlay(state: controller.state, wasAttached: controller.wasAttached) {
            if case .reconnecting = controller.state {
              controller.connection?.foreground()
            } else {
              controller.connection?.start()
            }
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(controller.title ?? "Terminal")
    }
  }
#endif

/// Shown when libghostty cannot start. Never a silent blank view.
struct TerminalUnavailableView: View {
  let message: String

  var body: some View {
    ContentUnavailableView(
      "Terminal unavailable", systemImage: "exclamationmark.triangle", description: Text(message))
  }
}

/// A dismissible error line.
struct TerminalErrorBanner: View {
  let message: String
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
        .accessibilityHidden(true)
      Text(message).font(.callout).lineLimit(3)
      Spacer(minLength: 0)
      Button("Dismiss", action: dismiss).buttonStyle(.borderless)
    }
    .padding(10)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
  }
}

/// Asks before the remote program writes the local clipboard.
struct ClipboardConsentBanner: View {
  let controller: TerminalSurfaceController
  let pending: PendingClipboardWrite

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "doc.on.clipboard")
        .accessibilityHidden(true)
      Text("The terminal copied \(pending.text.count) characters.")
        .font(.callout)
      Spacer(minLength: 0)
      Button("Copy") { controller.acceptPendingClipboard() }
        .buttonStyle(.borderedProminent)
      Button("Ignore") { controller.declinePendingClipboard() }
        .buttonStyle(.bordered)
    }
    .padding(10)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
  }
}
