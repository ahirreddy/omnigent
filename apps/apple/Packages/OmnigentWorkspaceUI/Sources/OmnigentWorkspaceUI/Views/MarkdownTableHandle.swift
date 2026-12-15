import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias TablePan = NSPanGestureRecognizer
#else
  import UIKit
  private typealias TablePan = UIPanGestureRecognizer
#endif

/// A click opens the actions. A drag reorders within this table and axis only.
final class MarkdownTableHandle: WorkspaceSurface {
  let menuButton = WorkspaceMenuButton()
  let row: Bool
  var dropped: ((CGPoint) -> Void)?

  init(axis: MarkdownTableSource.Axis, index: Int) {
    row = axis == .row
    super.init(frame: .zero)
    menuButton.show(
      "\(row ? "Row" : "Column") \(index + 1) actions",
      symbol: row ? "ellipsis.vertical" : "ellipsis", iconOnly: true)
    addSubview(menuButton)
    let pan = TablePan(target: self, action: #selector(dragged(_:)))
    #if os(macOS)
      pan.delaysPrimaryMouseButtonEvents = true
    #else
      pan.maximumNumberOfTouches = 1
    #endif
    addGestureRecognizer(pan)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func placeContents() { menuButton.place(in: bounds) }

  @objc private func dragged(_ gesture: TablePan) {
    #if os(macOS)
      guard let document = unsafe superview else { return }
    #else
      guard let document = superview else { return }
    #endif
    let location = gesture.location(in: document)
    let translation = gesture.translation(in: document)
    switch gesture.state {
    case .began, .changed:
      menuButton.place(
        in: bounds.offsetBy(
          dx: row ? 0 : translation.x, dy: row ? translation.y : 0))
    case .ended:
      menuButton.place(in: bounds)
      dropped?(location)
    default:
      menuButton.place(in: bounds)
    }
  }
}

final class ColumnWidthHandle: WorkspaceSurface {
  private let rule = NativeView(frame: .zero)
  private var start: CGFloat?
  private var width: CGFloat = 0
  private var resize: ((CGFloat) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify(nil, label: "Column width")
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.slider)
      rule.wantsLayer = true
      rule.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
    #else
      isAccessibilityElement = true
      accessibilityTraits = .adjustable
      rule.backgroundColor = .tertiaryLabel
    #endif
    addSubview(rule)
    addGestureRecognizer(TablePan(target: self, action: #selector(dragged(_:))))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(width: CGFloat, context: NativeViewContext, resize: @escaping (CGFloat) -> Void) {
    if self.width != width || rtl != context.isRightToLeft
      || self.context.isEnabled != context.isEnabled
    {
      use(context)
      self.width = width
      #if os(macOS)
        setAccessibilityValue(width)
      #else
        accessibilityValue = "\(Int(width))"
      #endif
    }
    self.resize = resize
  }

  private func change(_ value: CGFloat) {
    guard context.isEnabled else { return }
    resize?(min(600, max(72, value)))
  }

  @objc private func dragged(_ gesture: TablePan) {
    switch gesture.state {
    case .began, .changed, .ended:
      let baseline = start ?? width
      start = gesture.state == .ended ? nil : baseline
      change(baseline + gesture.translation(in: nil).x * (rtl ? -1 : 1))
    default: start = nil
    }
  }

  #if os(macOS)
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func accessibilityPerformIncrement() -> Bool {
      change(width + 16)
      return true
    }
    override func accessibilityPerformDecrement() -> Bool {
      change(width - 16)
      return true
    }
  #else
    override func accessibilityIncrement() { change(width + 16) }
    override func accessibilityDecrement() { change(width - 16) }
  #endif

  override func placeContents() {
    rule.place(x: floor(bounds.midX) - 1, y: floor(bounds.midY) - 7, width: 2, height: 14)
  }
}
