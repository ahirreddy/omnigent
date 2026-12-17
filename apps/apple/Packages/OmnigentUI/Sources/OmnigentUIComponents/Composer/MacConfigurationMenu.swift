import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// The session's model and effort stay in the composer. Only an open menu needs the catalog.
  struct MacConfigurationMenu: NativeControlConfiguration {
    typealias Control = MacConfigurationButton
    typealias Coordinator = Void
    enum Style: Equatable {
      case footer(modelWidth: CGFloat?)
      case statusLine(points: CGFloat)
    }

    let menu: ConfigurationMenu
    let style: Style

    func makeControl(context: Context) -> MacConfigurationButton {
      MacConfigurationButton(frame: .zero)
    }

    func refresh(_ button: MacConfigurationButton, context: Context) {
      let environment = context.environment
      let configuration = menu.configuration
      button.items = menu
      let enabled = environment.isEnabled && !configuration.isApplying
      if button.isEnabled != enabled { button.isEnabled = enabled }
      button.update(configuration, style: style, environment: environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacConfigurationButton, context: Context
    ) -> CGSize? {
      let size = nsView.intrinsicContentSize
      guard let width = proposal.width else { return size }
      let limit = menu.isCompact ? nsView.maximumFooterWidth : size.width
      return CGSize(width: min(width, limit), height: size.height)
    }

    static func releaseControl(_ button: MacConfigurationButton, coordinator: ()) {
      button.items = nil
    }
  }

  final class MacConfigurationButton: MacPressButton {
    var items: ConfigurationMenu? {
      didSet {
        guard let items else {
          trackingMenu?.cancelTracking()
          return
        }
        if let trackingMenu {
          trackingMenu.removeAllItems()
          MacTabMenu.append(items.menuContent, to: trackingMenu)
        }
      }
    }
    private weak var trackingMenu: NSMenu?
    private struct Face: Equatable {
      let style: MacConfigurationMenu.Style
      let configuration: ComposerConfiguration
      let enabled: Bool
      let rtl: Bool
      let locale: Locale
      let ink: NSColor
      let warning: NSColor?
    }
    private var face: Face?
    private let model = NSTextField(labelWithString: "")
    private let effort = NSTextField(labelWithString: "")
    private var indicator: NSView?
    private var maximumModelWidth: CGFloat = .infinity
    private var spacing: CGFloat = 0
    private var inset: CGSize = .zero
    private var rightToLeft = false
    private var idealSize = CGSize.zero
    private var modelDrawingWidth: CGFloat = 0
    private var trailingWidth: CGFloat = 0

    override init(frame: CGRect) {
      super.init(frame: frame)
      cell = AccessibleCell(textCell: "")
      title = ""
      isBordered = false
      bezelStyle = .regularSquare
      target = self
      action = #selector(openMenu)
      setAccessibilityRole(.popUpButton)
      setAccessibilityIdentifier("composer-configuration")
      cell?.setAccessibilityRole(.popUpButton)
      cell?.setAccessibilityIdentifier("composer-configuration")
      model.lineBreakMode = .byTruncatingMiddle
      for label in [model, effort] {
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        addSubview(label)
      }
      effort.textColor = .secondaryLabelColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(
      _ configuration: ComposerConfiguration, style: MacConfigurationMenu.Style,
      environment: NativeViewContext
    ) {
      let ink: NSColor
      switch style {
      case .statusLine: ink = environment.cliPalette.strong.platformColor
      case .footer: ink = .labelColor
      }
      let next = Face(
        style: style, configuration: configuration,
        enabled: isEnabled, rtl: environment.layoutDirection == .rightToLeft,
        locale: environment.locale,
        ink: ink,
        warning: configuration.errorMessage == nil
          ? nil : Theme.warning.resolve(in: environment))
      guard face != next else { return }
      face = next
      show(next)
    }

    private func show(_ next: Face) {
      let configuration = next.configuration
      let title = configuration.title
      model.textColor = next.ink
      alphaValue = isEnabled ? 1 : 0.5
      let label = String(localized: "Agent, model and effort, \(title)", locale: next.locale)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
      switch next.style {
      case .footer(let cap):
        let font = NSFont.preferredFont(forTextStyle: .callout)
        model.font = font
        effort.font = font
        let name = configuration.modelTitle
        if model.stringValue != name { model.stringValue = name }
        let value = configuration.effortTitle ?? ""
        if effort.stringValue != value { effort.stringValue = value }
        maximumModelWidth = cap ?? .infinity
        inset = CGSize(width: Theme.Spacing.extraSmall, height: Theme.Spacing.tiny)
        spacing = Theme.Spacing.small
        toolTip = String(
          localized: "Agent, model and effort: \(title) (Control-Shift-M)",
          locale: next.locale)
        setAccessibilityHelp(
          String(
            localized: "Chooses the agent, then its model and reasoning effort",
            locale: next.locale))
        updateIndicator(
          applying: configuration.isApplying, warningColor: next.warning)
      case .statusLine(let points):
        model.font = .monospacedSystemFont(ofSize: points, weight: .regular)
        let text = [configuration.modelTitle, configuration.effortTitle?.lowercased()].compactMap(
          \.self
        ).joined(separator: " ")
        if model.stringValue != text { model.stringValue = text }
        effort.stringValue = ""
        maximumModelWidth = .infinity
        inset = .zero
        spacing = 0
        toolTip = String(localized: "Agent, model and effort: \(title)", locale: next.locale)
        setAccessibilityHelp(toolTip)
        updateIndicator(applying: false, warningColor: nil)
      }
      cell?.setAccessibilityHelp(accessibilityHelp())
      effort.isHidden = effort.stringValue.isEmpty
      updateSize()
      rightToLeft = next.rtl
      needsLayout = true
    }

    private func updateSize() {
      let oldSize = idealSize
      let modelSize = model.intrinsicContentSize
      modelDrawingWidth = ceil(model.cell?.cellSize.width ?? modelSize.width)
      let indicatorSize = indicator?.intrinsicContentSize
      trailingWidth =
        (effort.isHidden ? 0 : effort.intrinsicContentSize.width + spacing)
        + (indicatorSize.map { $0.width + spacing } ?? 0)
      idealSize = CGSize(
        width: ceil(min(maximumModelWidth, modelSize.width) + trailingWidth + inset.width * 2),
        height: ceil(max(modelSize.height, indicatorSize?.height ?? 0) + inset.height * 2))
      if oldSize != idealSize { invalidateIntrinsicContentSize() }
    }

    private func updateIndicator(applying: Bool, warningColor: NSColor?) {
      if applying {
        guard !(indicator is NSProgressIndicator) else { return }
        let progress = NSProgressIndicator()
        progress.style = .spinning
        progress.controlSize = .mini
        progress.startAnimation(nil)
        replaceIndicator(progress)
      } else if let warningColor {
        let warning = indicator as? NSImageView ?? NSImageView()
        if warning !== indicator {
          warning.image = NSImage(
            systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
          replaceIndicator(warning)
        }
        warning.contentTintColor = warningColor
      } else if indicator != nil {
        replaceIndicator(nil)
      }
    }

    private func replaceIndicator(_ view: NSView?) {
      indicator?.removeFromSuperview()
      indicator = view
      if let view {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      needsLayout = true
    }

    var maximumFooterWidth: CGFloat {
      guard maximumModelWidth.isFinite else { return idealSize.width }
      return ceil(maximumModelWidth + trailingWidth + inset.width * 2)
    }

    override var intrinsicContentSize: CGSize { idealSize }

    override var firstBaselineOffsetFromTop: CGFloat {
      inset.height + model.firstBaselineOffsetFromTop
    }

    override func layout() {
      super.layout()
      var leading = inset.width
      let available = max(0, bounds.width - inset.width * 2)
      func place(_ view: NSView, width: CGFloat) {
        // Let the cell's drawing margins use the button padding without displacing other controls.
        let drawnWidth = view === model ? min(width + inset.width * 2, modelDrawingWidth) : width
        let height = view.intrinsicContentSize.height
        let originX = rightToLeft ? bounds.width - leading - width : leading
        view.frame = CGRect(
          x: originX + (width - drawnWidth) / 2, y: (bounds.height - height) / 2,
          width: drawnWidth, height: height)
        leading += width + spacing
      }
      place(
        model,
        width: min(
          maximumModelWidth, max(0, available - trailingWidth)))
      if !effort.isHidden {
        place(
          effort,
          width: min(
            effort.intrinsicContentSize.width, max(0, bounds.width - leading - inset.width)))
      }
      if let indicator { place(indicator, width: indicator.intrinsicContentSize.width) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }

    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let items else { return false }
      let menu = NSMenu()
      MacTabMenu.append(items.menuContent, to: menu)
      trackingMenu = menu
      defer { trackingMenu = nil }
      return menu.popUp(
        positioning: nil, at: CGPoint(x: rightToLeft ? bounds.maxX : bounds.minX, y: bounds.minY),
        in: self)
    }
  }
#endif
