#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A thought in a Worked fold keeps its button while its selectable Markdown opens and resizes.
  final class MacWorkedReasoning: NSView {
    private let style: TranscriptTableTextStyle
    private var state: TranscriptReasoningState
    let toggle = TranscriptMessageActionButton()
    private let icon = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let chevron = NSImageView()
    private var live: LoopingLayerHost?
    private let liveProse: TranscriptSecondaryProse
    private var prose: MacWorkedProse?
    private var detail: TranscriptTablePieceView<TranscriptReasoningDetail>?
    private(set) var height: CGFloat = 0
    private var width: CGFloat = 0
    var changed: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      liveProse = TranscriptSecondaryProse(style: style)
      state = TranscriptReasoningState(disclosures: disclosures)
      super.init(frame: .zero)
      setAccessibilityRole(.group)
      toggle.title = ""
      toggle.isBordered = false
      toggle.target = self
      toggle.action = #selector(disclose)
      chevron.image = TranscriptTableFoldButton.chevronImage
      chevron.wantsLayer = true
      icon.image = NSImage(systemSymbolName: "brain", accessibilityDescription: nil)
      for image in [icon, chevron] {
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = .secondaryLabelColor
      }
      for view in [icon, title, chevron] as [NSView] {
        addSubview(view)
        view.setAccessibilityElement(false)
      }
      title.textColor = .secondaryLabelColor
      title.lineBreakMode = .byTruncatingTail
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: Row, width: CGFloat) {
      state.show(row)
      self.width = width
      render()
    }

    @objc private func disclose() {
      guard toggle.isEnabled else { return }
      state.toggle()
      resized()
    }

    private func resized() {
      let previous = height
      render()
      if previous != height { changed?() }
    }

    private func render() {
      guard let row = state.row, let activity = row.activity, let values = style.environment.values
      else { return }
      let source = ReasoningText.text(activity)
      let enabled = source != nil || row.isStreaming
      let open = enabled && state.isExpanded
      configureHeader(row, activity: activity, values: values, enabled: enabled, open: open)
      let header = layoutHeader(streaming: row.isStreaming, enabled: enabled)
      height =
        header + detailHeight(open: open, source: source, streaming: row.isStreaming, top: header)
    }

    private func configureHeader(
      _ row: Row, activity: Activity, values: NativeViewContext, enabled: Bool, open: Bool
    ) {
      let preview = ReasoningText.preview(activity, isStreaming: row.isStreaming)
      let heading =
        preview ?? ReasoningRowView.title(isStreaming: row.isStreaming, duration: state.duration)
      let font = Theme.Typography.label
      let label = NSMutableAttributedString()
      if preview != nil {
        label.append(
          NSAttributedString(
            string: "Thinking: ",
            attributes: [
              .font: NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
            ]))
      }
      label.append(NSAttributedString(string: heading, attributes: [.font: font]))
      if title.attributedStringValue != label { title.attributedStringValue = label }
      title.maximumNumberOfLines = preview == nil ? 2 : 1
      toggle.isEnabled = enabled && values.isEnabled
      toggle.hoverColor = style.palette?.hover
      toggle.setAccessibilityRole(enabled ? .button : .staticText)
      toggle.setAccessibilityLabel(label.string)
      toggle.setAccessibilityValue(enabled ? (open ? "Expanded" : "Collapsed") : nil)
      toggle.setAccessibilityHelp(enabled ? String(localized: "Shows details") : nil)
      toggle.setAccessibilityIdentifier(enabled ? "reasoning-toggle-\(row.id)" : "")
      setAccessibilityIdentifier("reasoning-\(row.id)")
      configureLive(row.isStreaming, values: values)
      chevron.isHidden = !enabled
      chevron.frameCenterRotation = open ? -90 : 0
    }

    private func layoutHeader(streaming: Bool, enabled: Bool) -> CGFloat {
      let inset = Theme.Spacing.small
      let chevronWidth = enabled ? ceil(NSFont.preferredFont(forTextStyle: .caption1).pointSize) : 0
      let textX = inset * 2 + Theme.Control.icon
      let available = max(
        0,
        width - textX - 2 * inset - (enabled ? chevronWidth + inset : 0)
          - (streaming ? LiveIndicator.size.width + inset : 0))
      let labelHeight = ceil(
        title.cell?.cellSize(
          forBounds: CGRect(x: 0, y: 0, width: available, height: .greatestFiniteMagnitude)
        ).height ?? 0)
      let header = 2 * inset + max(labelHeight, Theme.Control.icon)
      title.frame = CGRect(x: textX, y: inset, width: available, height: labelHeight)
      icon.frame = CGRect(x: inset, y: inset, width: Theme.Control.icon, height: Theme.Control.icon)
      chevron.frame = CGRect(
        x: width - inset - chevronWidth, y: inset, width: chevronWidth, height: Theme.Control.icon)
      live?.frame = CGRect(
        x: chevron.frame.minX - inset - LiveIndicator.size.width,
        y: inset + (Theme.Control.icon - LiveIndicator.size.height) / 2,
        width: LiveIndicator.size.width, height: LiveIndicator.size.height)
      toggle.frame = CGRect(x: 0, y: 0, width: width, height: header)
      return header
    }

    private func configureLive(_ streaming: Bool, values: NativeViewContext) {
      guard streaming else {
        live?.removeFromSuperview()
        live = nil
        return
      }
      let indicator = live ?? LoopingLayerHost()
      if live == nil {
        live = indicator
        indicator.setAccessibilityElement(false)
        addSubview(indicator, positioned: .below, relativeTo: toggle)
      }
      indicator.configure(
        shape: LiveIndicator.shape, motion: LiveIndicator.motion,
        colors: LoopingColors(.secondary, for: LiveIndicator.shape, in: values),
        isAnimating: !values.accessibilityReduceMotion && values.appearsActive
          && values.windowIsActive)
    }

    private func detailHeight(open: Bool, source: String?, streaming: Bool, top: CGFloat) -> CGFloat
    {
      guard open else {
        liveProse.close()
        removeHostedDetail()
        prose?.removeFromSuperview()
        prose = nil
        return 0
      }
      let detailWidth = max(0, width - Theme.Spacing.section - Theme.Spacing.small)
      let live = streaming && detailWidth >= MessageTextContentView.minimumWidth
      if let height = liveProse.show(
        live ? source : nil, streaming: true, in: self,
        at: CGPoint(x: Theme.Spacing.section, y: top),
        width: detailWidth)
      {
        removeHostedDetail()
        prose?.removeFromSuperview()
        prose = nil
        return height + Theme.Spacing.small
      }
      if !streaming, let source, let palette = style.palette, style.isEnabled,
        style.environment.values?.markdownOutputRendering == .rich,
        detailWidth >= MessageTextContentView.minimumWidth
      {
        if prose?.source != source || prose?.style != palette.style {
          prose?.removeFromSuperview()
          prose = MacWorkedProse(source, palette: palette, environment: style.environment)
          if let prose { addSubview(prose) }
        }
        if let prose {
          removeHostedDetail()
          return prose.place(width: detailWidth, top: top) + Theme.Spacing.small
        }
      }
      prose?.removeFromSuperview()
      prose = nil
      return hostedHeight(source: source ?? "", streaming: streaming, width: detailWidth, top: top)
    }

    private func removeHostedDetail() {
      detail?.sizeChanged = nil
      detail?.removeFromSuperview()
      detail = nil
    }

    private func hostedHeight(source: String, streaming: Bool, width: CGFloat, top: CGFloat)
      -> CGFloat
    {
      let content = TranscriptReasoningDetail(
        source: source, streaming: streaming, environment: style.environment, width: width)
      let host = detail ?? TranscriptTablePieceView(rootView: content)
      if detail == nil {
        detail = host
        host.sizeChanged = { [weak self] in self?.resized() }
        addSubview(host)
      } else if host.rootView.width != content.width
        || host.rootView.source != source
        || host.rootView.streaming != streaming
      {
        host.present(content)
      }
      let height = host.idealHeight
      host.frame = CGRect(x: Theme.Spacing.section, y: top, width: content.width, height: height)
      return height + Theme.Spacing.small
    }

  }
#endif
