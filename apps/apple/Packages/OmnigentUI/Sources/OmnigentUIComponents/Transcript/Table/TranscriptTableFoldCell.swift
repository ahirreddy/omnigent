#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore

  extension TranscriptTableRow {
    /// Rows with a dedicated cell when no text or activity renderer handled them.
    nonisolated var usesNativeCell: Bool {
      switch content {
      case .segment(let entry):
        if case .worked = entry.segment { return true }
        return nativeToolKind != nil
      case .header(let header):
        return header.usesNativeHistoryCell
      case .footer(let footer):
        return footer.usesNativeWorkingLine
      case .block:
        return false
      }
    }
  }

  /// Reader choices live with the table so they follow a row when its cell is reused.
  /// Both fold renderers share the same disclosure key, and prompts use their row id.
  @MainActor
  final class TranscriptTableFolds {
    let disclosures: TranscriptDisclosures

    init(disclosures: TranscriptDisclosures = TranscriptDisclosures()) {
      self.disclosures = disclosures
    }

    /// Whether fold `key` is open: as the reader left it, else open while its turn is live.
    func isExpanded(_ key: String, isLive: Bool) -> Bool {
      disclosures.madeChoice(key) ?? isLive
    }

    func setExpanded(_ isExpanded: Bool, for key: String) {
      disclosures.choice(key).isExpanded = isExpanded
    }
  }

  /// A closed fold only needs the button and divider. Its rows mount on demand.
  final class TranscriptTableFoldCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?

    let style: TranscriptTableTextStyle
    let folds: TranscriptTableFolds
    let button = TranscriptTableFoldButton()
    let divider = TranscriptTableRuleView()
    /// The open fold's items.
    var itemsView: NSView? { toolItems ?? mixedItems as NSView? ?? fittedItems as NSView? }
    private var mixedItems: TranscriptWorkedContent?
    private var toolItems: TranscriptTableFoldToolGroup?
    private var fittedItems: TranscriptTableFoldItemsView?
    private var fold: Fold?
    private var styleSerial = -1
    private var width: CGFloat = 0
    private var height: CGFloat = 0

    /// A hairline spanning the column.
    static let dividerHeight: CGFloat = 1

    private struct Fold {
      var id: String
      var items: [TranscriptItem]
      var decorations: [String: MessageDecoration]
      var isLive: Bool

      /// Where the reader's choice is kept.
      var key: String { WorkedFold.disclosureKey(items: items) }
    }

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.style = style
      self.folds = folds
      super.init(frame: .zero)
      addSubview(button)
      addSubview(divider)
      button.toggled = { [weak self] in self?.toggle() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// Whether the fold it shows is open.
    var isExpanded: Bool {
      guard let fold else { return false }
      return folds.isExpanded(fold.key, isLive: fold.isLive)
    }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      if next == shown, styleSerial == style.serial {
        // A separate fitting cell may still hold the height from before the reader opened a child.
        if toolItems != nil || mixedItems != nil || button.isExpanded != isExpanded {
          height = layOut()
        }
        return
      }
      guard case .segment(let entry) = row.content,
        case .worked(_, _, let items, let isLive) = entry.segment
      else { return }
      let isRestyle = next == shown
      shown = next
      kind = .native(row.kind)
      styleSerial = style.serial
      self.width = width
      fold = Fold(id: row.id, items: items, decorations: entry.decorations, isLive: isLive)
      button.show(
        title: WorkedFold.title(items: items), identifier: items.first?.id ?? "empty",
        tooltip: entry.duration.map(TurnElapsed.worked), size: style.labelSize,
        hover: style.palette?.hover)
      let previous = height
      height = layOut()
      if isRestyle, abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }

    var idealHeight: CGFloat { height }

    /// Its height is known at show; an open fold's items report their own changes.
    func settle() {}

    /// Places the button, the hairline and an open fold's items; returns the row's height.
    private func layOut() -> CGFloat {
      guard let fold else { return 0 }
      let metrics = style.metrics(width: width)
      let isExpanded = folds.isExpanded(fold.key, isLive: fold.isLive)
      button.isExpanded = isExpanded
      let size = button.fittingSize
      button.frame = CGRect(x: metrics.columnX, y: 0, width: size.width, height: size.height)
      var bottom = size.height + Theme.Spacing.small
      divider.frame = CGRect(
        x: metrics.columnX, y: bottom, width: metrics.columnWidth, height: Self.dividerHeight)
      bottom += Self.dividerHeight
      if isExpanded {
        let (view, itemsHeight) = showItems(fold, width: metrics.columnWidth)
        bottom += Theme.Spacing.small
        view.frame = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth, height: itemsHeight)
        bottom += itemsHeight
      } else {
        removeMixedItems()
        removeToolItems()
        removeFittedItems()
      }
      return (bottom + Theme.Spacing.row).rounded(.up)
    }

    private func showItems(_ fold: Fold, width: CGFloat) -> (NSView, CGFloat) {
      if style.usesNativeTableGrid, let row = TranscriptTableRow.toolGroup(in: fold.items),
        let shown
      {
        removeMixedItems()
        removeFittedItems()
        let view =
          toolItems ?? TranscriptTableFoldToolGroup(style: style, disclosures: folds.disclosures)
        if toolItems == nil {
          toolItems = view
          view.group.idealSizeChanged = { [weak self] _ in self?.itemsSizeChanged() }
          addSubview(view)
        }
        view.show(row, version: shown.version, width: width)
        return (view, view.group.idealHeight)
      }
      if style.usesNativeTableGrid, let shown {
        let view =
          mixedItems ?? TranscriptWorkedContent(style: style, disclosures: folds.disclosures)
        if view.show(fold.items, id: fold.id, version: shown.version, width: width) {
          removeToolItems()
          removeFittedItems()
          if mixedItems == nil {
            mixedItems = view
            view.changed = { [weak self] in self?.itemsSizeChanged() }
            addSubview(view)
          }
          return (view, view.height)
        }
      }
      removeMixedItems()
      removeToolItems()
      let view = fittedItems ?? TranscriptTableFoldItemsView.make(environment: style.environment)
      if fittedItems == nil {
        fittedItems = view
        view.sizeChanged = { [weak self] in self?.itemsSizeChanged() }
        addSubview(view)
      }
      view.show(id: fold.id, items: fold.items, decorations: fold.decorations, width: width)
      return (view, view.idealHeight)
    }

    private func removeMixedItems() {
      mixedItems?.changed = nil
      mixedItems?.removeFromSuperview()
      mixedItems = nil
    }

    private func removeFittedItems() {
      fittedItems?.sizeChanged = nil
      fittedItems?.removeFromSuperview()
      fittedItems = nil
    }

    private func removeToolItems() {
      toolItems?.group.idealSizeChanged = nil
      toolItems?.removeFromSuperview()
      toolItems = nil
    }

    /// An open fold's items took another height: the cell lays out again and tells the table.
    private func itemsSizeChanged() {
      let previous = height
      height = layOut()
      if abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }

    /// The reader opened or closed the fold.
    private func toggle() {
      guard let fold else { return }
      folds.setExpanded(!isExpanded, for: fold.key)
      let previous = height
      height = layOut()
      if let itemsView { button.reveal(itemsView) }
      if abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }
  }

  /// The fitted contents of an open fold.
  final class TranscriptTableFoldItemsView: TranscriptTablePieceView<TranscriptTableFoldItemsRoot> {
    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableFoldItemsView {
      TranscriptTableFoldItemsView(
        rootView: TranscriptTableFoldItemsRoot(
          id: nil, items: [], decorations: [:], width: 0, environment: environment))
    }

    /// Shows fold `id`'s items at `width`, unless it shows them already.
    func show(
      id: String, items: [TranscriptItem], decorations: [String: MessageDecoration],
      width: CGFloat
    ) {
      let root = rootView
      guard
        id != root.id || items != root.items || decorations != root.decorations
          || width != root.width
      else { return }
      present(
        TranscriptTableFoldItemsRoot(
          id: id, items: items, decorations: decorations, width: width,
          environment: root.environment))
    }
  }

  // MARK: - TranscriptTableFoldButton

  /// Draw the fold as one accessible control so scrolling mounts just one view per button.
  final class TranscriptTableFoldButton: NSView {
    var toggled: (() -> Void)?
    let title = NSTextFieldCell(textCell: "")
    private var titleSize: NSSize = .zero
    private var area: NSTrackingArea?
    private var isHovered = false
    private var hoverColor: NSColor?
    private var size: CGFloat = 0
    @objc dynamic private var hoverOpacity: CGFloat = 0 {
      didSet { needsDisplay = true }
    }
    @objc dynamic private var chevronAngle: CGFloat = 0 {
      didSet { needsDisplay = true }
    }

    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
      if key == #keyPath(chevronAngle) || key == #keyPath(hoverOpacity) {
        return CABasicAnimation()
      }
      return super.defaultAnimation(forKey: key)
    }

    /// The inset between the field's frame and the first glyph.
    static let labelInset: CGFloat = 2

    var isExpanded = false {
      didSet {
        guard isExpanded != oldValue else { return }
        chevronAngle = isExpanded ? -.pi / 2 : 0
        setAccessibilityValue(isExpanded ? "Expanded" : "Collapsed")
      }
    }

    init() {
      super.init(frame: .zero)
      title.textColor = Self.labelColor
      title.lineBreakMode = .byClipping
      title.usesSingleLineMode = true
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityValue("Collapsed")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    /// Shows a fold's title at the transcript's label size.
    func show(
      title text: String, identifier: String, tooltip: String?, size: CGFloat, hover: NSColor?
    ) {
      if title.stringValue != text || size != self.size {
        title.stringValue = text
        if size != self.size {
          self.size = size
          title.font = .systemFont(ofSize: size)
        }
        let measured = title.attributedStringValue.size()
        titleSize = NSSize(width: ceil(measured.width), height: ceil(measured.height))
        needsDisplay = true
      }
      toolTip = tooltip
      hoverColor = hover
      if isHovered { needsDisplay = true }
      setAccessibilityLabel(text)
      setAccessibilityIdentifier("worked-fold-\(identifier)")
    }

    private static let labelColor = NSColor(name: nil) { _ in
      NSColor.labelColor.withAlphaComponent(0.76)
    }
    private static let symbolStyle = NSImage.SymbolConfiguration(
      pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
    static let chevronImage = NSImage(
      systemSymbolName: "chevron.right", accessibilityDescription: nil)?
      .withSymbolConfiguration(symbolStyle)
    private static let tintedChevron = chevronImage?.withSymbolConfiguration(
      symbolStyle.applying(.init(paletteColors: [.labelColor])))

    static func controlHeight(font: NSFont) -> CGFloat {
      let text = (font.ascender - font.descender + font.leading).rounded(.up)
      let content = max(text, chevronImage?.size.height ?? 0)
      return max(Theme.Control.target, content + 2 * Theme.Spacing.extraSmall)
    }

    override var fittingSize: NSSize {
      let font = title.font ?? .systemFont(ofSize: size)
      // The expanded arrow is wider than the upright symbol.
      let symbol = Self.chevronImage?.size ?? .zero
      return NSSize(
        width: titleSize.width + Theme.Spacing.small + max(symbol.width, symbol.height),
        height: Self.controlHeight(font: font))
    }

    override func draw(_ dirtyRect: NSRect) {
      if hoverOpacity > 0, let hoverColor {
        hoverColor.withAlphaComponent(hoverColor.alphaComponent * hoverOpacity).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
          .fill()
      }
      let label = CGRect(
        x: -Self.labelInset, y: ((bounds.height - titleSize.height) / 2).rounded(),
        width: titleSize.width + 2 * Self.labelInset, height: titleSize.height)
      title.draw(withFrame: label, in: self)
      guard let image = Self.tintedChevron, let context = NSGraphicsContext.current?.cgContext
      else {
        return
      }
      let rect = CGRect(
        x: titleSize.width + Theme.Spacing.small,
        y: ((bounds.height - image.size.height) / 2).rounded(),
        width: image.size.width, height: image.size.height)
      context.saveGState()
      defer { context.restoreGState() }
      if chevronAngle != 0 {
        context.translateBy(x: rect.midX, y: rect.midY)
        context.rotate(by: chevronAngle)
        context.translateBy(x: -rect.midX, y: -rect.midY)
      }
      image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.7)
    }

    /// Fades `content` in as the fold opens, and turns the chevron, unless motion is reduced.
    func reveal(_ content: NSView) {
      guard Self.animates else { return }
      let rotation = chevronAngle
      chevronAngle = isExpanded ? 0 : -.pi / 2
      content.alphaValue = 0
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.2
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animator().chevronAngle = rotation
        content.animator().alphaValue = 1
      }
    }

    /// Whether views animate: not with reduced motion, nor in tests.
    static var animates: Bool {
      Theme.Motion.isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
      frame.contains(point) ? self : nil
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      // One area that follows the visible rect, so scrolling rebuilds nothing.
      guard area == nil else { return }
      let area = NSTrackingArea(
        rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      self.area = area
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }

    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
      guard hovered != isHovered else { return }
      isHovered = hovered
      let alpha: CGFloat = hovered ? 1 : 0
      guard Self.animates else {
        hoverOpacity = alpha
        return
      }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.16
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animator().hoverOpacity = alpha
      }
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
      guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      toggled?()
    }

    override func accessibilityPerformPress() -> Bool {
      toggled?()
      return true
    }
  }

  /// A separator hairline below the fold header.
  final class TranscriptTableRuleView: NSView {
    init() {
      super.init(frame: .zero)
      wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
      // The effective appearance is current here, so the color resolves for it.
      layer?.backgroundColor = NSColor.separatorColor.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// The space below a transcript with an empty footer.
  final class TranscriptTableSpacerCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?

    private(set) var idealHeight: CGFloat = 0

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      shown = TranscriptTableShown(id: row.id, version: version, width: width)
      kind = .native(row.kind)
      switch row.content {
      case .footer(let footer):
        idealHeight = TranscriptTableFooterView.bottomPadding(
          isCLI: footer.isCLI, hasContent: false)
      case .segment, .block, .header: idealHeight = 0
      }
    }

    func settle() {}

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  // MARK: - TranscriptTableHistoryCell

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

  // MARK: - TranscriptTableCaptionLabel

  /// A system symbol in a Label, centered on the text's capital letters.
  struct TranscriptTableCaptionLabel {
    static let font = NSFont.preferredFont(forTextStyle: .caption1)
    static let textHeight = ceil(font.ascender - font.descender + font.leading)
    static let baseline = NSLayoutManager().defaultBaselineOffset(for: font)
    let image: NSImage?
    let imageFrame: CGRect
    let textTop: CGFloat
    let height: CGFloat

    init(symbol: String, font: NSFont = Self.font, weight: NSFont.Weight = .regular) {
      let baseline =
        font == Self.font ? Self.baseline : NSLayoutManager().defaultBaselineOffset(for: font)
      let textHeight = ceil(font.ascender - font.descender + font.leading)
      let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: weight))
      self.image = image
      let size = image?.size ?? .zero
      let top =
        image.map {
          baseline - font.capHeight / 2 - (size.height - $0.alignmentRect.midY)
        } ?? 0
      textTop = -min(0, top)
      imageFrame = CGRect(origin: CGPoint(x: 0, y: textTop + top), size: size)
      height = max(textHeight, top + size.height) + textTop
    }
  }
#endif
