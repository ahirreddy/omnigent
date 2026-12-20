#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Share a row with Review when the keyboard would cover the conversation.
  final class MobileConversationInput: NativeLayoutView {
    private let dock: NativeSlot
    private let composer: NativeSlot
    var inline = false {
      didSet { if inline != oldValue { invalidateMeasurement() } }
    }

    init(dock: NativeSlot, composer: NativeSlot) {
      self.dock = dock
      self.composer = composer
      super.init(frame: .zero)
      addSubview(dock)
      addSubview(composer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? bounds.width
      let request = requestSize(width)
      let editor = composer.contentSizeThatFits(width: inline ? width - request.width : width)
      let height = inline ? max(request.height, editor.height) : request.height + editor.height
      return CGSize(width: width, height: height)
    }

    override func arrange(in rect: CGRect) {
      let request = requestSize(rect.width)
      let edge: CGRectEdge = inline ? (isLayoutRightToLeft ? .maxXEdge : .minXEdge) : .minYEdge
      let (button, input) = rect.divided(
        atDistance: inline ? request.width : request.height, from: edge)
      dock.place(in: button)
      composer.place(in: input)
    }

    private func requestSize(_ width: CGFloat) -> CGSize {
      guard inline else { return dock.contentSizeThatFits(width: width) }
      let size = dock.contentSizeThatFits()
      return CGSize(width: min(width / 3, max(44, size.width + 12)), height: max(44, size.height))
    }
  }
#endif
