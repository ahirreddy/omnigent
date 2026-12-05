#if os(macOS)
  import AppKit
  import SwiftUI

  /// The label and value share one accessibility element. The copy button and selectable failure retain native focus.
  final class MacSessionFactRow: NSView {
    let factID: String
    private let titleField = NSTextField(wrappingLabelWithString: "")
    private let valueField = NSTextField(wrappingLabelWithString: "")
    private var icon: NSImageView?
    private var copyButton: MacToolCopyButton?
    private var fact: SessionInspectorFact?
    private var resolvedTint: NSColor?
    private var iconWidth: CGFloat = 0
    private var rtl = false
    var firstInGroup = false {
      didSet {
        if oldValue != firstInGroup {
          measured = nil
          needsLayout = true
        }
      }
    }
    var lastInGroup = false {
      didSet {
        if oldValue != lastInGroup {
          measured = nil
          needsLayout = true
        }
      }
    }
    var showsSeparator = false {
      didSet { if oldValue != showsSeparator { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }

    init(id: String) {
      factID = id
      super.init(frame: .zero)
      addSubview(titleField)
      addSubview(valueField)
      valueField.isSelectable = true
      titleField.setAccessibilityElement(false)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: SessionInspectorFact, font: NSFont, environment: EnvironmentValues) -> Bool {
      let direction = environment.layoutDirection == .rightToLeft
      let valueFont =
        next.face == .sessionID
        ? Theme.codeFont.resolve(in: environment.fontResolutionContext).ctFont as NSFont : font
      let tint: NSColor?
      switch next.face {
      case .dot(let color): tint = NSColor(color.resolve(in: environment))
      case .status(let status): tint = NSColor(status.tint.resolve(in: environment))
      case .failure: tint = NSColor(Theme.failure.resolve(in: environment))
      default: tint = nil
      }
      guard
        fact != next || titleField.font != font || valueField.font != valueFont || rtl != direction
          || resolvedTint != tint
      else { return false }
      measured = nil
      fact = next
      rtl = direction
      resolvedTint = tint
      titleField.font = font
      valueField.font = valueFont
      titleField.alignment = rtl ? .right : .left
      valueField.alignment = rtl ? .left : .right
      titleField.stringValue = next.title
      if valueField.stringValue != next.value { valueField.stringValue = next.value }
      updateFace(next, tint: tint)
      let independent = next.face == .sessionID || next.face == .failure
      setAccessibilityRole(independent ? .group : .staticText)
      setAccessibilityLabel(next.title)
      setAccessibilityValue(independent ? nil : next.value)
      valueField.setAccessibilityElement(independent)
      if independent {
        let children: [NSView] = [valueField] + [copyButton].compactMap { $0 }
        setAccessibilityChildren(children)
        setAccessibilityChildrenInNavigationOrder(children)
      }
      needsLayout = true
      return true
    }

    private func updateFace(_ next: SessionInspectorFact, tint: NSColor?) {
      var valueColor = NSColor.secondaryLabelColor
      switch next.face {
      case .status(let status):
        showIcon(
          .init(systemSymbolName: status.systemImage, accessibilityDescription: nil), width: 14,
          tint: tint)
        valueColor = tint ?? valueColor
      case .dot:
        showIcon(
          .init(systemSymbolName: "circle.fill", accessibilityDescription: nil), width: 7,
          tint: tint)
      case .harness(let harness):
        showIcon(Self.monogram(HarnessAppearance(harness: harness)), width: 16, tint: nil)
      case .failure:
        valueColor = tint ?? valueColor
      case .sessionID:
        valueField.maximumNumberOfLines = 1
        valueField.lineBreakMode = .byTruncatingMiddle
        if copyButton == nil {
          let copy = MacToolCopyButton()
          copy.setAccessibilityElement(true)
          copy.setAccessibilityRole(.button)
          copy.setAccessibilityChildren([])
          addSubview(copy)
          copyButton = copy
        }
        copyButton?.show(label: String(localized: "Copy session ID"), enabled: true) { next.value }
      case .text: break
      }
      valueField.textColor = valueColor
    }

    private func showIcon(_ image: NSImage?, width: CGFloat, tint: NSColor?) {
      let view = icon ?? NSImageView()
      if icon == nil {
        addSubview(view)
        view.setAccessibilityElement(false)
        icon = view
      }
      iconWidth = width
      view.image = image
      view.contentTintColor = tint
      view.imageScaling = .scaleProportionallyUpOrDown
    }

    private static func monogram(_ appearance: HarnessAppearance) -> NSImage {
      NSImage(size: CGSize(width: 16, height: 16), flipped: false) { bounds in
        let shape = NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
        var ink = NSColor.white
        if appearance.usesCodexGradient {
          NSGradient(colors: HarnessAppearance.codexGradient.map { NSColor($0) })?.draw(
            in: shape, angle: -90)
        } else if let tint = appearance.tint {
          NSColor(tint).setFill()
          shape.fill()
        } else {
          ink = .labelColor
          NSColor.secondaryLabelColor.withAlphaComponent(0.6).setStroke()
          shape.stroke()
        }
        let text = NSAttributedString(
          string: appearance.monogram,
          attributes: [
            .font: NSFont.systemFont(ofSize: 8, weight: .bold), .foregroundColor: ink,
          ])
        let size = text.size()
        text.draw(
          at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
        return true
      }
    }

    private struct Layout {
      var title = CGRect.zero
      var value = CGRect.zero
      var icon = CGRect.zero
      var copy = CGRect.zero
      var height: CGFloat = 0
    }

    private func textSize(_ field: NSTextField, maxWidth: CGFloat) -> CGSize {
      let font = field.font ?? .systemFont(ofSize: NSFont.systemFontSize)
      let limit = max(1, maxWidth - 4)
      let text = field.stringValue
      let attributes: [NSAttributedString.Key: Any] = [.font: font]
      let natural = text.size(withAttributes: attributes)
      let wraps = field.maximumNumberOfLines != 1 && natural.width > limit
      let rect =
        wraps
        ? text.boundingRect(
          with: CGSize(width: limit, height: .greatestFiniteMagnitude),
          options: [.usesFontLeading, .usesLineFragmentOrigin], attributes: attributes)
        : CGRect(origin: .zero, size: natural)
      return CGSize(
        width: min(maxWidth, ceil(rect.width) + 4), height: ceil(max(natural.height, rect.height)))
    }

    private func geometry(_ width: CGFloat) -> Layout {
      let width = max(1, width)
      let title = textSize(titleField, maxWidth: width)
      let copyWidth = copyButton == nil ? 0 : Theme.Control.target + Theme.Spacing.extraSmall
      let iconInset = iconWidth == 0 ? 0 : iconWidth + Theme.Spacing.extraSmall
      let available = max(1, width - copyWidth - iconInset)
      let natural = textSize(valueField, maxWidth: available)
      let stacked =
        copyButton == nil && title.width + Theme.Spacing.small + natural.width > available
      let titleWidth = stacked ? title.width : min(title.width, max(1, width * 0.5))
      let value = textSize(
        valueField,
        maxWidth: stacked
          ? available
          : max(1, available - titleWidth - Theme.Spacing.small))
      let header = textSize(titleField, maxWidth: titleWidth)
      let middle =
        stacked
        ? header.height + Theme.Spacing.small + value.height : max(header.height, value.height)
      // The surrounding grouped Form already supplies the outside ten points on each edge.
      let inset: CGFloat = 10
      let top = firstInGroup ? 0 : inset
      let bottom = lastInGroup ? 0 : inset
      let content =
        copyButton == nil
        ? middle + (iconWidth == 7 || iconWidth == 16 ? 2 : 0) + 1
        : max(middle, Theme.Control.target - 4)
      let height = top + content + bottom
      func piece(_ leading: CGFloat, y top: CGFloat, width length: CGFloat, height: CGFloat)
        -> CGRect
      {
        CGRect(
          x: rtl ? width - leading - length : leading, y: floor(top), width: length, height: height)
      }
      func centered(_ size: CGFloat) -> CGFloat { top + (content - size) / 2 }
      let valueY = stacked ? top + header.height + Theme.Spacing.small : centered(value.height)
      let end = width - copyWidth
      var result = Layout()
      result.height = height
      result.title = piece(
        0, y: stacked ? top : centered(header.height), width: titleWidth, height: header.height)
      result.value = piece(end - value.width, y: valueY, width: value.width, height: value.height)
      result.icon = piece(
        end - value.width - iconInset, y: valueY + (value.height - iconWidth) / 2,
        width: iconWidth, height: iconWidth)
      result.copy = piece(
        width - Theme.Control.target, y: centered(Theme.Control.target) - 2,
        width: Theme.Control.target, height: Theme.Control.target)
      return result
    }

    private var measured: (width: CGFloat, layout: Layout)?
    private func layout(at width: CGFloat) -> Layout {
      if let measured, measured.width == width { return measured.layout }
      let layout = geometry(width)
      measured = (width, layout)
      return layout
    }

    func height(at width: CGFloat) -> CGFloat { layout(at: width).height }

    override func layout() {
      super.layout()
      let row = layout(at: bounds.width)
      titleField.frame = row.title
      valueField.frame = row.value
      icon?.frame = row.icon
      copyButton?.frame = row.copy
    }

    override func draw(_ dirtyRect: CGRect) {
      super.draw(dirtyRect)
      if showsSeparator {
        NSColor.separatorColor.setFill()
        CGRect(
          x: 0, y: bounds.height - 1, width: bounds.width,
          height: 1 / (unsafe window?.backingScaleFactor ?? 1)
        ).fill()
      }
    }
  }
#endif
