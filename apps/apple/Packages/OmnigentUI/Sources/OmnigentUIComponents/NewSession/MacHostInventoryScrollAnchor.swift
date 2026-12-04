#if os(macOS)
  import AppKit
  import SwiftUI

  /// Keeps a jump to the bottom at the bottom as newly visible host reports take their full height.
  struct MacHostInventoryScrollAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ nsView: Anchor, context: Context) {}

    final class Anchor: NSView {
      private weak var scroll: NSScrollView?
      private var lastY: CGFloat = 0
      private var followsEnd = false
      private var scheduled = false

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(
          self, name: NSView.boundsDidChangeNotification, object: scroll?.contentView)
        center.removeObserver(
          self, name: NSView.frameDidChangeNotification, object: scroll?.documentView)
        followsEnd = false
        scroll = unsafe window == nil ? nil : enclosingScrollView
        guard let scroll, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        lastY = clip.bounds.minY
        clip.postsBoundsChangedNotifications = true
        document.postsFrameChangedNotifications = true
        center.addObserver(
          self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(
          self, selector: #selector(resized), name: NSView.frameDidChangeNotification,
          object: document)
      }

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      @objc private func moved() {
        guard let scroll else { return }
        let origin = scroll.contentView.bounds.minY
        guard origin != lastY else { return }
        followsEnd = origin > lastY && bottom(in: scroll).map { origin >= $0.y - 0.5 } == true
        lastY = origin
      }

      @objc private func resized() {
        guard followsEnd, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          scheduled = false
          guard followsEnd, let scroll, let bottom = bottom(in: scroll),
            bottom.y > scroll.contentView.bounds.minY + 0.5
          else { return }
          scroll.contentView.scroll(to: bottom)
          scroll.reflectScrolledClipView(scroll.contentView)
        }
      }

      private func bottom(in scroll: NSScrollView) -> CGPoint? {
        guard let document = scroll.documentView, document.isFlipped else { return nil }
        let clip = scroll.contentView
        var end = clip.bounds
        end.origin.y = document.frame.maxY
        return clip.constrainBoundsRect(end).origin
      }
    }
  }
#endif
