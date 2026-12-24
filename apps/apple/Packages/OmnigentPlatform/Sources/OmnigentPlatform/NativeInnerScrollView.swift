#if os(macOS)
  public import AppKit

  /// A scroll view that ``ScrollGestureRouter`` routes wheel and trackpad events between.
  @MainActor
  public protocol RoutedScroller: NSView {
    /// The outermost scroller takes every gesture the scrollers inside it don't.
    var isOutermost: Bool { get }
    /// Whether this view can scroll along `event`'s larger axis.
    func accepts(_ event: NSEvent) -> Bool
    /// Scrolls for `event`, as AppKit's scroll view does.
    func scroll(for event: NSEvent)
  }

  /// Routes wheel and trackpad gestures to the innermost scroller under the pointer that can
  /// scroll along the gesture's axis, keeping momentum on that owner until it ends.
  @MainActor
  public enum ScrollGestureRouter {
    private enum Stage {
      case idle
      case undecided(NSEvent)
      case touching
      case lifted(TimeInterval)
      case coasting
    }

    private enum Route {
      case here(replaying: NSEvent?)
      case owner(any RoutedScroller)
      case onward
      case nowhere
    }

    private static var stage = Stage.idle
    private static weak var owner: (any RoutedScroller)?

    /// The longest wait from a gesture's lift to its momentum's first event.
    public static let momentumGap: TimeInterval = 0.25

    /// Delivers `event`, which AppKit sent to `scroller`, to the scroller its gesture belongs to.
    public static func deliver(_ event: NSEvent, to scroller: some RoutedScroller) {
      switch route(event, reaching: scroller) {
      case .here(let held):
        if let held { scroller.scroll(for: held) }
        scroller.scroll(for: event)
      case .owner(let owner):
        owner.scroll(for: event)
      case .onward:
        // AppKit declares `nextResponder` unowned(unsafe); it is only messaged here.
        unsafe scroller.nextResponder?.scrollWheel(with: event)
      case .nowhere:
        break
      }
    }

    private static func route(_ event: NSEvent, reaching scroller: any RoutedScroller) -> Route {
      // A mouse wheel's step belongs to no gesture: the innermost scroller that can take it does.
      if event.phase.isEmpty && event.momentumPhase.isEmpty {
        end()
        return scroller.isOutermost || scroller.accepts(event) ? .here(replaying: nil) : .onward
      }
      if event.phase.contains(.mayBegin) {
        end()
        return scroller.isOutermost ? .here(replaying: nil) : .onward
      }
      if event.phase.contains(.began) {
        end()
        guard moves(event) else {
          stage = .undecided(event)
          return .nowhere
        }
        return claim(event, by: scroller, replaying: nil)
      }
      if case .undecided(let began) = stage {
        guard event.phase.contains(.ended) || event.phase.contains(.cancelled) else {
          return moves(event) ? claim(event, by: scroller, replaying: began) : .nowhere
        }
        end()
        return .nowhere
      }
      if let owner = liveOwner(beside: scroller), continues(event) {
        advance(past: event)
        return owner === scroller ? .here(replaying: nil) : .owner(owner)
      }
      end()
      guard scroller.isOutermost else { return .onward }
      owner = scroller
      advance(past: event)
      return .here(replaying: nil)
    }

    private static func claim(
      _ event: NSEvent, by scroller: any RoutedScroller, replaying began: NSEvent?
    ) -> Route {
      guard scroller.isOutermost || scroller.accepts(event) else { return .onward }
      owner = scroller
      stage = .touching
      return .here(replaying: began)
    }

    private static func moves(_ event: NSEvent) -> Bool {
      event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
    }

    private static func liveOwner(beside scroller: any RoutedScroller) -> (any RoutedScroller)? {
      // AppKit declares `window` unowned(unsafe); it is only compared here.
      guard let owner, let window = unsafe owner.window, unsafe window === scroller.window else {
        return nil
      }
      return owner
    }

    private static func continues(_ event: NSEvent) -> Bool {
      let momentum = event.momentumPhase
      switch stage {
      case .touching:
        return momentum.isEmpty
      case .lifted(let time):
        return momentum.contains(.began) && event.timestamp - time <= momentumGap
      case .coasting:
        return !momentum.isEmpty && !momentum.contains(.began)
      case .idle, .undecided:
        return false
      }
    }

    private static func advance(past event: NSEvent) {
      let momentum = event.momentumPhase
      if momentum.contains(.ended) || momentum.contains(.cancelled) {
        end()
      } else if !momentum.isEmpty {
        stage = .coasting
      } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
        stage = .lifted(event.timestamp)
      } else {
        stage = .touching
      }
    }

    private static func end() {
      stage = .idle
      owner = nil
    }
  }

  /// A nested scroll view that claims a gesture only along an axis it can still scroll, passing
  /// other gestures and momentum outward to its enclosing scroller.
  @MainActor
  open class NativeInnerScrollView: NSScrollView, RoutedScroller {
    public override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
    }

    public required init?(coder: NSCoder) {
      super.init(coder: coder)
    }

    open var isOutermost: Bool { false }

    open override func scrollWheel(with event: NSEvent) {
      ScrollGestureRouter.deliver(event, to: self)
    }

    open func scroll(for event: NSEvent) {
      super.scrollWheel(with: event)
    }

    /// Vertically, yields at edges; horizontally, claims gestures whenever content overflows.
    open func accepts(_ event: NSEvent) -> Bool {
      let across = event.scrollingDeltaX
      let down = event.scrollingDeltaY
      if abs(down) >= abs(across) { return hasRoom(vertically: down) }
      return event.phase.isEmpty ? hasRoom(horizontally: across) : overflowsHorizontally
    }

    private var overflowsHorizontally: Bool {
      guard let document = documentView else { return false }
      return document.frame.width > contentView.bounds.width + 0.5
    }

    private func hasRoom(horizontally delta: CGFloat) -> Bool {
      guard let document = documentView, delta != 0 else { return false }
      let visible = contentView.bounds
      let content = document.frame
      return delta > 0 ? visible.minX > content.minX + 0.5 : visible.maxX < content.maxX - 0.5
    }

    private func hasRoom(vertically delta: CGFloat) -> Bool {
      guard let document = documentView, delta != 0 else { return false }
      let visible = contentView.bounds
      let content = document.frame
      // A flipped clip view has the content's top at its smallest y.
      let towardSmallerY = (delta > 0) == contentView.isFlipped
      return towardSmallerY
        ? visible.minY > content.minY + 0.5 : visible.maxY < content.maxY - 0.5
    }
  }
#endif
