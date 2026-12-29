#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore
  import UIKit

  final class RemoteTouchController: NSObject, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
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
    init(view: RemoteBrowserView, pinch: UIPinchGestureRecognizer = UIPinchGestureRecognizer(), pan: UIPanGestureRecognizer = UIPanGestureRecognizer(), longPress: UILongPressGestureRecognizer = UILongPressGestureRecognizer()) {
      (self.view, self.pinch, self.pan, self.longPress) = (view, pinch, pan, longPress)
      super.init()
      (doubleTap.numberOfTapsRequired, twoFingerTap.numberOfTouchesRequired, pan.maximumNumberOfTouches, pan.allowedScrollTypesMask, longPress.minimumPressDuration) = (2, 2, 2, .all, 0.45)
      for (recognizer, action): (UIGestureRecognizer, Selector) in [
        (tap, #selector(handleTap(_:))), (doubleTap, #selector(handleDoubleTap(_:))), (twoFingerTap, #selector(handleTwoFingerTap(_:))),
        (pinch, #selector(handlePinch(_:))), (pan, #selector(handlePan(_:))), (longPress, #selector(handleLongPress(_:))), (hover, #selector(handleHover(_:))),
      ] {
        recognizer.addTarget(self, action: action)
        recognizer.delegate = self
        view.addGestureRecognizer(recognizer)
      }
      let menu = UIEditMenuInteraction(delegate: self)
      view.addInteraction(menu)
      editMenu = menu
    }
    isolated deinit {
      pendingMenu?.cancel()
      scrollBarGrab?.cancel()
      stopMomentum()
    }
    func css(_ point: CGPoint, clamped: Bool = false) -> CGPoint? { view?.displayGeometry?.cssPoint(for: point, clamped: clamped) }
    var fit: CGRect { view?.geometry?.contentRect ?? .zero }
    var bounds: CGSize { view?.bounds.size ?? .zero }
    func mouse(_ kind: MouseKind, _ point: CGPoint, button: MouseButton? = nil, clicks: UInt8 = 1, held: RemoteModifiers = [], deltaX: Double = 0, deltaY: Double = 0) {
      store?.send(MouseInput(kind: kind, x: point.x, y: point.y, button: button, clicks: button == nil ? 0 : clicks, modifiers: held.rawValue, dx: deltaX, dy: deltaY))
    }
    private func click(_ point: CGPoint, button: MouseButton) {
      mouse(.move, point)
      mouse(.down, point, button: button, held: RemoteInputMapping.buttonBit(button))
      mouse(.up, point, button: button)
    }
    @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
      guard let view else { return }
      dismissEditMenu()
      view.lastTapAt = .now
      if !view.keyboardProxy.isFirstResponder { view.becomeFirstResponder() }
      if let point = css(recognizer.location(in: view)) { click(point, button: .left) }
    }
    @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
      guard let view else { return }
      view.zoom.toggle(at: recognizer.location(in: view), fit: fit, bounds: bounds)
      view.relayout(animated: true)
    }
    @objc func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
      if let view, let point = css(recognizer.location(in: view)) { click(point, button: .right) }
    }
    @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
      guard let view else { return }
      let anchor = recognizer.location(in: view)
      switch recognizer.state {
      case .began: stopMomentum()
      case .changed:
        view.zoom.zoom(by: recognizer.scale, anchor: anchor, fit: fit, bounds: bounds, elastic: true)
        recognizer.scale = 1
        view.relayout()
      case .ended, .cancelled, .failed:
        view.zoom.settle(anchor: anchor, fit: fit, bounds: bounds)
        view.relayout(animated: true)
      default: break
      }
    }
    @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
      guard let view else { return }
      let loc = recognizer.location(in: view)
      switch recognizer.state {
      case .began: panBegan(recognizer, at: loc)
      case .changed:
        let delta = recognizer.translation(in: view)
        recognizer.setTranslation(.zero, in: view)
        lastPanPoint = loc
        switch panMode {
        case .mouseDrag(armed: true): if let point = css(loc, clamped: true) { mouse(.move, point, held: .leftButton) }
        case .mouseDrag(armed: false): break
        case .scrub: scrub(to: loc)
        default: scroll(by: delta, at: loc, oneFinger: recognizer.numberOfTouches < 2)
        }
      case .ended, .cancelled, .failed: panEnded(recognizer, at: loc)
      default: break
      }
    }
    private func panEnded(_ recognizer: UIPanGestureRecognizer, at location: CGPoint) {
      switch exchange(&panMode, nil) {
      case .mouseDrag(let armed):
        scrollBarGrab?.cancel()
        if armed, let point = css(location, clamped: true) { mouse(.up, point, button: .left) }
      case .scrub: break
      default:
        let velocity = recognizer.velocity(in: view)
        if recognizer.state == .ended, hypot(velocity.x, velocity.y) > 60 { momentum = RemoteMomentum(velocity: velocity) }
        startTicking()
      }
    }
    private func panBegan(_ recognizer: UIPanGestureRecognizer, at location: CGPoint) {
      guard let view, let store else { return }
      stopMomentum()
      scrollBarGrab?.cancel()
      springFrom = nil
      let trans = recognizer.translation(in: view)
      let start = CGPoint(x: location.x - trans.x, y: location.y - trans.y)
      recognizer.setTranslation(.zero, in: view)
      (lastPanPoint, panMode) = (location, beginMode(at: start, store: store))
      if case .mouseDrag = panMode, let point = css(start, clamped: true) {
        mouse(.wheel, point, deltaY: 1)
        scrollBarGrab = Task { [weak self] in
          guard (try? await Task.sleep(for: .milliseconds(60))) != nil, let self, case .mouseDrag(armed: false) = panMode else { return }
          mouse(.move, point)
          mouse(.down, point, button: .left, held: .leftButton)
          panMode = .mouseDrag(armed: true)
          if let current = css(lastPanPoint, clamped: true) { mouse(.move, current, held: .leftButton) }
        }
      } else { scroll(by: trans, at: location, oneFinger: recognizer.numberOfTouches < 2) }
    }
    private func beginMode(at start: CGPoint, store: RemoteBrowserStore) -> PanMode {
      guard store.canSendInput, let view, let geo = view.displayGeometry, let point = geo.cssPoint(for: start) else { return .scroll }
      if store.viewportMode.hasPageScrollBars, RemoteTouchRegions.isOnScrollBar(css: point, viewport: geo.viewport, pointsPerCSS: geo.scale, scroll: store.snapshot.scroll) { return .mouseDrag(armed: false) }
      if store.viewportMode.isMobile, let metrics = store.snapshot.scroll, let ind = view.scrollIndicator, ind.grabs(start) {
        view.flashIndicator()
        return .scrub(indicator: ind, metrics: metrics, sent: 0)
      }
      return .scroll
    }
    private func scrub(to location: CGPoint) {
      guard case .scrub(let ind, let metrics, let sent) = panMode, let point = css(location, clamped: true) else { return }
      let delta = ind.scrollOffset(thumbCenterY: location.y, metrics: metrics) - (metrics.y + sent)
      guard abs(delta) >= 1 else { return }
      mouse(.wheel, point, deltaY: delta)
      panMode = .scrub(indicator: ind, metrics: metrics, sent: sent + delta)
      view?.flashIndicator()
    }
    private func scroll(by delta: CGPoint, at location: CGPoint, oneFinger: Bool) {
      guard let view, let store else { return }
      if pinch.state == .began || pinch.state == .changed {
        _ = view.zoom.pan(by: delta, fit: fit, bounds: bounds)
        view.relayout()
        return
      }
      let rem = oneFinger && view.zoom.isZoomed ? view.zoom.pan(by: delta, fit: fit, bounds: bounds) : delta
      if store.canSendInput, let geo = view.displayGeometry { scrollPage(by: absorbOverscroll(rem), at: location, geometry: geo) }
      updateRubberBand()
      view.relayout()
    }
    private func scrollPage(by movement: CGPoint, at location: CGPoint, geometry: RemoteViewportGeometry) {
      let edges = RemoteScrollPhysics.canScroll(by: movement, metrics: store?.snapshot.scroll)
      let wheel = CGPoint(x: edges.x ? movement.x : 0, y: edges.y ? movement.y : 0)
      let over = CGPoint(x: movement.x - wheel.x, y: movement.y - wheel.y)
      overscroll = CGPoint(x: overscroll.x + over.x, y: overscroll.y + over.y)
      if over.x != 0 { momentum?.stop(vertical: false) }
      if over.y != 0 { momentum?.stop(vertical: true) }
      guard wheel != .zero, let point = geometry.cssPoint(for: location, clamped: true) else { return }
      mouse(.wheel, point, deltaX: -geometry.cssLength(wheel.x), deltaY: -geometry.cssLength(wheel.y))
    }
    private func absorbOverscroll(_ delta: CGPoint) -> CGPoint {
      func axis(_ over: inout CGFloat, _ amount: CGFloat) -> CGFloat {
        guard over != 0, amount != 0, (over > 0) != (amount > 0) else { return amount }
        let taken = min(abs(over), abs(amount))
        over -= over > 0 ? taken : -taken
        return amount + (amount > 0 ? -taken : taken)
      }
      var (horiz, vert) = (overscroll.x, overscroll.y)
      let rest = CGPoint(x: axis(&horiz, delta.x), y: axis(&vert, delta.y))
      overscroll = CGPoint(x: horiz, y: vert)
      return rest
    }
    private func updateRubberBand() {
      view?.rubberBand = CGPoint(x: RemoteScrollPhysics.rubberBand(overscroll.x, dimension: bounds.width), y: RemoteScrollPhysics.rubberBand(overscroll.y, dimension: bounds.height))
    }
    private func startTicking() {
      if momentum == nil, overscroll != .zero { springFrom = (overscroll, CACurrentMediaTime()) }
      guard momentum != nil || springFrom != nil, displayLink == nil else { return }
      let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
      (link.preferredFrameRateRange, lastTick, displayLink) = (DisplayCadence.interactive, CACurrentMediaTime(), link)
      link.add(to: .main, forMode: .common)
    }
    @objc private func tick(_ link: CADisplayLink) {
      let now = link.targetTimestamp
      guard now > lastTick else { return }
      let interval = min(now - exchange(&lastTick, now), 0.05)
      if var current = momentum {
        let moved = current.step(interval)
        momentum = current.isFinished ? nil : current
        scroll(by: moved, at: lastPanPoint, oneFinger: true)
        if momentum == nil, overscroll != .zero { springFrom = (overscroll, now) }
        view?.flashIndicator()
      } else if let spring = springFrom {
        let elapsed = now - spring.start
        overscroll = CGPoint(x: RemoteScrollPhysics.springBack(spring.overscroll.x, elapsed: elapsed), y: RemoteScrollPhysics.springBack(spring.overscroll.y, elapsed: elapsed))
        if overscroll == .zero { springFrom = nil }
        updateRubberBand()
        view?.relayout()
      }
      if momentum == nil, springFrom == nil { exchange(&displayLink, nil)?.invalidate() }
    }
    func stopMomentum() {
      momentum = nil
      springFrom = nil
      exchange(&displayLink, nil)?.invalidate()
    }
    @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
      guard let view, let store, store.canSendInput else { return }
      let loc = recognizer.location(in: view)
      guard let point = css(loc, clamped: true) else { return }
      switch recognizer.state {
      case .began:
        stopMomentum()
        dismissEditMenu()
        if !view.keyboardProxy.isFirstResponder { view.becomeFirstResponder() }
        click(point, button: .left)
        mouse(.down, point, button: .left, clicks: 2, held: .leftButton)
      case .changed: mouse(.move, point, held: .leftButton)
      case .ended, .cancelled, .failed:
        mouse(.up, point, button: .left, clicks: 2)
        menuAnchor = loc
        presentEditMenuSoon()
      default: break
      }
    }
    func presentEditMenuSoon() {
      pendingMenu?.cancel()
      pendingMenu = Task { [weak self] in if (try? await Task.sleep(for: .milliseconds(250))) != nil { self?.presentEditMenu() } }
    }
    private func dismissEditMenu() {
      pendingMenu?.cancel()
      editMenu?.dismissMenu()
    }
    func presentEditMenu() {
      guard let view, let editMenu, let anchor = selectionRect().map({ CGPoint(x: $0.midX, y: $0.minY) }) ?? menuAnchor else { return }
      if !view.isFirstResponder, !view.keyboardProxy.isFirstResponder { view.becomeFirstResponder() }
      editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: anchor))
    }
    private func selectionRect() -> CGRect? {
      guard let rect = store?.snapshot.selection?.rect, let geo = view?.displayGeometry else { return nil }
      return CGRect(origin: geo.viewPoint(for: CGPoint(x: rect.x, y: rect.y)), size: CGSize(width: rect.width * geo.scale, height: rect.height * geo.scale))
    }
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
      selectionRect() ?? CGRect(origin: configuration.sourcePoint, size: .zero).insetBy(dx: -1, dy: -1)
    }
    @objc func handleHover(_ recognizer: UIHoverGestureRecognizer) {
      guard ![longPress, pan, pinch].contains(where: { $0.state == .began || $0.state == .changed }),
        let view, let point = css(recognizer.location(in: view), clamped: true) else { return }
      mouse(recognizer.state == .ended ? .leave : .move, point)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
      Set([ObjectIdentifier(gestureRecognizer), ObjectIdentifier(other)]) == Set([ObjectIdentifier(pinch), ObjectIdentifier(pan)]) || gestureRecognizer === hover || other === hover
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
      gestureRecognizer === tap && other === doubleTap ? (store?.viewportMode.allowsDoubleTapZoom ?? true) : (gestureRecognizer === pan && other === longPress)
    }
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      gestureRecognizer === doubleTap ? (store?.viewportMode.allowsDoubleTapZoom ?? true) : true
    }
  }
  final class RemoteKeyboardProxy: UITextField {
    weak var owner: RemoteBrowserView?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (autocorrectionType, autocapitalizationType, spellCheckingType, smartQuotesType, smartDashesType, smartInsertDeleteType, textColor, tintColor, isAccessibilityElement, accessibilityIdentifier) = (
        .no, .none, .no, .no, .no, .no, .clear, .clear, false, "remote-browser.keyboard")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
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
      owner?.store.send(ImeInput(op: .setComposition, text: markedText, selection: ImeRange(selectedRange), replacement: nil))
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
      guard let marked = markedTextRange, let composing = text(in: marked), let sel = selectedTextRange else {
        owner?.pressNamedKey("Backspace", hidUsage: 0x2A)
        return
      }
      let start = min(max(0, offset(from: marked.start, to: sel.start)), composing.utf16.count)
      let end = min(max(start, offset(from: marked.start, to: sel.end)), composing.utf16.count)
      guard let selected = Range(NSRange(location: start, length: end - start), in: composing), !selected.isEmpty || selected.lowerBound != composing.startIndex else { return }
      let lower = selected.isEmpty ? composing.index(before: selected.lowerBound) : selected.lowerBound
      setMarkedText(composing.replacingCharacters(in: lower..<selected.upperBound, with: ""), selectedRange: NSRange(location: lower.utf16Offset(in: composing), length: 0))
    }
    func configure(for mode: TextInputKind) -> Bool {
      let map: [TextInputKind: (UIKeyboardType, UIReturnKeyType)] = [
        .tel: (.phonePad, .default), .url: (.URL, .go), .email: (.emailAddress, .default),
        .numeric: (.numberPad, .default), .decimal: (.decimalPad, .default), .search: (.webSearch, .search),
      ]
      let (type, returnKey) = map[mode] ?? (.default, .default)
      guard type != keyboardType || returnKey != returnKeyType else { return false }
      (keyboardType, returnKeyType) = (type, returnKey)
      return true
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) { if owner?.sendKeys(presses, down: true) != true { super.pressesBegan(presses, with: event) } }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { if owner?.sendKeys(presses, down: false) != true { super.pressesEnded(presses, with: event) } }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { if owner?.sendKeys(presses, down: false) != true { super.pressesCancelled(presses, with: event) } }
  }
#endif
