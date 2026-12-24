#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore
  import UIKit

  final class RemoteTouchController: NSObject {
    private enum PanMode {
      case scroll
      case mouseDrag(armed: Bool)
      case scrub(indicator: RemoteScrollIndicator, metrics: RemoteScrollMetrics, sent: Double)
    }

    weak var view: RemoteBrowserView?
    var store: RemoteBrowserStore? { view?.store }
    let tap = UITapGestureRecognizer()
    let doubleTap = UITapGestureRecognizer()
    let twoFingerTap = UITapGestureRecognizer()
    let pinch: UIPinchGestureRecognizer
    let pan: UIPanGestureRecognizer
    let longPress: UILongPressGestureRecognizer
    let hover = UIHoverGestureRecognizer()
    var editMenu: UIEditMenuInteraction?
    var menuAnchor: CGPoint?
    private var pendingMenu: Task<Void, Never>?
    private var scrollBarGrab: Task<Void, Never>?

    private var panMode: PanMode?
    private var lastPanPoint = CGPoint.zero
    private var momentum: RemoteMomentum?
    private var overscroll = CGPoint.zero
    private var springFrom: (overscroll: CGPoint, start: CFTimeInterval)?
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0

    init(
      view: RemoteBrowserView, pinch: UIPinchGestureRecognizer = UIPinchGestureRecognizer(),
      pan: UIPanGestureRecognizer = UIPanGestureRecognizer(),
      longPress: UILongPressGestureRecognizer = UILongPressGestureRecognizer()
    ) {
      self.view = view
      self.pinch = pinch
      self.pan = pan
      self.longPress = longPress
      super.init()
      doubleTap.numberOfTapsRequired = 2
      twoFingerTap.numberOfTouchesRequired = 2
      pan.maximumNumberOfTouches = 2
      pan.allowedScrollTypesMask = .all
      longPress.minimumPressDuration = 0.45
      let actions: [(UIGestureRecognizer, Selector)] = [
        (tap, #selector(handleTap(_:))), (doubleTap, #selector(handleDoubleTap(_:))),
        (twoFingerTap, #selector(handleTwoFingerTap(_:))), (pinch, #selector(handlePinch(_:))),
        (pan, #selector(handlePan(_:))), (longPress, #selector(handleLongPress(_:))),
        (hover, #selector(handleHover(_:))),
      ]
      for (recognizer, action) in actions {
        recognizer.addTarget(self, action: action)
        recognizer.delegate = self
        view.addGestureRecognizer(recognizer)
      }
      let menu = UIEditMenuInteraction(delegate: self)
      view.addInteraction(menu)
      editMenu = menu
    }

    // MARK: Mapping

    func css(_ point: CGPoint, clamped: Bool = false) -> CGPoint? {
      view?.displayGeometry?.cssPoint(for: point, clamped: clamped)
    }

    var fit: CGRect { view?.geometry?.contentRect ?? .zero }
    var bounds: CGSize { view?.bounds.size ?? .zero }

    func mouse(
      _ kind: MouseKind, _ point: CGPoint, button: MouseButton? = nil, clicks: UInt8 = 1,
      held: RemoteModifiers = [], deltaX: Double = 0, deltaY: Double = 0
    ) {
      store?.send(
        MouseInput(
          kind: kind, x: point.x, y: point.y, button: button, clicks: button == nil ? 0 : clicks,
          modifiers: held.rawValue, dx: deltaX, dy: deltaY))
    }

    private func click(_ point: CGPoint, button: MouseButton) {
      let bit = RemoteInputMapping.buttonBit(button)
      mouse(.move, point)
      mouse(.down, point, button: button, held: bit)
      mouse(.up, point, button: button)
    }

    // MARK: Taps

    @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
      guard let view else { return }
      dismissEditMenu()
      view.lastTapAt = .now
      if !view.keyboardProxy.isFirstResponder { view.becomeFirstResponder() }
      guard let point = css(recognizer.location(in: view)) else { return }
      click(point, button: .left)
    }

    @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
      guard let view else { return }
      view.zoom.toggle(at: recognizer.location(in: view), fit: fit, bounds: bounds)
      view.relayout(animated: true)
    }

    @objc func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
      guard let view, let point = css(recognizer.location(in: view)) else { return }
      click(point, button: .right)
    }

    // MARK: Pinch

    @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
      guard let view else { return }
      let anchor = recognizer.location(in: view)
      switch recognizer.state {
      case .began:
        stopMomentum()
      case .changed:
        view.zoom.zoom(
          by: recognizer.scale, anchor: anchor, fit: fit, bounds: bounds, elastic: true)
        recognizer.scale = 1
        view.relayout()
      case .ended, .cancelled, .failed:
        view.zoom.settle(anchor: anchor, fit: fit, bounds: bounds)
        view.relayout(animated: true)
      default:
        break
      }
    }

  }

  // MARK: Pan, scrolling and momentum

  extension RemoteTouchController {
    @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
      guard let view else { return }
      let location = recognizer.location(in: view)
      switch recognizer.state {
      case .began: panBegan(recognizer, at: location)
      case .changed: panChanged(recognizer, at: location)
      case .ended, .cancelled, .failed: panEnded(recognizer, at: location)
      default: break
      }
    }

    private func panBegan(_ recognizer: UIPanGestureRecognizer, at location: CGPoint) {
      guard let view, let store else { return }
      stopMomentum()
      scrollBarGrab?.cancel()
      springFrom = nil
      let translation = recognizer.translation(in: view)
      let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
      recognizer.setTranslation(.zero, in: view)
      lastPanPoint = location
      panMode = beginMode(at: start, store: store)
      if case .mouseDrag = panMode, let point = css(start, clamped: true) {
        grabScrollBar(at: point)
      } else {
        scroll(by: translation, at: location, oneFinger: recognizer.numberOfTouches < 2)
      }
    }

    private func panChanged(_ recognizer: UIPanGestureRecognizer, at location: CGPoint) {
      guard let view else { return }
      let delta = recognizer.translation(in: view)
      recognizer.setTranslation(.zero, in: view)
      lastPanPoint = location
      switch panMode {
      case .mouseDrag(armed: true): continueDrag(to: location)
      case .mouseDrag(armed: false): break
      case .scrub: scrub(to: location)
      default: scroll(by: delta, at: location, oneFinger: recognizer.numberOfTouches < 2)
      }
    }

    private func panEnded(_ recognizer: UIPanGestureRecognizer, at location: CGPoint) {
      switch panMode {
      case .mouseDrag(let armed):
        scrollBarGrab?.cancel()
        if armed, let point = css(location, clamped: true) { mouse(.up, point, button: .left) }
      case .scrub:
        break
      default:
        let velocity = recognizer.velocity(in: view)
        if recognizer.state == .ended, hypot(velocity.x, velocity.y) > 60 {
          momentum = RemoteMomentum(velocity: velocity)
        }
        startTicking()
      }
      panMode = nil
    }

    private func beginMode(at start: CGPoint, store: RemoteBrowserStore) -> PanMode {
      guard store.canSendInput, let view, let geometry = view.displayGeometry,
        let point = geometry.cssPoint(for: start)
      else { return .scroll }
      if store.viewportMode.hasPageScrollBars,
        RemoteTouchRegions.isOnScrollBar(
          css: point, viewport: geometry.viewport, pointsPerCSS: geometry.scale,
          scroll: store.snapshot.scroll)
      {
        return .mouseDrag(armed: false)
      }
      if store.viewportMode.isMobile, let metrics = store.snapshot.scroll,
        let indicator = view.scrollIndicator, indicator.grabs(start)
      {
        view.flashIndicator()
        return .scrub(indicator: indicator, metrics: metrics, sent: 0)
      }
      return .scroll
    }

    private func grabScrollBar(at point: CGPoint) {
      mouse(.wheel, point, deltaY: 1)
      scrollBarGrab = Task { [weak self] in
        do {
          try await Task.sleep(for: .milliseconds(60))
        } catch {
          return  // The finger lifted first.
        }
        guard let self, case .mouseDrag(armed: false) = self.panMode else { return }
        self.mouse(.move, point)
        self.mouse(.down, point, button: .left, held: .leftButton)
        self.panMode = .mouseDrag(armed: true)
        self.continueDrag(to: self.lastPanPoint)
      }
    }

    private func continueDrag(to location: CGPoint) {
      guard let point = css(location, clamped: true) else { return }
      mouse(.move, point, held: .leftButton)
    }

    private func scrub(to location: CGPoint) {
      guard case .scrub(let indicator, let metrics, let sent) = panMode,
        let point = css(location, clamped: true)
      else { return }
      let target = indicator.scrollOffset(thumbCenterY: location.y, metrics: metrics)
      let delta = target - (metrics.y + sent)
      guard abs(delta) >= 1 else { return }
      mouse(.wheel, point, deltaY: delta)
      panMode = .scrub(indicator: indicator, metrics: metrics, sent: sent + delta)
      view?.flashIndicator()
    }

    // MARK: Scrolling

    private func scroll(by delta: CGPoint, at location: CGPoint, oneFinger: Bool) {
      guard let view, let store else { return }
      if pinch.state == .began || pinch.state == .changed {
        // Fingers moving during a pinch move the zoomed video, as in Safari.
        _ = view.zoom.pan(by: delta, fit: fit, bounds: bounds)
        view.relayout()
        return
      }
      var remaining = delta
      if oneFinger, view.zoom.isZoomed {
        remaining = view.zoom.pan(by: delta, fit: fit, bounds: bounds)
      }
      if store.canSendInput, let geometry = view.displayGeometry {
        scrollPage(by: absorbOverscroll(remaining), at: location, geometry: geometry)
      }
      updateRubberBand()
      view.relayout()
    }

    private func scrollPage(
      by movement: CGPoint, at location: CGPoint, geometry: RemoteViewportGeometry
    ) {
      let edges = RemoteScrollPhysics.canScroll(by: movement, metrics: store?.snapshot.scroll)
      let wheel = CGPoint(x: edges.x ? movement.x : 0, y: edges.y ? movement.y : 0)
      let over = CGPoint(x: movement.x - wheel.x, y: movement.y - wheel.y)
      overscroll = CGPoint(x: overscroll.x + over.x, y: overscroll.y + over.y)
      if over.x != 0 { momentum?.stop(vertical: false) }
      if over.y != 0 { momentum?.stop(vertical: true) }
      guard wheel != .zero, let point = geometry.cssPoint(for: location, clamped: true) else {
        return
      }
      // A finger moving down scrolls up: the DOM's deltaY is negative.
      mouse(
        .wheel, point, deltaX: -geometry.cssLength(wheel.x), deltaY: -geometry.cssLength(wheel.y))
    }

    private func absorbOverscroll(_ delta: CGPoint) -> CGPoint {
      func axis(_ over: inout CGFloat, _ amount: CGFloat) -> CGFloat {
        guard over != 0, amount != 0, (over > 0) != (amount > 0) else { return amount }
        let taken = min(abs(over), abs(amount))
        over -= over > 0 ? taken : -taken
        return amount + (amount > 0 ? -taken : taken)
      }
      var horizontal = overscroll.x
      var vertical = overscroll.y
      let rest = CGPoint(x: axis(&horizontal, delta.x), y: axis(&vertical, delta.y))
      overscroll = CGPoint(x: horizontal, y: vertical)
      return rest
    }

    private func updateRubberBand() {
      guard let view else { return }
      view.rubberBand = CGPoint(
        x: RemoteScrollPhysics.rubberBand(overscroll.x, dimension: bounds.width),
        y: RemoteScrollPhysics.rubberBand(overscroll.y, dimension: bounds.height))
    }

    // MARK: Momentum and spring

    private func startTicking() {
      if momentum == nil, overscroll != .zero {
        springFrom = (overscroll, CACurrentMediaTime())
      }
      guard momentum != nil || springFrom != nil, displayLink == nil else { return }
      let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
      link.preferredFrameRateRange = DisplayCadence.interactive
      lastTick = CACurrentMediaTime()
      link.add(to: .main, forMode: .common)
      displayLink = link
    }

    @objc private func tick(_ link: CADisplayLink) {
      let now = link.targetTimestamp
      guard now > lastTick else { return }
      let interval = min(now - lastTick, 0.05)
      lastTick = now
      if var current = momentum {
        let moved = current.step(interval)
        momentum = current.isFinished ? nil : current
        scroll(by: moved, at: lastPanPoint, oneFinger: true)
        if momentum == nil, overscroll != .zero {
          springFrom = (overscroll, now)
        }
        view?.flashIndicator()
      } else if let spring = springFrom {
        let elapsed = now - spring.start
        overscroll = CGPoint(
          x: RemoteScrollPhysics.springBack(spring.overscroll.x, elapsed: elapsed),
          y: RemoteScrollPhysics.springBack(spring.overscroll.y, elapsed: elapsed))
        if overscroll == .zero { springFrom = nil }
        updateRubberBand()
        view?.relayout()
      }
      if momentum == nil, springFrom == nil {
        link.invalidate()
        displayLink = nil
      }
    }

    func stopMomentum() {
      momentum = nil
      displayLink?.invalidate()
      displayLink = nil
    }
  }

  extension RemoteTouchController: UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
    // MARK: Long press: select, then the edit menu

    @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
      guard let view, let store, store.canSendInput else { return }
      let location = recognizer.location(in: view)
      guard let point = css(location, clamped: true) else { return }
      switch recognizer.state {
      case .began:
        stopMomentum()
        dismissEditMenu()
        // The keyboard stays up while editing a field, as in Safari.
        if !view.keyboardProxy.isFirstResponder { view.becomeFirstResponder() }
        // A double click selects the word; holding the second click and moving extends the
        // selection by word, as Chromium does for a double-click drag.
        mouse(.move, point)
        mouse(.down, point, button: .left, clicks: 1, held: .leftButton)
        mouse(.up, point, button: .left, clicks: 1)
        mouse(.down, point, button: .left, clicks: 2, held: .leftButton)
      case .changed:
        mouse(.move, point, held: .leftButton)
      case .ended, .cancelled, .failed:
        mouse(.up, point, button: .left, clicks: 2)
        menuAnchor = location
        presentEditMenuSoon()
      default:
        break
      }
    }

    func presentEditMenuSoon() {
      pendingMenu?.cancel()
      pendingMenu = Task { [weak self] in
        do {
          try await Task.sleep(for: .milliseconds(250))
        } catch {
          return  // A newer touch came first.
        }
        self?.presentEditMenu()
      }
    }

    private func dismissEditMenu() {
      pendingMenu?.cancel()
      editMenu?.dismissMenu()
    }

    func presentEditMenu() {
      guard let view, let editMenu else { return }
      let anchor = selectionRect().map { CGPoint(x: $0.midX, y: $0.minY) } ?? menuAnchor
      guard let anchor else { return }
      if !view.isFirstResponder, !view.keyboardProxy.isFirstResponder {
        view.becomeFirstResponder()
      }
      editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: anchor))
    }

    private func selectionRect() -> CGRect? {
      guard let rect = store?.snapshot.selection?.rect, let geometry = view?.displayGeometry
      else { return nil }
      let origin = geometry.viewPoint(for: CGPoint(x: rect.x, y: rect.y))
      return CGRect(
        x: origin.x, y: origin.y, width: rect.width * geometry.scale,
        height: rect.height * geometry.scale)
    }

    func editMenuInteraction(
      _ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
      selectionRect()
        ?? CGRect(origin: configuration.sourcePoint, size: .zero).insetBy(dx: -1, dy: -1)
    }

    // MARK: Hover

    @objc func handleHover(_ recognizer: UIHoverGestureRecognizer) {
      // A pointer move in the middle of a touch gesture (a long press's double click, a drag)
      // would move the page's mouse away from the finger.
      let touching = [longPress, pan, pinch].contains {
        $0.state == .began || $0.state == .changed
      }
      guard !touching, let view, let point = css(recognizer.location(in: view), clamped: true)
      else { return }
      mouse(recognizer.state == .ended ? .leave : .move, point)
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
      let pair = Set([ObjectIdentifier(gestureRecognizer), ObjectIdentifier(other)])
      return pair == Set([ObjectIdentifier(pinch), ObjectIdentifier(pan)])
        || gestureRecognizer === hover || other === hover
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRequireFailureOf other: UIGestureRecognizer
    ) -> Bool {
      // Taps wait for a double tap only where double tap zooms (not in Mobile Size).
      if gestureRecognizer === tap, other === doubleTap {
        return store?.viewportMode.allowsDoubleTapZoom ?? true
      }
      // Panning waits until a long press is ruled out (the finger moved first).
      return gestureRecognizer === pan && other === longPress
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      if gestureRecognizer === doubleTap {
        return store?.viewportMode.allowsDoubleTapZoom ?? true
      }
      return true
    }
  }

  final class RemoteKeyboardProxy: UITextField {
    weak var owner: RemoteBrowserView?

    override init(frame: CGRect) {
      super.init(frame: frame)
      autocorrectionType = .no
      autocapitalizationType = .none
      spellCheckingType = .no
      smartQuotesType = .no
      smartDashesType = .no
      smartInsertDeleteType = .no
      textColor = .clear
      tintColor = .clear
      isAccessibilityElement = false
      accessibilityIdentifier = "remote-browser.keyboard"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      nil
    }

    override var canBecomeFirstResponder: Bool { true }

    override var hasText: Bool { true }

    override func insertText(_ text: String) {
      clearMarkedText()
      owner?.typeText(text)
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
      guard let markedText, !markedText.isEmpty else {
        cancelComposition()
        return
      }
      super.setMarkedText(markedText, selectedRange: selectedRange)
      owner?.store.send(
        ImeInput(
          op: .setComposition, text: markedText, selection: ImeRange(selectedRange),
          replacement: nil))
    }

    override func unmarkText() {
      guard markedTextRange != nil else { return }
      clearMarkedText()
      owner?.store.send(ImeInput(op: .finish, text: nil, selection: nil, replacement: nil))
    }

    func cancelComposition() {
      guard markedTextRange != nil else { return }
      clearMarkedText()
      owner?.store.send(ImeInput(op: .cancel, text: nil, selection: nil, replacement: nil))
    }

    private func clearMarkedText() {
      super.unmarkText()
      text = ""
    }

    override func deleteBackward() {
      guard let marked = markedTextRange, let composing = text(in: marked),
        let selection = selectedTextRange
      else {
        owner?.pressNamedKey("Backspace", hidUsage: 0x2A)
        return
      }
      let start = min(
        max(0, offset(from: marked.start, to: selection.start)), composing.utf16.count)
      let end = min(
        max(start, offset(from: marked.start, to: selection.end)), composing.utf16.count)
      guard let selected = Range(NSRange(location: start, length: end - start), in: composing),
        !selected.isEmpty || selected.lowerBound != composing.startIndex
      else { return }
      let lower =
        selected.isEmpty ? composing.index(before: selected.lowerBound) : selected.lowerBound
      setMarkedText(
        composing.replacingCharacters(in: lower..<selected.upperBound, with: ""),
        selectedRange: NSRange(location: lower.utf16Offset(in: composing), length: 0))
    }

    func configure(for mode: TextInputKind) -> Bool {
      let (type, returnKey): (UIKeyboardType, UIReturnKeyType) =
        switch mode {
        case .tel: (.phonePad, .default)
        case .url: (.URL, .go)
        case .email: (.emailAddress, .default)
        case .numeric: (.numberPad, .default)
        case .decimal: (.decimalPad, .default)
        case .search: (.webSearch, .search)
        case .text, .none: (.default, .default)
        }
      guard type != keyboardType || returnKey != returnKeyType else { return false }
      keyboardType = type
      returnKeyType = returnKey
      return true
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard owner?.sendKeys(presses, down: true) == true else {
        super.pressesBegan(presses, with: event)
        return
      }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard owner?.sendKeys(presses, down: false) == true else {
        super.pressesEnded(presses, with: event)
        return
      }
    }
  }
#endif
