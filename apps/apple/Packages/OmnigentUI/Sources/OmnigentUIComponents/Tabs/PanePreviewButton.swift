import SwiftUI

#if os(macOS)
  import AppKit
  typealias PanePreviewButtonBase = MacPressButton
#else
  import UIKit
  typealias PanePreviewButtonBase = TouchPrimaryActionButton
#endif

/// A keyboard- and VoiceOver-accessible pane target that also tracks a drag within the map.
final class PanePreviewButton: PanePreviewButtonBase {
  let key: String
  private weak var owner: PanePreviewView?
  private var presentation: Presentation?
  #if os(macOS)
    private var pressedAt: CGPoint?
    private var dragging = false
  #endif

  init(key: String, owner: PanePreviewView) {
    self.key = key
    self.owner = owner
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      isBordered = false
      alignment = .center
      cell?.wraps = true
      target = self
      action = #selector(activate)
      setAccessibilityIdentifier("arrange-pane-\(key)")
    #else
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
      titleLabel?.numberOfLines = 2
      titleLabel?.textAlignment = .center
      accessibilityIdentifier = "arrange-pane-\(key)"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func activate() { owner?.activate(key) }

  struct Style: Equatable {
    let primary: Color.Resolved
    let secondary: Color.Resolved
    let accent: Color.Resolved
    let badgeFill: Color.Resolved
    let fontSize: CGFloat
    let badgeSize: CGFloat
    let bold: Bool
    let locale: Locale

    init(_ environment: EnvironmentValues) {
      primary = Color.primary.resolve(in: environment)
      secondary = Color.secondary.resolve(in: environment)
      accent = Color.accentColor.resolve(in: environment)
      badgeFill = Color.secondary.opacity(0.12).resolve(in: environment)
      bold = environment.legibilityWeight == .bold
      locale = environment.locale
      #if os(macOS)
        fontSize = NSFont.preferredFont(forTextStyle: .callout).pointSize
        badgeSize = NSFont.preferredFont(forTextStyle: .caption2).pointSize
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
        fontSize = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
        badgeSize = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits).pointSize
      #endif
    }
  }

  private struct Presentation: Equatable {
    let title: String
    let number: Int?
    let selected: Bool
    let style: Style

    var label: NSAttributedString {
      let primary = PlatformColor(Color(style.primary))
      let text = NSMutableAttributedString(string: "")
      if let number {
        text.append(
          NSAttributedString(
            string: " \(number) ",
            attributes: [
              .font: PlatformFont.monospacedDigitSystemFont(
                ofSize: style.badgeSize, weight: .semibold),
              .foregroundColor: primary, .backgroundColor: PlatformColor(Color(style.badgeFill)),
            ]))
        text.append(NSAttributedString(string: " "))
      }
      text.append(
        NSAttributedString(
          string: title,
          attributes: [
            .foregroundColor: primary,
            .font: PlatformFont.systemFont(
              ofSize: style.fontSize, weight: selected || style.bold ? .semibold : .regular),
          ]))
      return text
    }
  }

  func show(title: String, number: Int?, selected: Bool, style: Style) {
    let next = Presentation(title: title, number: number, selected: selected, style: style)
    guard next != presentation else { return }
    presentation = next
    let color = (selected ? style.accent : style.secondary).cgColor
    let surface: CALayer? = layer
    surface?.cornerRadius = 5
    surface?.borderWidth = 1
    surface?.borderColor = color.copy(alpha: selected ? 1 : 0.35)
    surface?.backgroundColor = color.copy(alpha: selected ? 0.13 : 0.09)
    let accessibility =
      number.map {
        let pane = String(localized: "Pane \($0)", locale: style.locale)
        return "\(pane), \(title)"
      } ?? title
    #if os(macOS)
      attributedTitle = next.label
      setAccessibilityLabel(accessibility)
      setAccessibilitySelected(selected)
      toolTip = title
    #else
      setAttributedTitle(next.label, for: .normal)
      accessibilityLabel = accessibility
      accessibilityTraits = selected ? [.button, .selected] : .button
    #endif
  }

  #if os(macOS)
    override func mouseDown(with event: NSEvent) {
      pressedAt = event.locationInWindow
      dragging = false
      highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let start = pressedAt, let owner else { return }
      let point = event.locationInWindow
      if !dragging && hypot(point.x - start.x, point.y - start.y) >= 4 {
        dragging = true
        highlight(false)
      }
      if dragging { owner.drag(key, to: owner.convert(point, from: nil), commit: false) }
    }

    override func mouseUp(with event: NSEvent) {
      guard pressedAt != nil, let owner else { return }
      pressedAt = nil
      highlight(false)
      let point = event.locationInWindow
      if dragging {
        dragging = false
        owner.drag(key, to: owner.convert(point, from: nil), commit: true)
      } else if bounds.contains(convert(point, from: nil)) {
        activate()
      }
    }

    override func cancelOperation(_ sender: Any?) {
      pressedAt = nil
      dragging = false
      highlight(false)
      owner?.endDrag()
    }
  #else
    @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
      guard let owner else { return }
      switch recognizer.state {
      case .began, .changed: owner.drag(key, to: recognizer.location(in: owner), commit: false)
      case .ended: owner.drag(key, to: recognizer.location(in: owner), commit: true)
      default: owner.endDrag()
      }
    }
  #endif
}
