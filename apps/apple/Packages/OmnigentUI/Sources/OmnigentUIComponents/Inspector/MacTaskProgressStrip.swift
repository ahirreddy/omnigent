#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacTaskProgressStrip: NativeControlConfiguration {
    let source: TaskProgressStrip

    typealias Coordinator = Void
    typealias Control = MacTaskProgressView
    func makeControl(context: Context) -> MacTaskProgressView { MacTaskProgressView() }
    func refresh(_ view: MacTaskProgressView, context: Context) {
      view.show(source, environment: context.environment)
    }
  }

  final class MacTaskProgressView: NSView {
    private(set) var buttons: [MacTaskProgressButton] = []
    private var source: TaskProgressStrip?
    private var rtl = false

    func show(_ next: TaskProgressStrip, environment: NativeViewContext) {
      source = next
      let direction = environment.layoutDirection == .rightToLeft
      if direction != rtl {
        rtl = direction
        needsLayout = true
      }
      let segments = next.segments
      if !buttons.elementsEqual(segments, by: { $0.segment?.id == $1.id }) {
        var available: [String: MacTaskProgressButton] = [:]
        for button in buttons {
          if let id = button.segment?.id {
            available.updateValue(button, forKey: id)?.removeFromSuperview()
          }
        }
        buttons = segments.map { segment in
          if let button = available.removeValue(forKey: segment.id) { return button }
          let button = MacTaskProgressButton()
          button.strip = self
          addSubview(button)
          return button
        }
        for button in available.values { button.removeFromSuperview() }
        setAccessibilityChildren(buttons)
        needsLayout = true
      }
      var colors: [TaskState: NSColor] = [:]
      for (index, segment) in segments.enumerated() {
        let color =
          colors[segment.state]
          ?? TaskStyle.segment(segment.state).resolve(in: environment)
        colors[segment.state] = color
        let button = buttons[index]
        button.show(segment, prefix: next.prefix, count: segments.count, color: color)
        if button.isEnabled != environment.isEnabled { button.isEnabled = environment.isEnabled }
      }
    }

    override func layout() {
      super.layout()
      guard let source else { return }
      for (index, button) in buttons.enumerated() {
        let frame = source.frame(at: index, in: bounds, rightToLeft: rtl)
        if button.frame != frame { button.frame = frame }
      }
    }

    fileprivate func open(_ id: String) { source?.open(id) }

    fileprivate var canPerform: Bool { source?.perform != nil }

    fileprivate func perform(_ action: TaskMenuAction, for id: String) {
      source?.perform?(id, action)
    }
  }

  final class MacTaskProgressButton: MacPressButton {
    fileprivate weak var strip: MacTaskProgressView?
    private(set) var segment: TaskProgressSegment?
    private var color = NSColor.clear
    private var prefix = ""
    private var count = 0

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      target = self
      action = #selector(open)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ segment: TaskProgressSegment, prefix: String, count: Int, color: NSColor) {
      if self.segment != segment || self.prefix != prefix || self.count != count {
        self.segment = segment
        self.prefix = prefix
        self.count = count
        setAccessibilityIdentifier("\(prefix)-\(segment.id)")
        setAccessibilityLabel(segment.label)
        toolTip = segment.help(count: count)
        setAccessibilityHelp(toolTip)
      }
      if self.color != color {
        self.color = color
        needsDisplay = true
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      let rect = NSRect(x: 0, y: (bounds.height - 6) / 2, width: bounds.width, height: 6)
      let capsule = NSBezierPath(roundedRect: rect, xRadius: min(3, rect.width / 2), yRadius: 3)
      color.setFill()
      capsule.fill()
      if isHighlighted {
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        capsule.fill()
      }
    }

    @objc private func open() {
      if let segment { strip?.open(segment.id) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard isEnabled, strip?.canPerform == true, let segment, let action = segment.action else {
        return nil
      }
      return action.menu(
        for: accessibilityIdentifier(), target: self, selector: #selector(choose(_:)))
    }

    @objc private func choose(_ sender: NSMenuItem) {
      guard isEnabled, let segment, let action = segment.action,
        sender.representedObject as? String == accessibilityIdentifier(),
        sender.identifier?.rawValue == action.kind.rawValue
      else { return }
      strip?.perform(action.kind, for: segment.id)
    }
  }
#endif
