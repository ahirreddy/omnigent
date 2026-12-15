#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Shared by the reusable history cell and the standalone empty transcript.
  @MainActor struct TranscriptHistoryProgress {
    let indicator = NSProgressIndicator()
    let label = NSTextField(wrappingLabelWithString: "")

    init() {
      label.alignment = .center
      label.textColor = .secondaryLabelColor
      label.setAccessibilityElement(false)
      indicator.style = .spinning
      indicator.isIndeterminate = true
      indicator.isDisplayedWhenStopped = true
    }

    func configure(initialRead: Bool, in context: NativeViewContext?) -> CGFloat {
      let title =
        initialRead ? EmptyTranscriptView.loadingTitle : TranscriptTableHeader.History.loadingTitle
      if label.stringValue != title {
        label.stringValue = title
        indicator.controlSize = initialRead ? .regular : .small
        indicator.setAccessibilityIdentifier(
          initialRead
            ? EmptyTranscriptView.loadingIdentifier
            : TranscriptTableHeader.History.loadingIdentifier)
        indicator.setAccessibilityLabel(title)
      }
      let font: NSFont
      if initialRead, let context {
        font = context.font(.body)
      } else {
        font = .systemFont(ofSize: NSFont.systemFontSize)
      }
      if label.font != font { label.font = font }
      return initialRead ? font.capHeight / 2 : Theme.Spacing.small
    }

    func initialView(in context: NativeViewContext) -> NativeStack {
      let spacing = configure(initialRead: true, in: context)
      let stack = NativeStack(
        .vertical, spacing: spacing, alignment: .center, views: [indicator, label])
      stack.attachmentDidChange = { [weak indicator] attached in
        if attached { indicator?.startAnimation(nil) } else { indicator?.stopAnimation(nil) }
      }
      return stack
    }
  }

  /// The transcript's initial loading caption and its older-history controls.
  final class TranscriptTableHistoryCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    private(set) var idealHeight: CGFloat = 0
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?

    private let style: TranscriptTableTextStyle
    private let cli: TranscriptTableCLIStyle
    private let folds: TranscriptTableFolds
    private var plan: MacPlanCardView?
    private var styleSerial = -1
    private let loadOlder: () -> Void
    private var history = TranscriptTableHeader.History.none
    private var button: NSButton?
    private var progress: TranscriptHistoryProgress?
    private var animating = false

    init(
      style: TranscriptTableTextStyle, cli: TranscriptTableCLIStyle, folds: TranscriptTableFolds,
      loadOlder: @escaping () -> Void
    ) {
      self.cli = cli
      self.folds = folds
      self.style = style
      self.loadOlder = loadOlder
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard case .header(let header) = row.content else { return }
      let serial = header.plan == nil ? style.serial : cli.serial
      let choice = header.plan.map { folds.isExpanded(PlanCard.disclosureKey($0), isLive: false) }
      guard next != shown || styleSerial != serial || choice != plan?.expanded
      else { return }
      styleSerial = serial
      shown = next
      kind = .native(.header)
      history = header.history
      let top = TranscriptTableHeaderView.topPadding(isCLI: header.isCLI)
      let gap = TranscriptTableHeaderView.rowGap(isCLI: header.isCLI)
      let available = header.isCLI ? max(0, width) : style.metrics(width: width).columnWidth
      let initialRead = header.empty != nil
      let showsProgress = initialRead || history == .loading
      button?.isHidden = history != .offersOlder
      progress?.indicator.isHidden = !showsProgress
      progress?.label.isHidden = !showsProgress
      if showsProgress {
        let padding = initialRead ? EmptyTranscriptView.loadingPadding : 0
        idealHeight =
          layoutProgress(
            initialRead: initialRead, at: top + padding, width: width, available: available)
          + padding + gap
      } else if history == .offersOlder {
        let control = historyButton()
        control.frame = centered(
          control.intrinsicContentSize, at: top, width: width, available: available)
        idealHeight = control.frame.maxY + gap
      } else {
        idealHeight = top
      }
      if let section = header.plan {
        let plan = plan ?? MacPlanCardView(frame: .zero)
        if unsafe plan.superview == nil { addSubview(plan) }
        self.plan = plan
        showPlan(section, in: plan, width: width, top: idealHeight, gap: gap)
      } else {
        plan?.removeFromSuperview()
        plan = nil
      }
      updateAnimation()
    }

    private func layoutProgress(
      initialRead: Bool, at top: CGFloat, width: CGFloat, available: CGFloat
    )
      -> CGFloat
    {
      let controls = progressControls()
      let spacing = controls.configure(initialRead: initialRead, in: style.environment.values)
      let indicator = controls.indicator
      let label = controls.label
      indicator.frame = centered(
        indicator.contentSizeThatFits(), at: top, width: width, available: available)
      let labelWidth = initialRead ? available : min(available, label.intrinsicContentSize.width)
      let height = label.contentSizeThatFits(width: labelWidth).height
      label.frame = centered(
        NSSize(width: labelWidth, height: height),
        at: indicator.frame.maxY + spacing,
        width: width, available: available)
      return ceil(label.frame.maxY)
    }

    private func showPlan(
      _ section: EventSection, in plan: MacPlanCardView, width: CGFloat, top: CGFloat, gap: CGFloat
    ) {
      let key = PlanCard.disclosureKey(section)
      let expanded = folds.isExpanded(key, isLive: false)
      let choose: (Bool) -> Void = { [weak self, weak plan] expanded in
        guard let self, let plan else { return }
        self.folds.setExpanded(expanded, for: key)
        self.showPlan(section, in: plan, width: width, top: top, gap: gap)
        self.idealSizeChanged?(self)
      }
      plan.update(
        section, expanded: expanded, environment: style.environment.values ?? NativeViewContext(),
        choose: choose)
      let column = cli.column(width: width)
      let size = plan.size(at: column.width)
      plan.frame = NSRect(x: column.leading, y: top, width: size.width, height: size.height)
      idealHeight = plan.frame.maxY + gap
    }

    private func centered(_ size: NSSize, at top: CGFloat, width: CGFloat, available: CGFloat)
      -> NSRect
    {
      let fittedWidth = min(available, max(0, ceil(size.width)))
      return NSRect(
        x: floor((width - fittedWidth) / 2), y: top, width: fittedWidth, height: ceil(size.height))
    }

    private func historyButton() -> NSButton {
      if let button { return button }
      let button = NSButton(
        title: TranscriptTableHeader.History.loadTitle, target: self, action: #selector(requestPage)
      )
      button.isBordered = false
      button.image = NSImage(
        systemSymbolName: TranscriptTableHeader.History.loadSymbol, accessibilityDescription: nil)
      button.imagePosition = .imageLeading
      button.contentTintColor = .controlAccentColor
      button.setAccessibilityIdentifier(TranscriptTableHeader.History.loadIdentifier)
      addSubview(button)
      self.button = button
      return button
    }

    @objc private func requestPage() {
      if history == .offersOlder { loadOlder() }
    }

    private func progressControls() -> TranscriptHistoryProgress {
      if let progress { return progress }
      let controls = TranscriptHistoryProgress()
      addSubview(controls.indicator)
      addSubview(controls.label)
      progress = controls
      return controls
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateAnimation()
    }

    private func updateAnimation() {
      let spinner = progress?.indicator
      let active = unsafe spinner?.isHidden == false && window != nil
      guard active != animating else { return }
      animating = active
      if active { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
    }

    func settle() {}
  }
#endif
