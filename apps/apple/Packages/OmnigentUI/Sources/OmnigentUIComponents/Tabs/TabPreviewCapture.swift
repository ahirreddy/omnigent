#if os(iOS)
  public import SwiftUI
  import UIKit

  /// The last visible pane pictures for one connected window and signed-in viewer.
  @MainActor
  public final class TabPreviewCapture {
    private let namespace = UUID().uuidString + "/"
    private let images: TabThumbnails
    /// Whether this window has a known viewer. A signed-out window shows placeholders.
    private var enabled: Bool
    private weak var source: UIView?
    private var sourceID: String?

    /// Creates a window scope sharing the app's bounded in-memory picture cache.
    /// - Parameter enabled: Whether this scope may retain pictures.
    public init(enabled: Bool = true) {
      images = .shared
      self.enabled = enabled
    }

    isolated deinit { images.remove(namespace: namespace) }

    /// The retained picture for a tab in this window.
    public func image(for id: String) -> CGImage? { images.image(for: namespace + id) }

    /// Erases a closed or replaced tab.
    public func forget(_ id: String) {
      images.remove(namespace + id)
      if sourceID == id {
        source = nil
        sourceID = nil
      }
    }

    /// Releases this scope's pictures on a memory warning.
    public func removePictures() { images.remove(namespace: namespace) }

    /// Releases the captured pictures and the current pane.
    public func clear() {
      removePictures()
      source = nil
      sourceID = nil
    }

    /// Prevents a departing account's still-mounted views from adding pictures.
    public func invalidate() {
      enabled = false
      clear()
    }

    /// Records the visible pane immediately before navigation or overview presentation.
    public func capture(_ id: String) {
      guard enabled, sourceID == id, let source, Self.isVisible(source), let window = source.window,
        window.isKeyWindow, window.windowScene?.activationState == .foregroundActive,
        window.traitCollection.sceneCaptureState != .active,
        window.rootViewController?.presentedViewController == nil
      else { return }
      let bounds = source.convert(source.bounds, to: window).intersection(window.bounds)
      guard !bounds.isEmpty, !bounds.isNull else { return }
      guard !Self.containsSecureField(in: window, intersecting: bounds, window: window) else {
        forget(id)
        return
      }
      let format = UIGraphicsImageRendererFormat()
      let scale = images.scale(for: bounds.size, screenScale: window.traitCollection.displayScale)
      format.scale = 1
      format.opaque = true
      let pixels = CGSize(
        width: max(1, floor(bounds.width * scale)), height: max(1, floor(bounds.height * scale)))
      let renderer = UIGraphicsImageRenderer(size: pixels, format: format)
      var drawn = false
      let image = renderer.image { context in
        context.cgContext.scaleBy(x: scale, y: scale)
        context.cgContext.translateBy(x: -bounds.minX, y: -bounds.minY)
        drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
      }
      if drawn, let picture = image.cgImage { store(picture, for: id) }
    }

    func store(_ picture: CGImage, for id: String) {
      if enabled { images.store(picture, for: namespace + id) }
    }

    func register(_ view: UIView, id: String, visible: Bool) {
      if visible && enabled {
        sourceID = id
        source = view
      } else if source === view {
        source = nil
        sourceID = nil
      }
    }

    /// The generic overview outside a connected tab host captures only its current eligible window.
    func captureOverview(_ tab: TabItemState, in window: UIWindow?) {
      guard tab.kind.allowsOverviewPicture, tab.viewMode != .terminal, let window else { return }
      register(window, id: tab.id, visible: true)
      capture(tab.id)
      register(window, id: tab.id, visible: false)
    }

    private static func isVisible(_ view: UIView) -> Bool {
      guard !view.isHidden, view.alpha > 0.01 else { return false }
      return view.superview.map(isVisible) ?? (view is UIWindow)
    }

    private static func containsSecureField(
      in view: UIView, intersecting bounds: CGRect, window: UIWindow
    ) -> Bool {
      guard !view.isHidden, view.alpha > 0.01 else { return false }
      if let field = view as? UITextField, field.isSecureTextEntry,
        field.convert(field.bounds, to: window).intersects(bounds)
      {
        return true
      }
      return view.subviews.contains {
        containsSecureField(in: $0, intersecting: bounds, window: window)
      }
    }
  }

  extension TabKind {
    /// Web pages, extensions, terminals and composite grids can display sensitive external content.
    public var allowsOverviewPicture: Bool {
      switch self {
      case .browser, .agentBrowser, .remoteBrowser, .terminal, .agentTerminal, .extensionPage,
        .grid:
        false
      case .chat, .sideChat, .newTab, .pullRequest, .newSession, .inbox, .canvas, .automations,
        .workflows, .usage, .project:
        true
      }
    }
  }

  extension EnvironmentValues {
    /// The active window's account-scoped tab overview pictures.
    @Entry public var tabPreviewCapture: TabPreviewCapture?
  }

  extension View {
    /// Marks the on-screen bounds eligible for this tab's overview picture.
    /// - Parameters:
    ///   - id: The stable tab ID.
    ///   - allowed: Whether this content is eligible for a picture.
    /// - Returns: The tab with its visible preview source.
    public func tabPreviewSource(_ id: String, allowed: Bool) -> some View {
      background {
        TabPreviewSource(id: id, allowed: allowed).allowsHitTesting(false).accessibilityHidden(true)
      }
    }
  }

  private struct TabPreviewSource: UIViewRepresentable {
    let id: String
    let allowed: Bool
    @Environment(\.tabPreviewCapture) var capture
    @Environment(\.isActiveTabPane) var focused
    @Environment(\.isTabContentHidden) var hidden

    func makeUIView(context: Context) -> UIView {
      let view = UIView()
      view.isUserInteractionEnabled = false
      return view
    }

    func updateUIView(_ view: UIView, context: Context) {
      guard let capture else { return }
      if !allowed { capture.forget(id) }
      capture.register(view, id: id, visible: allowed && focused && !hidden)
    }
  }
#endif
