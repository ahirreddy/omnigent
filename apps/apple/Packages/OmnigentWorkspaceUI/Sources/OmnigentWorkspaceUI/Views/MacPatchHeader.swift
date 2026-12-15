#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class PatchHeader: NSView {
    private let label = NSTextField(labelWithString: "")
    var textWidth: CGFloat { label.intrinsicContentSize.width }
    private var fill = NSColor.clear
    private var rightToLeft = false
    private var scheme: InterfaceScheme?
    var isCurrent = false { didSet { if isCurrent != oldValue { needsDisplay = true } } }
    var leadingInset: CGFloat = 10 { didSet { if leadingInset != oldValue { needsLayout = true } } }
    var trailingInset: CGFloat = 10 {
      didSet { if trailingInset != oldValue { needsLayout = true } }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      label.textColor = .secondaryLabelColor
      label.isSelectable = true
      label.maximumNumberOfLines = 1
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ title: String, current: Bool, scheme: InterfaceScheme, rightToLeft: Bool) {
      isCurrent = current
      if self.scheme != scheme {
        self.scheme = scheme
        fill = WorkspaceTheme.hunkBackground(scheme)
        needsDisplay = true
      }
      let font = CodeTypography.shared.nativeFont(size: 11)
      if label.font != font {
        label.font = font
        needsLayout = true
      }
      if label.stringValue != title { label.stringValue = title }
      if self.rightToLeft != rightToLeft {
        self.rightToLeft = rightToLeft
        label.alignment = rightToLeft ? .right : .left
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      let height = label.intrinsicContentSize.height
      label.frame = CGRect(
        x: rightToLeft ? trailingInset : leadingInset, y: floor(bounds.midY - height / 2),
        width: max(0, bounds.width - leadingInset - trailingInset), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
      fill.setFill()
      dirtyRect.fill()
      if isCurrent {
        NSColor.controlAccentColor.setFill()
        CGRect(x: rightToLeft ? bounds.maxX - 3 : 0, y: 0, width: 3, height: bounds.height).fill()
      }
    }
  }

#endif
