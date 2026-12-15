import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct WorkspacePaneDividers {
  let layout: WorkspaceDividerLayout
  let source: WorkspaceDividerLayout
  let drag: ([Int], Double) -> Void
  let commit: ([Int], Double) -> Void
}

/// The overlay receives hits only on a grip. Terminal and tab panes keep their responders.
final class WorkspaceDividerLayer: NativeLayoutView {
  #if os(macOS)
    private let overlay = WorkspaceDividerOverlay()
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  #else
    private let overlay = MobileDividerOverlay()
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }
  #endif
  private var source: WorkspaceDividerLayout?
  private var cancel: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(overlay)
    attachmentDidChange = { [weak self] attached in
      if !attached { self?.cancel?() }
    }
  }

  func show(
    _ controls: WorkspacePaneDividers?, in context: NativeViewContext, cancel: @escaping () -> Void
  ) {
    let changed = source != nil && source != controls?.source
    source = controls?.source
    if changed { self.cancel?() }
    self.cancel = cancel
    isHidden = controls == nil
    guard let controls else { return }
    #if os(macOS)
      let model = MacWorkspaceDividers(
        layout: controls.layout, source: controls.source, drag: controls.drag,
        commit: controls.commit)
    #else
      let model = MobileWorkspaceDividers(
        layout: controls.layout, source: controls.source, drag: controls.drag,
        commit: controls.commit,
        cancel: cancel)
    #endif
    model.refresh(overlay, context: .init(coordinator: (), environment: context))
  }
}
