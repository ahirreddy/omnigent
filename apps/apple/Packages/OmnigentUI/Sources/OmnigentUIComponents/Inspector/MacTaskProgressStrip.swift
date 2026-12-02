#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacTaskProgressStrip: NSViewRepresentable {
    let source: TaskProgressStrip

    func makeNSView(context: Context) -> MacTaskProgressView { MacTaskProgressView() }
    func updateNSView(_ view: MacTaskProgressView, context: Context) {
      view.show(source, environment: context.environment)
    }
  }

  final class MacTaskProgressView: NSView {
    private(set) var buttons: [MacTaskProgressButton] = []
    private var source: TaskProgressStrip?
    private var gap: CGFloat = 3
    private var rtl = false

    func show(_ next: TaskProgressStrip, environment: EnvironmentValues) {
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
        gap = next.gap
        setAccessibilityChildren(buttons)
        needsLayout = true
      }
      var colors: [TaskState: NSColor] = [:]
      for (index, segment) in segments.enumerated() {
        let color =
          colors[segment.state]
          ?? NSColor(TaskStyle.segment(segment.state).resolve(in: environment))
        colors[segment.state] = color
        let button = buttons[index]
        button.show(segment, prefix: next.prefix, count: segments.count, color: color)
        if button.isEnabled != environment.isEnabled { button.isEnabled = environment.isEnabled }
      }
    }

    override func layout() {
      super.layout()
      guard !buttons.isEmpty else { return }
      let gap = min(self.gap, bounds.width / (2 * CGFloat(buttons.count)))
      let width = (bounds.width - CGFloat(buttons.count - 1) * gap) / CGFloat(buttons.count)
      for (index, button) in buttons.enumerated() {
        let offset = CGFloat(index) * (width + gap)
        let frame = CGRect(
          x: rtl ? bounds.width - offset - width : offset, y: 0,
          width: width, height: bounds.height)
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
      let menu = NSMenu()
      let item = NSMenuItem(title: action.title, action: #selector(choose(_:)), keyEquivalent: "")
      item.image = NSImage(
        systemSymbolName: TaskStyle.symbol(action.kind), accessibilityDescription: nil)
      item.identifier = .init(action.kind.rawValue)
      item.representedObject = accessibilityIdentifier()
      item.target = self
      menu.addItem(item)
      return menu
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
