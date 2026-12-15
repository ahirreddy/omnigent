import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Shape and color above a note and Send on phones, in one row on larger pages.
final class BrowserDrawDock: BrowserDesignBar {
  private let tools: BrowserDesignTools
  private let observation = NativeObservation()
  private let swatch = BrowserDesignSwatch()
  private let palette = BrowserDesignPopover()
  private let undo = BrowserButton(
    "Undo", icon: "arrow.uturn.backward", identifier: "browser.design.undo", style: .plain)
  private let note = BrowserTextField("Add a note for the agent", identifier: "browser.design.note")
  private let send = BrowserButton(
    "Send to Agent", identifier: "browser.design.send", style: .primary)
  private let close: BrowserButton
  #if os(macOS)
    private let shapes = NSSegmentedControl()
  #else
    private let shapes = UISegmentedControl()
  #endif

  init(tools: BrowserDesignTools, send perform: @escaping () -> Void) {
    self.tools = tools
    close = Self.closeButton(.draw, close: tools.close)
    super.init(frame: .zero)
    configureShapes()
    swatch.button.pressed = { [weak self] in self?.chooseColor() }
    undo.pressed = tools.undo
    undo.browserHelp("Undo the last mark")
    note.edit = { tools.note = $0 }
    note.submit = { if tools.drawingBlocked == nil { perform() } }
    note.cancel = tools.close
    send.pressed = perform
    for child in [shapes, swatch, undo, note, send, close] as [BrowserPlatformView] {
      addSubview(child)
    }
    attachmentDidChange = { [weak self] attached in if !attached { self?.palette.close() } }
    observation.observe { [weak self] in self?.apply() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func configureShapes() {
    shapes.browserID("browser.design.shape")
    #if os(macOS)
      shapes.segmentCount = BrowserDesignMarkKind.allCases.count
      shapes.setAccessibilityLabel("Shape")
      shapes.target = self
      shapes.action = #selector(selectShape)
    #else
      shapes.accessibilityLabel = "Shape"
      shapes.addTarget(self, action: #selector(selectShape), for: .valueChanged)
    #endif
    for (index, kind) in BrowserDesignMarkKind.allCases.enumerated() {
      #if os(macOS)
        shapes.setImage(
          NSImage(systemSymbolName: kind.systemImage, accessibilityDescription: kind.title),
          forSegment: index)
        shapes.setToolTip(kind.title, forSegment: index)
      #else
        let icon = UIImage(systemName: kind.systemImage)
        icon?.accessibilityLabel = kind.title
        shapes.insertSegment(with: icon, at: index, animated: false)
      #endif
    }
  }

  @objc private func selectShape() {
    #if os(macOS)
      let index = shapes.selectedSegment
    #else
      let index = shapes.selectedSegmentIndex
    #endif
    let options = BrowserDesignMarkKind.allCases
    if options.indices.contains(index) { tools.shape = options[index] }
  }

  private func chooseColor() {
    if palette.isPresented {
      palette.close()
      return
    }
    let colors = BrowserDesignPalette(selection: tools.color) { [weak self] color in
      self?.tools.color = color
      self?.palette.close()
    }
    palette.present(
      colors, from: swatch, anchor: swatch.bounds, size: colors.intrinsicContentSize, above: compact
    )
  }

  private func apply() {
    let index = BrowserDesignMarkKind.allCases.firstIndex(of: tools.shape) ?? 0
    #if os(macOS)
      shapes.selectedSegment = index
    #else
      shapes.selectedSegmentIndex = index
    #endif
    swatch.show(tools.color, label: "Color for \(tools.shape.title): \(tools.color.title)")
    undo.isEnabled = tools.undoBlocked == nil
    note.value = tools.note
    note.isEnabled = !tools.isPreparing
    send.setLabel(tools.isPreparing ? "Capturing…" : "Send to Agent")
    send.isEnabled = tools.drawingBlocked == nil
    send.browserHelp(tools.drawingBlocked ?? "Send the marked-up page to the session's agent")
    requestLayout()
  }

  private var compact: Bool {
    #if os(macOS)
      bounds.width < 470
    #else
      traitCollection.horizontalSizeClass == .compact || bounds.width < 560
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      let width = min(limit.width ?? 580, 580)
      return CGSize(width: width, height: width < 470 ? 82 : 42)
    #else
      let width = min(limit.width ?? 690, 690)
      let small = traitCollection.horizontalSizeClass == .compact || width < 560
      return CGSize(width: width, height: small ? 112 : 56)
    #endif
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    let rtl = isLayoutRightToLeft
    let small = compact
    #if os(macOS)
      let side: CGFloat = 26
      let closeWidth: CGFloat = side
      let height: CGFloat = 28
      let maxShape: CGFloat = 142
    #else
      let side: CGFloat = 42
      let closeWidth: CGFloat = 50
      let height: CGFloat = 44
      let maxShape: CGFloat = 172
    #endif
    let gap: CGFloat = small ? 4 : 8
    let width = max(0, rect.width - 24)
    let shape = max(0, min(maxShape, width - side * 2 - closeWidth - gap * 3))
    let sendWidth = min(width * 0.55, max(108, ceil(send.intrinsicContentSize.width) + 6))
    var offset: CGFloat = 12
    var top: CGFloat = small ? 8 : floor((rect.height - height) / 2)
    func item(_ child: BrowserPlatformView, _ span: CGFloat) {
      child.frame = CGRect(
        x: rtl ? rect.width - offset - span : offset, y: top, width: span, height: height)
      offset += span + gap
    }
    item(shapes, shape)
    item(swatch, side)
    item(undo, side)
    if small {
      offset = rect.width - 12 - closeWidth
      item(close, closeWidth)
      offset = 12
      top = rect.height - height - 8
    }
    let reserve = small ? 0 : closeWidth + gap
    item(note, max(0, rect.width - offset - 12 - sendWidth - gap - reserve))
    item(send, sendWidth)
    if !small { item(close, closeWidth) }
  }
}

final class BrowserDesignSwatch: NativeLayoutView {
  let button = BrowserButton("", style: .plain)
  private let fill = BrowserPlatformView()
  private let ring = BrowserPlatformView()

  init() {
    super.init(frame: .zero)
    #if os(macOS)
      fill.wantsLayer = true
      ring.wantsLayer = true
    #else
      fill.isUserInteractionEnabled = false
      ring.isUserInteractionEnabled = false
    #endif
    for child in [ring, fill, button] as [BrowserPlatformView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ color: BrowserDesignMarkColor, label: String, selected: Bool = false) {
    ring.isHidden = !selected
    #if os(macOS)
      guard let dot = fill.layer, let outline = ring.layer else { return }
      dot.borderColor = NSColor.separatorColor.cgColor
      outline.borderColor = NSColor.controlAccentColor.cgColor
      button.setAccessibilityLabel(label)
      button.setAccessibilitySelected(selected)
      button.toolTip = label
    #else
      let dot = fill.layer
      let outline = ring.layer
      dot.borderColor = UIColor.separator.cgColor
      outline.borderColor = UIColor.tintColor.cgColor
      button.accessibilityLabel = label
      button.isSelected = selected
    #endif
    dot.backgroundColor = color.cgColor
    dot.cornerRadius = 8
    dot.borderWidth = 1
    outline.cornerRadius = 12
    outline.borderWidth = 2
  }

  override func arrange(in rect: CGRect) {
    ring.frame = CGRect(x: rect.midX - 12, y: rect.midY - 12, width: 24, height: 24)
    fill.frame = ring.frame.insetBy(dx: 4, dy: 4)
    button.frame = rect
  }
}

final class BrowserDesignPalette: NativeLayoutView {
  private let row = NativeStack(.horizontal, spacing: 4, insets: ContentInsets(8), alignment: .fill)
  #if os(macOS)
    private let side: CGFloat = 26
  #else
    private let side: CGFloat = 36
  #endif

  init(selection: BrowserDesignMarkColor, choose: @escaping (BrowserDesignMarkColor) -> Void) {
    super.init(frame: .zero)
    addSubview(row)
    for color in BrowserDesignMarkColor.allCases {
      let swatch = BrowserDesignSwatch()
      swatch.show(color, label: color.title, selected: selection == color)
      swatch.button.pressed = { choose(color) }
      row.append(swatch, fixed: side)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: 12 + CGFloat(BrowserDesignMarkColor.allCases.count) * (side + 4), height: 16 + side)
  }
}
