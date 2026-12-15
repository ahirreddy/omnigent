#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacRecentSessionsPanel: NativeControlConfiguration {
    let source: RecentSessionsSwitcherView

    typealias Coordinator = Void
    typealias Control = RecentSessionsPanel
    func makeControl(context: Context) -> RecentSessionsPanel { RecentSessionsPanel() }

    func refresh(_ panel: RecentSessionsPanel, context: Context) {
      panel.show(source, direction: context.environment.layoutDirection)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: RecentSessionsPanel, context: Context
    )
      -> CGSize?
    {
      let width = max(0, min(proposal.width ?? 480, 480))
      return CGSize(width: width, height: nsView.height(for: width, listHeight: source.listHeight))
    }
  }

  final class RecentSessionsPanel: NSView {
    private let material = NSVisualEffectView()
    private let heading = NSTextField(
      wrappingLabelWithString: String(localized: RecentSessionsSwitcherView.heading))
    private let help = NSTextField(
      wrappingLabelWithString: String(localized: RecentSessionsSwitcherView.help))
    private let list = RecentSessionsScrollView()
    private var listHeight: CGFloat = 0
    private static let inset = Theme.Spacing.medium
    private static let gap = Theme.Spacing.small
    private static let radius: CGFloat = 12

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      wantsLayer = true
      layer?.shadowColor = NSColor.black.cgColor
      layer?.shadowOpacity = 0.2
      layer?.shadowRadius = 20
      layer?.shadowOffset = CGSize(width: 0, height: 8)
      material.material = .popover
      material.blendingMode = .withinWindow
      material.wantsLayer = true
      material.layer?.cornerCurve = .continuous
      material.layer?.cornerRadius = Self.radius
      material.layer?.masksToBounds = true
      material.layer?.borderWidth = 1
      updateBorderColor()
      heading.font = .preferredFont(forTextStyle: .headline)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      help.font = .preferredFont(forTextStyle: .caption1)
      help.textColor = .secondaryLabelColor
      material.setAccessibilityElement(false)
      for view in [material, heading, list, help] { addSubview(view) }
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("recent-sessions-switcher")
      setAccessibilityChildren([heading, list, help])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateBorderColor()
    }

    private func updateBorderColor() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        material.layer?.borderColor = NSColor.separatorColor.cgColor
      }
    }

    func show(_ source: RecentSessionsSwitcherView, direction: InterfaceDirection) {
      let alignment: NSTextAlignment = direction == .rightToLeft ? .right : .left
      if heading.alignment != alignment {
        heading.alignment = alignment
        help.alignment = alignment
      }
      if listHeight != source.listHeight {
        listHeight = source.listHeight
        needsLayout = true
      }
      list.update(source)
    }

    private func labelHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
      let available = max(1, width - 2 * Self.inset)
      let box = NSRect(x: 0, y: 0, width: available, height: .greatestFiniteMagnitude)
      return ceil(field.cell?.cellSize(forBounds: box).height ?? field.intrinsicContentSize.height)
    }

    func height(for width: CGFloat, listHeight: CGFloat) -> CGFloat {
      labelHeight(heading, width: width) + listHeight + labelHeight(help, width: width)
        + 2 * (Self.inset + Self.gap)
    }

    override func layout() {
      super.layout()
      if material.frame != bounds {
        material.frame = bounds
        layer?.shadowPath = unsafe CGPath(
          roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
      }
      let width = max(0, bounds.width - 2 * Self.inset)
      var top = Self.inset
      for (view, height) in [
        (heading as NSView, labelHeight(heading, width: bounds.width)),
        (list as NSView, listHeight), (help as NSView, labelHeight(help, width: bounds.width)),
      ] {
        let rect = NSRect(x: Self.inset, y: top, width: width, height: height)
        if view.frame != rect { view.frame = rect }
        top += height + Self.gap
      }
    }
  }
#endif
