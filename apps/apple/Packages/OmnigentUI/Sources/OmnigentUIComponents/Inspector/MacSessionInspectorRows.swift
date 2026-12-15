#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacSessionViewerRow: NSView {
    private let name = NSTextField(wrappingLabelWithString: "")
    private let state = NSTextField(labelWithString: "")
    private var rtl = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(name)
      addSubview(state)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      name.setAccessibilityElement(false)
      state.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ viewer: SectionReading.Viewer, in environment: NativeViewContext) {
      rtl = environment.layoutDirection == .rightToLeft
      name.font = environment.font(.body)
      state.font = name.font
      name.alignment = rtl ? .right : .left
      name.stringValue = viewer.name
      state.stringValue = viewer.isIdle ? String(localized: "Idle") : String(localized: "Active")
      state.textColor =
        viewer.isIdle ? .secondaryLabelColor : Theme.running.resolve(in: environment)
      setAccessibilityLabel(name.stringValue)
      setAccessibilityValue(state.stringValue)
      needsLayout = true
    }

    private func nameWidth(_ width: CGFloat) -> CGFloat {
      max(1, width - state.intrinsicContentSize.width - Theme.Spacing.small)
    }

    func height(at width: CGFloat) -> CGFloat {
      let rect = CGRect(x: 0, y: 0, width: nameWidth(width), height: .greatestFiniteMagnitude)
      return max(
        state.intrinsicContentSize.height, name.cell?.cellSize(forBounds: rect).height ?? 0)
    }

    override func layout() {
      super.layout()
      let width = nameWidth(bounds.width)
      name.frame = CGRect(
        x: rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
      let size = state.intrinsicContentSize
      state.frame = CGRect(
        origin: CGPoint(
          x: rtl ? 0 : bounds.width - size.width, y: floor(bounds.midY - size.height / 2)),
        size: size)
    }
  }
#endif
