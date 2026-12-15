import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension CatalogSession {
  /// A full-size sample uses its window's dimensions and presentation anchor.
  func liveView(
    _ make: (CatalogContext) -> NativeView, screen: CatalogScreen,
    in context: NativeViewContext
  ) -> NativeView {
    let traits = settings.traits(settings.appearance.schemes[0], screen: screen)
    var model = settings.context(screen, in: context).applying(traits)
    let root = NativeStack()
    model.environment.presentationAnchor = root
    #if os(macOS)
      root.appearance = CatalogAppearanceName.appearance(for: traits)
      root.userInterfaceLayoutDirection = model.environment.layoutDirection
    #else
      root.overrideUserInterfaceStyle = traits.scheme == .dark ? .dark : .light
      root.semanticContentAttribute = traits.rightToLeft ? .forceRightToLeft : .forceLeftToRight
      root.traitOverrides.preferredContentSizeCategory = traits.dynamicType.category
      root.traitOverrides.accessibilityContrast = traits.increaseContrast ? .high : .normal
    #endif
    root.backdrop = ThemeBackdrop(.canvas, in: model.environment)
    root.append(make(model), share: 1)
    return root
  }

  func openState(in context: NativeViewContext) {
    guard let entry, let state = entry.state(step) else { return }
    let title = "\(entry.title) — \(state.title)"
    #if os(macOS)
      let screen = settings.screen(for: entry.canvas)
      let layout = CatalogLayout(canvas: entry.canvas, screen: screen, framed: settings.showsFrame)
      let view = liveView(state.make, screen: screen, in: context)
      CatalogWindows.open(title: title, content: view, layout: layout)
    #else
      context.presentSheet(title, fullScreen: true) { environment in
        self.liveView(state.make, screen: CatalogScreen(.platformDefault), in: environment)
      }
    #endif
  }
}

#if os(macOS)
  private final class CatalogWindows: NSObject, NSWindowDelegate {
    private static let owner = CatalogWindows()
    private var windows: [NSWindow] = []

    static func open(title: String, content: NSView, layout: CatalogLayout) {
      let size = CGSize(width: layout.width, height: layout.height ?? 720)
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size),
        styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentMinSize = CGSize(width: 320, height: 240)
      window.appearance = content.appearance
      window.contentView = content
      window.title = title
      window.center()
      window.delegate = owner
      owner.windows.append(window)
      window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
      guard let window = notification.object as? NSWindow else { return }
      windows.removeAll { $0 === window }
    }
  }
#endif
