import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A local gesture keeps queued text and attachments inside their conversation.
final class QueuedMessageHandle: NativeSlot {
  private weak var queueStack: NativeStack?
  private let change: (CGPoint?, Bool) -> Void

  #if os(macOS)
    private typealias Drag = NSPanGestureRecognizer
  #else
    private typealias Drag = UIPanGestureRecognizer
  #endif

  init(in queueStack: NativeStack, change: @escaping (CGPoint?, Bool) -> Void) {
    self.queueStack = queueStack
    self.change = change
    super.init(frame: .zero)
    content = SizedContent(contentIcon("line.3.horizontal", size: 13), width: 24, height: 24)
    explain("Drag to reorder")
    describeContent("Reorder")
    addGestureRecognizer(Drag(target: self, action: #selector(dragged(_:))))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func dragged(_ gesture: Drag) {
    guard let queueStack else { return }
    switch gesture.state {
    case .began, .changed: change(gesture.location(in: queueStack), false)
    case .ended: change(gesture.location(in: queueStack), true)
    default: change(nil, true)
    }
  }
}
