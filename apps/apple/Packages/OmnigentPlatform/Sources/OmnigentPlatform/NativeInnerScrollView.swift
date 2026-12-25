#if os(macOS)
  public import AppKit

  /// A scroll view that participates in ``ScrollGestureRouter`` gesture routing.
  @MainActor
  public protocol RoutedScroller: NSView {
    /// Whether this scroller is the outermost ancestor in the gesture chain.
    var isOutermost: Bool { get }
    /// Returns whether this scroller can consume `event`.
    func accepts(_ event: NSEvent) -> Bool
    /// Scrolls this scroller using `event`.
    func scroll(for event: NSEvent)
  }

  /// Routes wheel and trackpad gestures to the innermost scroller able to scroll along the axis.
  @MainActor
  public enum ScrollGestureRouter {
    private enum Stage {
      case idle, touching, coasting
      case undecided(NSEvent)
      case lifted(TimeInterval)
    }
    private enum Route {
      case onward, nowhere
      case here(replaying: NSEvent?)
      case owner(any RoutedScroller)
    }
    private static var stage = Stage.idle
    private static weak var owner: (any RoutedScroller)?
    /// Maximum interval between gesture lift and the first momentum event.
    public static let momentumGap: TimeInterval = 0.25
    /// Delivers `event` to the scroller owning its gesture.
    public static func deliver(_ event: NSEvent, to scroller: some RoutedScroller) {
      switch route(event, reaching: scroller) {
      case .here(let held):
        if let held { scroller.scroll(for: held) }
        scroller.scroll(for: event)
      case .owner(let owner): owner.scroll(for: event)
      case .onward: unsafe scroller.nextResponder?.scrollWheel(with: event)
      case .nowhere: break
      }
    }
    private static func route(_ event: NSEvent, reaching scroller: any RoutedScroller) -> Route {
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
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
          end()
          return .nowhere
        }
        return moves(event) ? claim(event, by: scroller, replaying: began) : .nowhere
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
      (owner, stage) = (scroller, .touching)
      return .here(replaying: began)
    }
    private static func moves(_ event: NSEvent) -> Bool {
      event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
    }
    private static func liveOwner(beside scroller: any RoutedScroller) -> (any RoutedScroller)? {
      guard let owner, let window = unsafe owner.window, unsafe window === scroller.window else {
        return nil
      }
      return owner
    }
    private static func continues(_ event: NSEvent) -> Bool {
      let momentum = event.momentumPhase
      return switch stage {
      case .touching: momentum.isEmpty
      case .lifted(let time): momentum.contains(.began) && event.timestamp - time <= momentumGap
      case .coasting: !momentum.isEmpty && !momentum.contains(.began)
      case .idle, .undecided: false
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
    private static func end() { (stage, owner) = (.idle, nil) }
  }

  /// Nested scroll view that claims a gesture only along an axis it can still scroll.
  @MainActor
  open class NativeInnerScrollView: NSScrollView, RoutedScroller {
    public override init(frame frameRect: NSRect) { super.init(frame: frameRect) }
    /// Creates an inner scroll view from an archive.
    public required init?(coder: NSCoder) { super.init(coder: coder) }
    /// Nested scroll views are not outermost by default.
    open var isOutermost: Bool { false }
    open override func scrollWheel(with event: NSEvent) {
      ScrollGestureRouter.deliver(event, to: self)
    }
    /// Forwards `event` to AppKit's default scroll-wheel implementation.
    open func scroll(for event: NSEvent) { super.scrollWheel(with: event) }
    /// Yields vertically at edges and claims horizontal gestures when content overflows.
    open func accepts(_ event: NSEvent) -> Bool {
      let (across, down) = (event.scrollingDeltaX, event.scrollingDeltaY)
      if abs(down) >= abs(across) { return hasRoom(vertically: down) }
      guard let document = documentView else { return false }
      guard event.phase.isEmpty else {
        return document.frame.width > contentView.bounds.width + 0.5
      }
      guard across != 0 else { return false }
      let (visible, content) = (contentView.bounds, document.frame)
      return across > 0
        ? visible.minX > content.minX + 0.5 : visible.maxX < content.maxX - 0.5
    }
    private func hasRoom(vertically delta: CGFloat) -> Bool {
      guard let document = documentView, delta != 0 else { return false }
      let (visible, content) = (contentView.bounds, document.frame)
      let towardSmallerY = (delta > 0) == contentView.isFlipped
      return towardSmallerY
        ? visible.minY > content.minY + 0.5 : visible.maxY < content.maxY - 0.5
    }
  }
#endif
