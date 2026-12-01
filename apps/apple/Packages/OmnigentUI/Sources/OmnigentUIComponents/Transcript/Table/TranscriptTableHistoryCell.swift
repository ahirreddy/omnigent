#if os(macOS)
  import AppKit

  /// The top of a nonempty transcript when only the history control is needed.
  final class TranscriptTableHistoryCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    private(set) var idealHeight: CGFloat = 0
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?

    private let style: TranscriptTableTextStyle
    private var styleSerial = -1
    private let loadOlder: () -> Void
    private var history = TranscriptTableHeader.History.none
    private var button: NSButton?
    private var spinner: NSProgressIndicator?
    private var caption: NSTextField?
    private var animating = false

    init(style: TranscriptTableTextStyle, loadOlder: @escaping () -> Void) {
      self.style = style
      self.loadOlder = loadOlder
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || styleSerial != style.serial, case .header(let header) = row.content
      else { return }
      styleSerial = style.serial
      shown = next
      kind = .native(.header)
      history = header.history
      let top = TranscriptTableHeaderView.topPadding(isCLI: header.isCLI)
      let gap = TranscriptTableHeaderView.rowGap(isCLI: header.isCLI)
      let available = header.isCLI ? max(0, width) : style.metrics(width: width).columnWidth
      button?.isHidden = history != .offersOlder
      spinner?.isHidden = history != .loading
      caption?.isHidden = history != .loading
      switch history {
      case .none:
        idealHeight = top
      case .offersOlder:
        let control = historyButton()
        let size = control.intrinsicContentSize
        control.frame = centered(size, at: top, width: width, available: available)
        idealHeight = control.frame.maxY + gap
      case .loading:
        let (indicator, label) = progressControls()
        indicator.frame = centered(
          indicator.fittingSize, at: top, width: width, available: available)
        let labelWidth = min(available, label.intrinsicContentSize.width)
        let proposal = NSRect(
          x: 0, y: 0, width: max(1, labelWidth), height: .greatestFiniteMagnitude)
        let height =
          label.cell?.cellSize(forBounds: proposal).height ?? label.intrinsicContentSize.height
        label.frame = centered(
          NSSize(width: labelWidth, height: ceil(height)),
          at: indicator.frame.maxY + Theme.Spacing.small,
          width: width, available: available)
        idealHeight = label.frame.maxY + gap
      }
      updateAnimation()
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
      let caption = NSTextField(wrappingLabelWithString: TranscriptTableHeader.History.loadingTitle)
      caption.alignment = .center
      caption.textColor = .secondaryLabelColor
      caption.setAccessibilityElement(false)
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isIndeterminate = true
      spinner.setAccessibilityLabel(caption.stringValue)
      spinner.setAccessibilityIdentifier(TranscriptTableHeader.History.loadingIdentifier)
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
      let active = unsafe history == .loading && window != nil
      guard active != animating else { return }
      animating = active
      if active { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
    }

    func settle() {}
  }
#endif
