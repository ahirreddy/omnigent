#if os(macOS)
  import AppKit
  import SwiftUI

  /// The passive face of a strip tab. The enclosing tab owns clicks, focus, menus and dragging.
  struct MacTabFace: NSViewRepresentable, Equatable {
    let tab: TabItemState
    let selected: Bool
    let shown: Bool
    let showsIcon: Bool
    let marks: TabFaceMarks

    func makeNSView(context: Context) -> MacTabFaceView { MacTabFaceView() }

    func updateNSView(_ view: MacTabFaceView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacTabFaceView, context: Context)
      -> CGSize?
    {
      CGSize(width: proposal.width ?? Theme.Control.icon, height: TabMetrics.height)
    }
  }

  final class MacTabFaceView: NSView {
    private let title = NSTextField(labelWithString: "")
    private let icon = MacTabFaceIcon()
    private let audio = NSImageView()
    private let status = NSImageView()
    private var spinner: NSProgressIndicator?
    private var live: LoopingLayerHost?
    private var statusWidth: CGFloat = 0
    private var lastMark: TabStatus?

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      title.lineBreakMode = .byTruncatingTail
      title.usesSingleLineMode = true
      title.maximumNumberOfLines = 1
      audio.image = Self.symbol("speaker.wave.2.fill", size: 10)
      audio.contentTintColor = .secondaryLabelColor
      for child in [icon, title, audio, status] {
        addSubview(child)
        child.setAccessibilityElement(false)
      }
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ face: MacTabFace, environment: EnvironmentValues) {
      icon.isHidden = !face.showsIcon
      if face.showsIcon { icon.show(face.tab, selected: face.selected, environment: environment) }
      title.isHidden = face.tab.isPinned
      if !face.tab.isPinned {
        if title.stringValue != face.tab.displayTitle { title.stringValue = face.tab.displayTitle }
        let font = NSFont.systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize,
          weight: face.selected || face.shown ? .medium : .regular)
        if title.font != font { title.font = font }
        title.textColor = face.selected ? .labelColor : .secondaryLabelColor
      }
      audio.isHidden = !face.marks.audio
      showMark(face.marks.status, environment: environment)
      needsLayout = true
    }

    private func showActivity(_ mark: TabStatus, environment: EnvironmentValues) {
      if mark == .terminalActivity {
        let host = live ?? LoopingLayerHost()
        if live == nil {
          addSubview(host)
          live = host
        }
        let shape = LoopingShape.dot(diameter: 7)
        host.configure(
          shape: shape, motion: .fade(low: 0.3, duration: 0.7),
          colors: LoopingColors(Theme.running, for: shape, in: environment),
          isAnimating: !environment.accessibilityReduceMotion && environment.appearsActive
            && environment.windowIsActive)
      } else if let live {
        live.removeFromSuperview()
        self.live = nil
      }
      let spinning = mark == .running || mark == .loading
      if spinning && spinner == nil {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .mini
        indicator.isDisplayedWhenStopped = false
        addSubview(indicator)
        indicator.startAnimation(nil)
        spinner = indicator
      } else if !spinning, let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
      }
    }

    private func showMark(_ mark: TabStatus, environment: EnvironmentValues) {
      showActivity(mark, environment: environment)
      status.isHidden = spinner != nil || mark == .terminalActivity || mark == .none
      switch mark {
      case .needsYou, .unread:
        if lastMark != mark { status.image = Self.dot }
        status.contentTintColor = NSColor(
          (mark == .needsYou ? Theme.attention : Theme.unread).resolve(in: environment))
        statusWidth = 7
      case .failed, .exited:
        if lastMark != mark {
          status.image = Self.symbol(
            mark == .failed ? "exclamationmark.triangle.fill" : "stop.circle", size: 10)
        }
        status.contentTintColor =
          mark == .failed ? NSColor(Theme.failure.resolve(in: environment)) : .secondaryLabelColor
        statusWidth = 12
      case .running, .loading: statusWidth = 12
      case .terminalActivity: statusWidth = 7
      case .none: statusWidth = 0
      }
      lastMark = mark
    }

    override func layout() {
      super.layout()
      let spacing = Theme.Spacing.small - 2
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func slot(_ offset: CGFloat, width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(
          x: rtl ? bounds.width - offset - width : offset,
          y: ((bounds.height - height) / 2).rounded(),
          width: width, height: height)
      }
      var leading: CGFloat = 0
      var trailing = bounds.width
      if !icon.isHidden {
        let size = Theme.Control.icon
        icon.frame = slot(0, width: size, height: size)
        leading += size + spacing
      }
      if statusWidth > 0 {
        trailing -= statusWidth
        let statusSlot = slot(trailing, width: statusWidth, height: statusWidth)
        status.frame = statusSlot
        spinner?.frame = statusSlot
        live?.frame = statusSlot
      }
      if !audio.isHidden {
        if statusWidth > 0 { trailing -= Theme.Spacing.extraSmall }
        trailing -= 13
        audio.frame = slot(trailing, width: 13, height: 13)
      }
      if !title.isHidden {
        if statusWidth > 0 || !audio.isHidden { trailing -= spacing }
        title.frame = slot(
          leading, width: max(0, trailing - leading),
          height: title.intrinsicContentSize.height)
      }
    }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage?
    {
      NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    private static let dot: NSImage = {
      let image = NSImage(size: NSSize(width: 7, height: 7), flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(ovalIn: rect).fill()
        return true
      }
      image.isTemplate = true
      return image
    }()
  }
#endif
