#if canImport(UIKit)
  import OmnigentPlatform
  import UIKit

  struct MobileTaskProgressStrip: NativeControlConfiguration {
    let source: TaskProgressStrip

    typealias Coordinator = Void
    typealias Control = MobileTaskProgressView
    func makeControl(context: Context) -> MobileTaskProgressView { MobileTaskProgressView() }

    func refresh(_ view: MobileTaskProgressView, context: Context) {
      view.show(source, environment: context.environment)
    }
  }

  final class MobileTaskProgressView: UIView {
    private(set) var buttons: [MobileTaskProgressButton] = []
    private var source: TaskProgressStrip?
    private var rightToLeft = false

    func show(_ next: TaskProgressStrip, environment: NativeViewContext) {
      source = next
      let rtl = environment.layoutDirection == .rightToLeft
      if rightToLeft != rtl {
        rightToLeft = rtl
        setNeedsLayout()
      }
      if !buttons.elementsEqual(next.segments, by: { $0.segment?.id == $1.id }) {
        var available: [String: MobileTaskProgressButton] = [:]
        for button in buttons {
          if let id = button.segment?.id {
            available.updateValue(button, forKey: id)?.removeFromSuperview()
          }
        }
        buttons = next.segments.map { segment in
          if let button = available.removeValue(forKey: segment.id) { return button }
          let button = MobileTaskProgressButton(frame: .zero)
          button.addAction(
            UIAction { [weak self, weak button] _ in
              if let id = button?.segment?.id { self?.source?.open(id) }
            }, for: .primaryActionTriggered)
          addSubview(button)
          return button
        }
        for button in available.values { button.removeFromSuperview() }
        accessibilityElements = buttons
        setNeedsLayout()
      }
      var colors: [TaskState: UIColor] = [:]
      for (segment, button) in zip(next.segments, buttons) {
        let tint =
          colors[segment.state]
          ?? TaskStyle.segment(segment.state).resolve(in: environment)
        colors[segment.state] = tint
        button.show(
          segment, source: next, tint: tint, enabled: environment.isEnabled
        ) { [weak self] in
          self?.source?.perform?(segment.id, $0)
        }
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let source else { return }
      for (index, button) in buttons.enumerated() {
        let frame = source.frame(at: index, in: bounds, rightToLeft: rightToLeft)
        if button.frame != frame { button.frame = frame }
      }
    }
  }

  final class MobileTaskProgressButton: UIButton {
    private(set) var segment: TaskProgressSegment?
    private var count = 0
    private var fill = UIColor.clear

    func show(
      _ segment: TaskProgressSegment, source: TaskProgressStrip, tint: UIColor,
      enabled: Bool, perform: @escaping (TaskMenuAction) -> Void
    ) {
      let identifier = "\(source.prefix)-\(segment.id)"
      let count = source.segments.count
      let action = source.perform != nil ? segment.action : nil
      if self.segment != segment || accessibilityIdentifier != identifier || self.count != count
        || (menu != nil) != (action != nil)
      {
        self.segment = segment
        self.count = count
        accessibilityIdentifier = identifier
        accessibilityLabel = segment.label
        toolTip = segment.help(count: count)
        if let action {
          menu = UIMenu(children: [
            UIAction(title: action.title, image: UIImage(systemName: TaskStyle.symbol(action.kind)))
            { [weak self] _ in
              guard let self, isEnabled, accessibilityIdentifier == identifier,
                self.segment?.action == action, menu != nil
              else { return }
              perform(action.kind)
            }
          ])
        } else {
          menu = nil
        }
      }
      if isEnabled != enabled { isEnabled = enabled }
      if fill != tint {
        fill = tint
        setNeedsDisplay()
      }
    }

    override var isHighlighted: Bool { didSet { setNeedsDisplay() } }

    override func accessibilityActivate() -> Bool {
      guard isEnabled, segment != nil else { return false }
      sendActions(for: .primaryActionTriggered)
      return true
    }

    override func draw(_ rect: CGRect) {
      let bar = CGRect(x: 0, y: bounds.midY - 3, width: bounds.width, height: 6)
      let path = UIBezierPath(roundedRect: bar, cornerRadius: min(bar.width / 2, 3))
      fill.setFill()
      path.fill()
      if isHighlighted {
        UIColor.label.withAlphaComponent(0.12).setFill()
        path.fill()
      }
    }
  }
#endif
