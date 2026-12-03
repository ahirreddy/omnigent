#if os(macOS)
  import AppKit

  /// A grouped settings row with a wrapping explanation and a trailing system control.
  final class MacThemeSettingRow: NSView {
    private let caption = NSTextField(wrappingLabelWithString: "")
    private let control: NSControl
    private let trailing: NSTextField?
    private var rtl = false
    private var measurement: (width: CGFloat, height: CGFloat)?
    var highlight: NSColor? {
      didSet { if highlight != oldValue { needsDisplay = true } }
    }
    override var isFlipped: Bool { true }

    init(control: NSControl, trailing: NSTextField? = nil) {
      self.control = control
      self.trailing = trailing
      super.init(frame: .zero)
      addSubview(caption)
      addSubview(control)
      if let trailing { addSubview(trailing) }
      caption.setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    func label(_ title: String, detail: String? = nil, rtl: Bool) {
      self.rtl = rtl
      let style = NSMutableParagraphStyle()
      style.alignment = rtl ? .right : .left
      style.lineBreakMode = .byWordWrapping
      let text = NSMutableAttributedString(
        string: title,
        attributes: [
          .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor,
          .paragraphStyle: style,
        ])
      if let detail {
        text.append(
          NSAttributedString(
            string: "\n" + detail,
            attributes: [
              .font: NSFont.preferredFont(forTextStyle: .subheadline),
              .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ]))
      }
      caption.attributedStringValue = text
      control.setAccessibilityLabel(title)
      control.cell?.setAccessibilityLabel(title)
      control.setAccessibilityHelp(detail)
      control.cell?.setAccessibilityHelp(detail)
      measurement = nil
      needsLayout = true
    }

    private func controlWidth(at width: CGFloat) -> CGFloat {
      let preferred = trailing != nil ? 236 : max(32, control.intrinsicContentSize.width)
      return min(max(0, width * 0.5), preferred)
    }

    func height(at width: CGFloat) -> CGFloat {
      let textWidth = max(1, width - controlWidth(at: width) - 12)
      if let measurement, measurement.width == textWidth { return measurement.height }
      let limit = CGRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)
      let textHeight = caption.cell?.cellSize(forBounds: limit).height ?? 0
      let height = ceil(max(20, control.intrinsicContentSize.height, textHeight))
      measurement = (textWidth, height)
      return height
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      let group = controlWidth(at: width)
      let valueWidth = trailing == nil ? 0 : min(36, group)
      let controlHeight = min(bounds.height, max(18, control.intrinsicContentSize.height))
      let captionWidth = max(0, width - group - 12)
      let captionHeight = min(
        bounds.height,
        ceil(
          caption.cell?.cellSize(
            forBounds:
              CGRect(x: 0, y: 0, width: max(1, captionWidth), height: .greatestFiniteMagnitude)
          ).height ?? 0))
      caption.frame = CGRect(
        x: rtl ? width - captionWidth : 0, y: floor((bounds.height - captionHeight) / 2),
        width: captionWidth, height: captionHeight)
      control.frame = CGRect(
        x: rtl ? valueWidth : width - group, y: floor((bounds.height - controlHeight) / 2),
        width: group - valueWidth, height: controlHeight)
      if let trailing {
        let valueHeight = trailing.intrinsicContentSize.height
        trailing.alignment = rtl ? .left : .right
        trailing.frame = CGRect(
          x: rtl ? 0 : width - valueWidth, y: floor((bounds.height - valueHeight) / 2),
          width: max(0, valueWidth - 4), height: valueHeight)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if let highlight {
        highlight.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
    }
  }
#endif
