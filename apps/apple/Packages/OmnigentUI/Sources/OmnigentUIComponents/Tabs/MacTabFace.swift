#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The passive face of a strip tab. The enclosing tab owns clicks, focus, menus and dragging.
  struct MacTabFace: NativeControlConfiguration, Equatable {
    let tab: TabItemState
    let selected: Bool
    let shown: Bool
    let showsIcon: Bool
    let marks: TabFaceMarks

    typealias Coordinator = Void
    typealias Control = MacTabFaceView
    func makeControl(context: Context) -> MacTabFaceView { MacTabFaceView() }

    func refresh(_ view: MacTabFaceView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacTabFaceView, context: Context)
      -> CGSize?
    {
      CGSize(width: proposal.width ?? Theme.Control.icon, height: TabMetrics.height)
    }
  }

  final class MacTabFaceView: NSView {
    private let title = NSTextField(labelWithString: "")
    private let icon = MacTabFaceIcon()
    private var audio: NSImageView?
    private let mark = MacTabStatusViews()
    private var statusWidth: CGFloat { mark.width }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      title.lineBreakMode = .byTruncatingTail
      title.usesSingleLineMode = true
      title.maximumNumberOfLines = 1
      for child in [icon, title, mark.image] {
        addSubview(child)
        child.setAccessibilityElement(false)
      }
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ face: MacTabFace, environment: NativeViewContext) {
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
      if audio == nil, face.marks.audio {
        let speaker = NSImageView()
        speaker.image = Self.symbol("speaker.wave.2.fill", size: 10)
        speaker.contentTintColor = .secondaryLabelColor
        speaker.setAccessibilityElement(false)
        addSubview(speaker)
        audio = speaker
      }
      audio?.isHidden = !face.marks.audio
      mark.show(face.marks.status, in: self, environment: environment)
      needsLayout = true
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
        mark.layout(in: statusSlot)
      }
      if let audio, !audio.isHidden {
        if statusWidth > 0 { trailing -= Theme.Spacing.extraSmall }
        trailing -= 13
        audio.frame = slot(trailing, width: 13, height: 13)
      }
      if !title.isHidden {
        if statusWidth > 0 || audio?.isHidden == false { trailing -= spacing }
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

  }
#endif
