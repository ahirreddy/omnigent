import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Card content stays in board units while its frame scales in scroll coordinates.
final class CanvasCardView: NativeLayoutView {
  weak var board: CanvasBoardSurface?
  private(set) var card: CanvasCard?
  private let column = NativeStack(
    spacing: Theme.Spacing.extraSmall,
    insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium))
  private var link: ContentAction?
  private var style: Style?
  #if os(macOS)
    private var start: CGPoint?
  #endif

  private struct Style: Equatable {
    let selected: Bool
    let enabled: Bool
    let dark: Bool
    let accent: NativeColor
    let font: NativeFont
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(column)
    #if os(macOS)
      wantsLayer = true
      focusRingType = .exterior
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
    #else
      isAccessibilityElement = true
      let tap = UITapGestureRecognizer(target: self, action: #selector(selectCard))
      tap.delegate = self
      addGestureRecognizer(tap)
    #endif
  }

  func show(_ card: CanvasCard, selected: Bool, in context: NativeViewContext) {
    let next = Style(
      selected: selected, enabled: context.isEnabled, dark: context.isDark,
      accent: context.controlAccent, font: context.font(.headline))
    guard self.card != card || style != next else { return }
    self.card = card
    style = next
    column.reset()
    column.backdrop = ThemeBackdrop(
      .card(stroke: selected ? .accent : .border),
      in: context, radius: Theme.Radius.medium)
    let title = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    title.append(badge(card, in: context))
    let label = contentLabel(card.title, font: next.font, lines: 1)
    label.explain(card.title)
    title.append(label, share: 1)
    column.append(title)
    column.append(
      contentLabel(card.state.label, font: context.font(.caption1), color: .secondaryText))
    column.append(detail(card.workspace, symbol: "folder", in: context))
    if let branch = card.branch {
      column.append(detail(branch, symbol: "arrow.triangle.branch", in: context))
    }
    #if os(iOS)
      accessibilityCustomActions = nil
    #endif
    link = card.pullRequest.map { makeLink($0, in: context) }
    if let link { column.append(link) }
    describeContent("\(card.title). \(card.state.label). \(card.workspace)")
    identify("canvas-card-\(card.id)")
    #if os(macOS)
      setAccessibilitySelected(selected)
      layer?.borderWidth = selected ? 2 : 0
      layer?.borderColor = next.accent.cgColor
      layer?.cornerRadius = Theme.Radius.medium
    #else
      accessibilityTraits = selected ? [.button, .selected] : [.button]
      layer.borderWidth = selected ? 2 : 0
      layer.borderColor = next.accent.cgColor
      layer.cornerRadius = Theme.Radius.medium
    #endif
  }

  func position(at frame: CGRect, zoom: CGFloat) {
    let size = CGSize(width: CanvasGeometry.cardWidth, height: CanvasGeometry.cardHeight)
    #if os(macOS)
      place(in: frame)
      if bounds.size != size { setBoundsSize(size) }
    #else
      if bounds.size != size { bounds.size = size }
      let scale = CGAffineTransform(scaleX: zoom, y: zoom)
      if transform != scale { transform = scale }
      center = CGPoint(x: frame.midX, y: frame.midY)
    #endif
  }

  private func makeLink(_ request: CanvasPullRequest, in context: NativeViewContext)
    -> ContentAction
  {
    let button = ContentAction(
      request.text, symbol: "arrow.triangle.pull", in: context
    ) { [weak self] in
      guard let self, let url = card?.pullRequest?.url else { return }
      board?.openLink(url)
    }
    button.identify("canvas-card-pull-request")
    button.explain(request.tooltip)
    button.describeContent(request.accessibilityLabel)
    #if os(macOS)
      button.alignment = .natural
      button.font = context.font(.caption1, weight: .medium)
      button.lineBreakMode = .byTruncatingTail
      button.contentTintColor = Theme.link.resolve(in: context)
    #else
      button.configuration?.titleLineBreakMode = .byTruncatingTail
      button.configuration?.contentInsets = .zero
      button.configuration?.attributedTitle = AttributedString(
        request.text,
        attributes: AttributeContainer().font(context.font(.caption1, weight: .medium)))
      button.contentHorizontalAlignment = .leading
      button.tintColor = Theme.link.resolve(in: context)
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: request.accessibilityLabel) { [weak button] _ in
          guard let button else { return false }
          button.invoke()
          return true
        }
      ]
    #endif
    return button
  }

  private func badge(_ card: CanvasCard, in context: NativeViewContext) -> NativeView {
    switch card.state {
    case .needsYou: return NeedsYouCapsule(requests: card.requests).makeView(in: context)
    case .running: return inspectorSpinner(compact: true)
    case .failed:
      return contentIcon("exclamationmark.circle", color: Theme.failure.resolve(in: context))
    case .unread, .idle:
      let tint = card.state == .unread ? Theme.unread : Theme.secondary
      return SizedContent(
        ThemeBackdrop(.card(tint: tint), in: context, radius: 4), width: 8, height: 8)
    }
  }

  private func detail(_ text: String, symbol: String, in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    let size = context.font(.caption1).pointSize
    row.append(contentIcon(symbol, size: size))
    let label = contentLabel(
      text, font: .monospacedSystemFont(ofSize: size, weight: .regular),
      color: .secondaryText, lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    row.append(label, share: 1)
    row.explain(text)
    return row
  }

  @objc private func selectCard() {
    if let card { board?.select(card.id) }
  }

  #if os(macOS)
    override var acceptsFirstResponder: Bool { true }

    override func accessibilityPerformPress() -> Bool {
      selectCard()
      return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      if let link, hit === link || hit.isDescendant(of: link) { return hit }
      return self
    }

    override func keyDown(with event: NSEvent) {
      switch event.keyCode {
      case 36, 49, 76: selectCard()
      default: super.keyDown(with: event)
      }
    }

    override func mouseDown(with event: NSEvent) {
      _ = unsafe window?.makeFirstResponder(self)
      start = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
      guard let delta = movement(event), let card else { return }
      board?.drag(card, delta: delta, ended: false)
    }

    override func mouseUp(with event: NSEvent) {
      defer { start = nil }
      guard start != nil, let card else { return }
      if let delta = movement(event) {
        board?.drag(card, delta: delta, ended: true)
      } else if board?.dragging == card.id {
        board?.drag(card, delta: .zero, ended: true)
      } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
        selectCard()
      }
    }

    private func movement(_ event: NSEvent) -> CGSize? {
      guard let start else { return nil }
      let point = event.locationInWindow
      let delta = CGSize(width: point.x - start.x, height: start.y - point.y)
      return hypot(delta.width, delta.height) >= 3 ? delta : nil
    }
  #else
    override var canBecomeFocused: Bool { true }
    override func accessibilityActivate() -> Bool {
      selectCard()
      return true
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if presses.contains(where: {
        $0.type == .select || $0.key?.keyCode == .keyboardReturnOrEnter
          || $0.key?.keyCode == .keyboardSpacebar
      }) {
        selectCard()
      } else {
        super.pressesEnded(presses, with: event)
      }
    }
  #endif
}

#if os(iOS)
  extension CanvasCardView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch)
      -> Bool
    {
      guard let link else { return true }
      return touch.view?.isDescendant(of: link) != true
    }
  }
#endif
