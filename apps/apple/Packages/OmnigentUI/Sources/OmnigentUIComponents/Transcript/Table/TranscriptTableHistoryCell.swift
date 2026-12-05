#if os(macOS)
  import AppKit
  import SwiftUI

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
    private var spinner: NSProgressIndicator?
    private var caption: NSTextField?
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
      spinner?.isHidden = !showsProgress
      caption?.isHidden = !showsProgress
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
      let (indicator, label) = progressControls()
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
      if initialRead, let values = style.environment.values {
        font = (values.font ?? .body).resolve(in: values.fontResolutionContext).ctFont as NSFont
      } else {
        font = .systemFont(ofSize: NSFont.systemFontSize)
      }
      if label.font != font { label.font = font }
      indicator.frame = centered(indicator.fittingSize, at: top, width: width, available: available)
      let labelWidth = initialRead ? available : min(available, label.intrinsicContentSize.width)
      let spacing = initialRead ? font.capHeight / 2 : Theme.Spacing.small
      let proposal = NSRect(x: 0, y: 0, width: max(1, labelWidth), height: .greatestFiniteMagnitude)
      let height =
        label.cell?.cellSize(forBounds: proposal).height ?? label.intrinsicContentSize.height
      label.frame = centered(
        NSSize(width: labelWidth, height: ceil(height)),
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
        section, expanded: expanded, environment: style.environment.values ?? EnvironmentValues(),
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

    private func progressControls() -> (NSProgressIndicator, NSTextField) {
      if let spinner, let caption { return (spinner, caption) }
      let caption = NSTextField(wrappingLabelWithString: "")
      caption.alignment = .center
      caption.textColor = .secondaryLabelColor
      caption.setAccessibilityElement(false)
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.isIndeterminate = true
      spinner.isDisplayedWhenStopped = true
      addSubview(spinner)
      addSubview(caption)
      self.spinner = spinner
      self.caption = caption
      return (spinner, caption)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateAnimation()
    }

    private func updateAnimation() {
      let active = unsafe spinner?.isHidden == false && window != nil
      guard active != animating else { return }
      animating = active
      if active { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
    }

    func settle() {}
  }
#endif
