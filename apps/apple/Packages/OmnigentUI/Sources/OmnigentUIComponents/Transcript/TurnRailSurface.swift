import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TurnRailScroll = TurnRailMacScroll
  typealias TurnRailLabel = NSTextField
#else
  import UIKit
  typealias TurnRailScroll = TurnRailMobileScroll
  typealias TurnRailLabel = UILabel
#endif

/// The scrollable gutter and a non-interactive preview beside it.
final class TurnRailSurface: LoopingPlatformView {
  private var scroll: TurnRailScroll?
  private let pointer = TurnRailPointer()
  private var rail: TurnRail?
  private var environment = NativeViewContext()
  private var preview: TurnRailPreview?
  #if os(macOS)
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    isHidden = true
    pointer.changed = { [weak self] in
      self?.refreshTicks()
      self?.refreshPreview()
    }
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("turn-rail")
    #else
      accessibilityIdentifier = "turn-rail"
      accessibilityContainerType = .list
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func mount(_ next: TurnRail, in parent: LoopingPlatformView, environment: NativeViewContext) {
    guard environment.layoutWidth == .regular else {
      if rail != nil {
        detach()
        removeFromSuperview()
      }
      return
    }
    #if os(macOS)
      if unsafe superview == nil { parent.addSubview(self, positioned: .below, relativeTo: nil) }
    #else
      if superview == nil { parent.insertSubview(self, at: 0) }
    #endif
    if frame != parent.bounds { frame = parent.bounds }
    show(next, environment: environment)
  }

  func show(_ next: TurnRail, environment: NativeViewContext) {
    if rail?.model !== next.model { detach() }
    rail = next
    next.model.surface = self
    self.environment = environment
    let title = String(localized: "Turns", locale: environment.locale)
    #if os(macOS)
      setAccessibilityLabel(title)
    #else
      accessibilityLabel = title
    #endif
    refreshTurns()
  }

  func refreshTurns() {
    guard let rail, rail.model.turns.count >= 2 else {
      clear()
      return
    }
    if scroll == nil {
      let scroll = TurnRailScroll()
      self.scroll = scroll
      addSubview(scroll)
      #if os(iOS)
        scroll.addGestureRecognizer(
          UIHoverGestureRecognizer(target: self, action: #selector(hover)))
      #endif
    }
    isHidden = false
    fitGutter()
    refreshTicks()
    refreshPreview()
  }

  func detach() {
    if rail?.model.surface === self { rail?.model.surface = nil }
    rail = nil
    clear()
  }

  private func clear() {
    guard let scroll else { return }
    isHidden = true
    self.scroll = nil
    scroll.removeFromSuperview()
    #if os(macOS)
      if let tracking { removeTrackingArea(tracking) }
      tracking = nil
    #endif
    pointer.move(to: nil)
    pointer.scrolled(to: 0)
    preview?.removeFromSuperview()
    preview = nil
  }

  private var hoveredTurn: TranscriptTurn? {
    guard let hit = pointer.hit, let turns = rail?.model.turns, turns.indices.contains(hit.index)
    else { return nil }
    return turns[hit.index]
  }

  func refreshTicks() {
    guard let rail, let scroll else { return }
    let model = rail.model
    let content = TurnRailContent(
      turns: model.turns, indices: model.indices, activeID: model.activeID,
      hoveredID: hoveredTurn?.id, jump: rail.jump, offsetChanged: pointer.scrolled,
      loadOlder: rail.loadOlder)
    #if os(macOS)
      scroll.show(content, enabled: environment.isEnabled)
    #else
      scroll.show(
        content, enabled: environment.isEnabled, reduceMotion: environment.accessibilityReduceMotion
      )
    #endif
  }

  func refreshPreview() {
    guard let turn = hoveredTurn, let rail else {
      preview?.isHidden = true
      return
    }
    let card = preview ?? TurnRailPreview(frame: .zero)
    if preview == nil { addSubview(card) }
    preview = card
    card.show(turn.text, response: rail.preview(turn.id), environment: environment)
    card.isHidden = false
    positionPreview()
  }

  private var rtl: Bool { environment.layoutDirection == .rightToLeft }

  private func fitGutter() {
    guard let scroll, let rail else { return }
    let width = min(bounds.width, TurnRail.width)
    let height = min(bounds.height, rail.height)
    let frame = CGRect(
      x: rtl ? bounds.width - width : 0, y: (bounds.height - height) / 2,
      width: width, height: height)
    if scroll.frame != frame {
      scroll.frame = frame
      #if os(macOS)
        updateBand()
      #endif
    }
    positionPreview()
  }

  private func positionPreview() {
    guard let scroll, let preview, !preview.isHidden, let hit = pointer.hit else { return }
    let inset: CGFloat = 32
    let width = max(0, min(bounds.width - inset, 320))
    let height = preview.height(at: width)
    let frame = CGRect(
      x: rtl ? bounds.width - inset - width : inset,
      y: scroll.frame.minY + hit.centerY - height / 2, width: width,
      height: height)
    if preview.frame != frame { preview.frame = frame }
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      fitGutter()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let scroll, !isHiddenOrHasHiddenAncestor else { return nil }
      return unsafe scroll.hitTest(convert(point, from: superview))
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      updateBand()
    }

    private func updateBand() {
      guard let scroll, scroll.frame != tracking?.rect else { return }
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: scroll.frame, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp],
        owner: self)
      tracking = area
      addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
      guard let scroll else { return }
      let point = convert(event.locationInWindow, from: nil)
      pointer.move(to: scroll.frame.contains(point) ? point.y - scroll.frame.minY : nil)
    }

