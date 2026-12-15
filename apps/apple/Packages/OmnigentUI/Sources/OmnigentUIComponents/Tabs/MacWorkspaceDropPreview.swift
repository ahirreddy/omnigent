#if os(macOS)
  import AppKit
  import Observation
  import QuartzCore

  /// Observes pointer movement directly so dragging a tab never rebuilds the rest of the workspace.
  final class MacWorkspaceDropPreview: NSView {
    private enum Target: Equatable {
      case pane(TabPane)
      case tile(CGRect)
    }

    struct Style {
      let color: NSColor
      let locale: Locale
      let animated: Bool
    }

    private weak var tracker: TabDragTracker?
    private var observation = 0
    private var tiled = false
    private var target: Target?
    private var contentSize: CGSize = .zero
    private var fraction = 0.5
    private var style = Style(color: .controlAccentColor, locale: .current, animated: false)
    private var badge: MacWorkspaceDropBadge?

    var tileFrame: CGRect? {
      if case .tile(let rect)? = target { return rect }
      return nil
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      isHidden = true
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
      tracker: TabDragTracker, tiled: Bool, size: CGSize, fraction: Double, style: Style
    ) {
      let changedGeometry = self.contentSize != size || self.fraction != fraction
      let changedLocale = self.style.locale != style.locale
      if self.style.color != style.color { needsDisplay = true }
      self.contentSize = size
      self.fraction = fraction
      self.style = style
      if changedGeometry { place() }
      if changedLocale, case .pane(let pane)? = target { configureBadge(for: pane) }
      guard self.tracker !== tracker || self.tiled != tiled else { return }
      self.tracker = tracker
      self.tiled = tiled
      observation += 1
      scheduleObservation(tracker, generation: observation)
    }

    private func observeTarget(_ tracker: TabDragTracker, generation: Int) {
      let value: Target? = withObservationTracking {
        guard tracker.draggedID != nil else { return nil }
        if let tile = tracker.tileTarget { return .tile(tile.highlight) }
        return tiled ? nil : tracker.target.map(Target.pane)
      } onChange: { [weak self, weak tracker] in
        guard let self, let tracker else { return }
        self.scheduleObservation(tracker, generation: generation)
      }
      setTarget(value)
    }

    private nonisolated func scheduleObservation(_ tracker: TabDragTracker, generation: Int) {
      MainRunLoop.perform { [weak self, weak tracker] in
        MainActor.assumeIsolated {
          guard let self, let tracker, self.observation == generation else { return }
          self.observeTarget(tracker, generation: generation)
        }
      }
    }

    func setContentSize(_ size: CGSize) {
      guard contentSize != size else { return }
      contentSize = size
      place()
    }

    private func setTarget(_ value: Target?) {
      guard target != value else { return }
      target = value
      if case .pane(let pane)? = value {
        configureBadge(for: pane)
      } else {
        badge?.isHidden = true
      }
      let revealing = isHidden && value != nil
      isHidden = value == nil
      place()
      needsDisplay = true
      if revealing, style.animated, case .pane? = value {
        wantsLayer = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.16
        layer?.add(fade, forKey: "tabDrop")
      }
    }

    private func place() {
      switch target {
      case .tile(let rect):
        frame = rect
      case .pane(let pane):
        let divider = contentSize.width * fraction
        let origin = pane == .leading ? 0 : divider
        let width = pane == .leading ? divider : contentSize.width - divider
        let inset = Theme.Spacing.small
        frame = NSRect(
          x: origin + inset, y: inset, width: max(0, width - 2 * inset),
          height: max(0, contentSize.height - 2 * inset))
      case nil: break
      }
    }

    private func configureBadge(for pane: TabPane) {
      let view = badge ?? MacWorkspaceDropBadge()
      if badge == nil {
        addSubview(view)
        badge = view
      }
      view.label.stringValue = String(localized: "\(pane.label) Pane", locale: style.locale)
      view.setAccessibilityLabel(view.label.stringValue)
      view.setAccessibilityIdentifier("tab-drop-\(pane.rawValue)")
      view.isHidden = false
      needsLayout = true
    }

    override func layout() {
      super.layout()
      guard let badge, !badge.isHidden else { return }
      let ideal = badge.contentView?.fittingSize ?? .zero
      let width = min(bounds.width, ideal.width)
      let height = min(bounds.height, ideal.height)
      badge.cornerRadius = height / 2
      badge.frame = NSRect(
        x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let target else { return }
      let classic = tileFrame == nil
      let rect = classic ? bounds.insetBy(dx: 1, dy: 1) : bounds
      let path = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
      style.color.withAlphaComponent(classic ? 0.12 : 0.18).setFill()
      path.fill()
      if case .pane = target {
        style.color.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 2
        path.stroke()
      }
    }
  }

  private final class MacWorkspaceDropBadge: NSGlassEffectView {
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
      super.init(frame: frame)
      label.font = .systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
      let image = NSImageView()
      image.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
      let stack = NSStackView(views: [image, label])
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = Theme.Spacing.small
      stack.edgeInsets = NSEdgeInsets(
        top: Theme.Spacing.small, left: Theme.Spacing.medium,
        bottom: Theme.Spacing.small, right: Theme.Spacing.medium)
      contentView = stack
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityChildren([])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  }
#endif
