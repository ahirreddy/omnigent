#if os(macOS)
  import AppKit
  import SwiftUI

  /// The trailing indicator in an unselected session's table row.
  final class MacSidebarSessionActivity: NSView {
    struct Appearance: Equatable {
      let tint: Color
      let fill: Color?
      let surface: Color?
      let locale: Locale
      let animates: Bool

      init(_ marker: SidebarMarker, in values: EnvironmentValues) {
        switch marker {
        case .needsYou:
          tint = Theme.attention.resolve(in: values)
          fill = ThemeColor.attentionFill.resolve(in: values)
          surface = ThemeColor.surface.resolve(in: values)
        case .unread:
          tint = Theme.unread.resolve(in: values)
          (fill, surface) = (nil, nil)
        case .sandboxOff:
          tint = marker.disconnectedTint(contrast: values.colorSchemeContrast)
          (fill, surface) = (nil, nil)
        case .failed:
          tint = Theme.failure.resolve(in: values)
          (fill, surface) = (nil, nil)
        default:
          tint = .secondary
          (fill, surface) = (nil, nil)
        }
        locale = values.locale
        animates =
          marker == .working && !values.accessibilityReduceMotion && values.appearsActive
          && values.windowIsActive
      }
    }

    private(set) var marker: SidebarMarker?
    private(set) var idealSize = CGSize.zero
    private let image = NSImageView()
    private var spinner: NSProgressIndicator?
    private var markerAppearance: Appearance?
    private var title: NSAttributedString?
    private var count: NSAttributedString?
    private static let fontSize = NSFont.preferredFont(forTextStyle: .caption2).pointSize

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(false)
      image.setAccessibilityElement(false)
      image.imageScaling = .scaleProportionallyDown
      addSubview(image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: SidebarMarker, appearance: Appearance, help: String) {
      toolTip = help
      guard next != marker || markerAppearance != appearance else { return }
      marker = next
      markerAppearance = appearance
      title = nil
      count = nil
      switch next {
      case .needsYou(let requests):
        var resource = NeedsYouCapsule.title
        resource.locale = appearance.locale
        let tint = NSColor(appearance.tint)
        let title = NSAttributedString(
          string: String(localized: resource),
          attributes: [
            .font: NSFont.systemFont(ofSize: Self.fontSize, weight: .semibold),
            .foregroundColor: tint,
          ])
        self.title = title
        if requests > 1 {
          count = NSAttributedString(
            string: requests.formatted(.number.locale(appearance.locale)),
            attributes: [
              .font: NSFont.monospacedDigitSystemFont(ofSize: Self.fontSize, weight: .semibold),
              .foregroundColor: tint,
            ])
        }
        let textWidth =
          title.size().width + (count.map { Theme.Spacing.tiny + $0.size().width } ?? 0)
        idealSize = CGSize(
          width: ceil(textWidth + Theme.Spacing.small * 2),
          height: ceil(title.size().height + NeedsYouCapsule.verticalPadding * 2))
        image.isHidden = true
      case .working: showSymbol("progress.indicator", size: 13)
      case .background: showSymbol("terminal", size: 13)
      case .failed: showSymbol("exclamationmark.circle", size: 13)
      case .disconnected, .sandboxOff: showSymbol(SidebarMarker.disconnectedSymbol, size: 13)
      case .unread: showSymbol("circle.fill", size: 6)
      }
      refreshSpinner()
      needsLayout = true
      needsDisplay = true
    }

    private func showSymbol(_ name: String, size: CGFloat) {
      image.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
      image.contentTintColor =
        markerAppearance?.tint == .secondary
        ? .secondaryLabelColor : markerAppearance.map { NSColor($0.tint) }
      image.isHidden = false
      idealSize = CGSize(width: size, height: size)
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let title, let fill = markerAppearance?.fill, let surface = markerAppearance?.surface
      else {
        return
      }
      let radius = bounds.height / 2
      let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
      NSColor(surface).setFill()
      path.fill()
      NSColor(fill).setFill()
      path.fill()
      let labelX = bounds.minX + Theme.Spacing.small
      let labelY = floor(bounds.midY - title.size().height / 2)
      title.draw(at: CGPoint(x: labelX, y: labelY))
      count?.draw(at: CGPoint(x: labelX + title.size().width + Theme.Spacing.tiny, y: labelY))
    }

    override func layout() {
      super.layout()
      image.frame = bounds
      spinner?.frame = bounds
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      let notice = NSWindow.didChangeOcclusionStateNotification
      NotificationCenter.default.removeObserver(self, name: notice, object: nil)
      if let newWindow {
        NotificationCenter.default.addObserver(
          self, selector: #selector(refreshSpinner), name: notice, object: newWindow)
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      refreshSpinner()
    }

    override func viewDidHide() {
      super.viewDidHide()
      refreshSpinner()
    }

    override func viewDidUnhide() {
      super.viewDidUnhide()
      refreshSpinner()
    }

    @objc private func refreshSpinner() {
      let visible = unsafe window?.occlusionState.contains(.visible) == true
      if markerAppearance?.animates == true, visible, !isHiddenOrHasHiddenAncestor {
        image.isHidden = true
        guard spinner == nil else { return }
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .mini
        indicator.setAccessibilityElement(false)
        addSubview(indicator)
        indicator.frame = bounds
        indicator.startAnimation(nil)
        spinner = indicator
        image.isHidden = true
      } else if let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
        image.isHidden = title != nil
      }
    }
  }
#endif