    override func mouseExited(with event: NSEvent) { pointer.move(to: nil) }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      fitGutter()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      scroll?.frame.contains(point) == true
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      guard let scroll else { return }
      let inside = gesture.state == .began || gesture.state == .changed
      pointer.move(to: inside ? gesture.location(in: scroll).y : nil)
    }
  #endif
}

private final class TurnRailPreview: LoopingPlatformView {
  private let question = makeLabel(lines: 2)
  private let answer = makeLabel(lines: 3)
  private var content: Content?
  private var size: CGSize?

  private struct Content: Equatable {
    let text: String
    let response: String
    let regular: PlatformFont
    let medium: PlatformFont
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(question)
    addSubview(answer)
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(false)
      setAccessibilityChildren([])
      guard let layer else { return }
    #else
      accessibilityElementsHidden = true
      isUserInteractionEnabled = false
    #endif
    layer.cornerRadius = Theme.Radius.medium
    layer.borderWidth = 1
    layer.shadowOpacity = 0.12
    layer.shadowOffset = CGSize(width: 0, height: 2)
    layer.shadowRadius = 8
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private static func makeLabel(lines: Int) -> TurnRailLabel {
    #if os(macOS)
      let label = NSTextField(wrappingLabelWithString: "")
      label.maximumNumberOfLines = lines
      label.cell?.truncatesLastVisibleLine = true
      label.setAccessibilityElement(false)
    #else
      let label = UILabel()
      label.numberOfLines = lines
    #endif
    return label
  }

  func show(_ text: String, response: String, environment: NativeViewContext) {
    let context = environment
    let next = Content(
      text: text.isEmpty ? String(localized: "(no text)", locale: environment.locale) : text,
      response: response, regular: context.font(.callout),
      medium: context.font(.callout, weight: .medium))
    #if os(macOS)
      layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
      layer?.borderColor = NSColor.separatorColor.cgColor
      question.textColor = .labelColor
      answer.textColor = .secondaryLabelColor
    #else
      backgroundColor = .systemBackground
      layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
      answer.textColor = .secondaryLabel
    #endif
    guard content != next else { return }
    content = next
    size = nil
    question.font = next.medium
    answer.font = next.regular
    answer.isHidden = response.isEmpty
    #if os(macOS)
      question.stringValue = next.text
      answer.stringValue = response
    #else
      question.text = next.text
      answer.text = response
    #endif
  }

  func height(at width: CGFloat) -> CGFloat {
    if let size, size.width == width { return size.height }
    let inset = Theme.Spacing.medium
    let padding = Theme.Spacing.small
    let available = CGSize(width: max(0, width - 2 * inset), height: .greatestFiniteMagnitude)
    var bottom = padding
    for label in [question, answer] where !label.isHidden {
      #if os(macOS)
        let measured =
          label.cell?.cellSize(forBounds: CGRect(origin: .zero, size: available)) ?? .zero
      #else
        let measured = label.sizeThatFits(available)
      #endif
      if label === answer { bottom += Theme.Spacing.extraSmall }
      label.frame = CGRect(
        x: inset, y: bottom, width: available.width, height: ceil(measured.height))
      bottom = label.frame.maxY
    }
    size = CGSize(width: width, height: bottom + padding)
    return bottom + padding
  }
}
