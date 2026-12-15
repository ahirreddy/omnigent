import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A document, list or status message, retaining its controls when the model updates.
final class WorkspacePage: WorkspaceSurface {
  private var identity: ObjectIdentifier?
  private var path: String?
  private var child: NativeView?

  func show(_ screen: any WorkspaceScreen, path: String? = nil, context: NativeViewContext) {
    let type = ObjectIdentifier(type(of: screen))
    if let child, identity == type, self.path == path {
      screen.update(child, context: context)
    } else {
      identity = type
      self.path = path
      install(screen.makeView(in: context))
    }
  }

  func status(_ context: NativeViewContext) -> WorkspaceStatus {
    let status = child as? WorkspaceStatus ?? WorkspaceStatus(frame: .zero)
    identity = nil
    status.use(context)
    install(status)
    return status
  }

  private func install(_ view: NativeView) {
    guard child !== view else { return }
    child?.removeFromSuperview()
    child = view
    addSubview(view)
    requestLayout()
  }

  override func placeContents() { child?.place(in: bounds) }
}

final class WorkspaceRule: NativeView {
  init() {
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      layer?.backgroundColor = NSColor.separatorColor.cgColor
    #else
      backgroundColor = .separator
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      layer?.backgroundColor = NSColor.separatorColor.cgColor
    }
  #endif
}
