import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  typealias TranscriptTableFoldCell = TranscriptFoldCell
  typealias TranscriptFoldHeaderButton = TranscriptTableFoldButton
#else
  import UIKit
  typealias TranscriptCollectionFoldView = TranscriptFoldCell
  typealias TranscriptFoldHeaderButton = UIButton
#endif

/// Collapsible turn-work fold whose header and divider stay mounted while items load on demand.
final class TranscriptFoldCell: TranscriptNativeCellView, TranscriptFlashRow {
  let style: TranscriptNativeTextStyle
  fileprivate let disclosures: TranscriptDisclosures
  let button: TranscriptFoldHeaderButton
  let divider = NativeRule(.horizontal)
  fileprivate var mixed: TranscriptWorkedContent?
  fileprivate var toolItems: TranscriptTableFoldToolGroup?
  fileprivate var toolRow: TranscriptTableRow?
  fileprivate var items: [TranscriptItem] = []
  fileprivate var decorations: [String: MessageDecoration] = [:]
  fileprivate var title = ""
  fileprivate var isLive = false
  fileprivate var expanded = false
  private var styleSerial = -1
  fileprivate var rtl = false
  private(set) var shown: TranscriptTableShown?
  var kind: TranscriptTableCellKind? { .native(.worked) }
  var flashView: NativeView?
  var flashingRowID: String?
  var flashFading: Task<Void, Never>?

  #if os(macOS)
    fileprivate var fittedItems: TranscriptTableFoldItemsView?
  #else
    fileprivate let tooltip = UIToolTipInteraction()
    fileprivate let hostedDetails = TranscriptCollectionHostedContent()
    fileprivate var reasoning: MobileReasoningFold?
  #endif

  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    self.style = style
    self.disclosures = disclosures
    button = TranscriptFoldCell.makeHeaderButton()
    super.init(frame: .zero)
    addSubview(button)
    addSubview(divider)
    configureHeaderButton()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  var isExpanded: Bool {
    guard !items.isEmpty else { return false }
    return disclosures.madeChoice(WorkedFold.disclosureKey(items: items)) ?? isLive
  }

  var flashFrame: CGRect {
    CGRect(x: divider.frame.minX, y: 0, width: divider.frame.width, height: contentHeight)
      .insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
  }

  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard case .segment(let entry) = row.content,
      case .worked(_, _, let items, let live) = entry.segment
    else { return }
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    let open = disclosures.madeChoice(WorkedFold.disclosureKey(items: items)) ?? live
    let nextRTL = style.environment.values?.layoutDirection == .rightToLeft
    if shown == next, styleSerial == style.serial, expanded == open, rtl == nextRTL {
      refreshVisibleDetailsIfNeeded()
      return
    }
    let isRestyle = shown == next
    if row.id != shown?.id || version != shown?.version {
      if row.id != shown?.id {
        removeToolItems()
        removeMixed()
        clearPlatformDetails()
      }
      self.items = items
      toolRow = TranscriptTableRow.toolGroup(in: items)
      decorations = entry.decorations
      title = WorkedFold.title(items: items)
      isLive = live
      updateHeaderMetadata(items: items, duration: entry.duration)
    }
    shown = next
    styleSerial = style.serial
    rtl = nextRTL
    expanded = open
    let previous = idealHeight
    render()
    showPlatformFlash()
    if isRestyle, abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
  }

  @objc fileprivate func toggle() {
    guard !items.isEmpty else { return }
    expanded.toggle()
    disclosures.choice(WorkedFold.disclosureKey(items: items)).isExpanded = expanded
    let previous = idealHeight
    render()
    finishToggle(previousHeight: previous)
  }

  fileprivate func render() {
    guard let shown else { return }
    let metrics = style.metrics(width: shown.width)
    let width = metrics.columnWidth
    layoutHeader(metrics: metrics)
    showDetails(width: width, id: shown.id)
    placeDetails(refreshMixed: false)
  }

  fileprivate func itemsSizeChanged() {
    let previous = idealHeight
    placeDetails()
    if abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
  }

  fileprivate func removeMixed() {
    mixed?.changed = nil
    mixed?.removeFromSuperview()
    mixed = nil
  }

  fileprivate func removeToolItems() {
    toolItems?.group.setRowSizeChanged {}
    toolItems?.removeFromSuperview()
    toolItems = nil
  }

  fileprivate var detailsTop: CGFloat { divider.frame.maxY + (expanded ? Theme.Spacing.small : 0) }

  fileprivate func updateIdealHeight() {
    idealHeight = (contentHeight + Theme.Spacing.row).rounded(.up)
    if flashingRowID != nil { flashView?.frame = flashFrame }
  }

  override func didLeaveScreen() {
    if !expanded {
      removeToolItems()
      removeMixed()
    }
    super.didLeaveScreen()
  }
}

#if os(macOS)
  extension TranscriptFoldCell {
    static let dividerHeight: CGFloat = 1

    convenience init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.init(style: style, disclosures: folds.disclosures)
    }

    var itemsView: NSView? { toolItems ?? mixed as NSView? ?? fittedItems as NSView? }

    fileprivate static func makeHeaderButton() -> TranscriptTableFoldButton {
      TranscriptTableFoldButton()
    }

    fileprivate func configureHeaderButton() {
      button.toggled = { [weak self] in self?.toggle() }
    }

    fileprivate func updateHeaderMetadata(items: [TranscriptItem], duration: TimeInterval?) {
      button.show(
        title: title, identifier: items.first?.id ?? "empty",
        tooltip: duration.map(TurnElapsed.worked), size: style.labelSize,
        hover: style.palette?.hover)
    }

    fileprivate func refreshVisibleDetailsIfNeeded() {
      if toolItems != nil || mixed != nil || button.isExpanded != isExpanded {
        expanded = isExpanded
        render()
      }
    }

    fileprivate func layoutHeader(metrics: TranscriptTableTextMetrics) {
      button.show(
        title: title, identifier: items.first?.id ?? "empty", tooltip: button.toolTip,
        size: style.labelSize, hover: style.palette?.hover)
      button.isExpanded = expanded
      let size = button.fittingSize
      button.frame = CGRect(x: metrics.columnX, y: 0, width: size.width, height: size.height)
      divider.frame = CGRect(
        x: metrics.columnX, y: size.height + Theme.Spacing.small, width: metrics.columnWidth,
        height: Self.dividerHeight)
    }

    fileprivate func showDetails(width: CGFloat, id: String) {
      guard expanded else {
        removeMixed()
        removeToolItems()
        clearPlatformDetails()
        return
      }
      if style.usesNativeTableGrid, let toolRow, let shown {
        removeMixed()
        clearPlatformDetails()
        let view =
          toolItems ?? TranscriptTableFoldToolGroup(style: style, disclosures: disclosures)
        if toolItems == nil {
          toolItems = view
          view.group.setRowSizeChanged { [weak self] in self?.itemsSizeChanged() }
          addSubview(view)
        }
        view.show(toolRow, version: shown.version, width: width)
        return
      }
      if style.usesNativeTableGrid, let shown {
        let view = mixed ?? TranscriptWorkedContent(style: style, disclosures: disclosures)
        if view.show(items, id: id, version: shown.version, width: width) {
          removeToolItems()
          clearPlatformDetails()
          if mixed == nil {
            mixed = view
            view.changed = { [weak self] in self?.itemsSizeChanged() }
            addSubview(view)
          }
          return
        }
      }
      removeMixed()
      removeToolItems()
      let view = fittedItems ?? TranscriptTableFoldItemsView.make(environment: style.environment)
      if fittedItems == nil {
        fittedItems = view
        view.sizeChanged = { [weak self] in self?.itemsSizeChanged() }
        addSubview(view)
      }
      view.show(id: id, items: items, decorations: decorations, width: width)
    }

    fileprivate func placeDetails(refreshMixed: Bool = true) {
      let origin = CGPoint(x: divider.frame.minX, y: detailsTop)
      let width = divider.frame.width
      if expanded, let toolItems, let toolRow, let shown {
        if refreshMixed { toolItems.show(toolRow, version: shown.version, width: width) }
        toolItems.frame = CGRect(
          origin: origin, size: CGSize(width: width, height: toolItems.group.idealHeight))
      } else if expanded, let mixed, let shown {
        if refreshMixed { _ = mixed.show(items, id: shown.id, version: shown.version, width: width) }
        mixed.frame = CGRect(origin: origin, size: CGSize(width: width, height: mixed.height))
      } else if expanded, let fittedItems {
        fittedItems.frame = CGRect(
          origin: origin, size: CGSize(width: width, height: fittedItems.idealHeight))
      }
      updateIdealHeight()
    }

    fileprivate var contentHeight: CGFloat {
      detailsTop
        + (expanded
          ? toolItems?.group.idealHeight ?? mixed?.height ?? fittedItems?.idealHeight ?? 0 : 0)
    }

    fileprivate func clearPlatformDetails() {
      fittedItems?.sizeChanged = nil
      fittedItems?.removeFromSuperview()
      fittedItems = nil
    }

    fileprivate func showPlatformFlash() {}

    fileprivate func finishToggle(previousHeight: CGFloat) {
      if let itemsView { button.reveal(itemsView) }
      if abs(previousHeight - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
  }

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
  @MainActor
  final class TranscriptTableFolds {
    let disclosures: TranscriptDisclosures

    init(disclosures: TranscriptDisclosures = TranscriptDisclosures()) {
      self.disclosures = disclosures
    }

    func isExpanded(_ key: String, isLive: Bool) -> Bool {
      disclosures.madeChoice(key) ?? isLive
    }

    func setExpanded(_ isExpanded: Bool, for key: String) {
      disclosures.choice(key).isExpanded = isExpanded
    }
  }

  /// The fitted contents of an open fold.
  final class TranscriptTableFoldItemsView: TranscriptTablePieceView<TranscriptTableFoldItemsRoot> {
    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableFoldItemsView {
      TranscriptTableFoldItemsView(
        rootView: TranscriptTableFoldItemsRoot(
          id: nil, items: [], decorations: [:], width: 0, environment: environment))
    }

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

    static var animates: Bool {
      Theme.Motion.isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      frame.contains(point) ? self : nil
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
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
    ) -> CGFloat {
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
        at: indicator.frame.maxY + spacing, width: width, available: available)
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
#else
  extension TranscriptFoldCell {
    fileprivate static func makeHeaderButton() -> UIButton {
      UIButton(configuration: .plain())
    }

    fileprivate func configureHeaderButton() {
      button.addInteraction(tooltip)
      button.addTarget(self, action: #selector(toggle), for: .primaryActionTriggered)
      button.isPointerInteractionEnabled = true
    }

    fileprivate func updateHeaderMetadata(items: [TranscriptItem], duration: TimeInterval?) {
      tooltip.defaultToolTip = duration.map(TurnElapsed.worked)
      button.accessibilityIdentifier = "worked-fold-\(items.first?.id ?? "empty")"
    }

    fileprivate func refreshVisibleDetailsIfNeeded() {
      if expanded, toolItems != nil || mixed != nil { placeDetails() }
    }

    fileprivate func layoutHeader(metrics: TranscriptTableTextMetrics) {
      let width = metrics.columnWidth
      button.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      var label = AttributedString(title)
      label.font = UIFont.systemFont(ofSize: style.ramp.body)
      var config = UIButton.Configuration.plain()
      config.attributedTitle = label
      config.image = UIImage(systemName: expanded ? "chevron.down" : "chevron.forward")
      config.imagePlacement = .trailing
      config.imagePadding = Theme.Spacing.small
      config.preferredSymbolConfigurationForImage =
        UIImage.SymbolConfiguration(pointSize: style.captionFont.pointSize, weight: .semibold)
      config.contentInsets = .zero
      config.baseForegroundColor = .secondaryLabel
      button.configuration = config
      button.accessibilityLabel = title
      button.accessibilityValue =
        expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      let size = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      let buttonWidth = min(width, max(44, ceil(size.width)))
      button.frame = CGRect(
        x: metrics.columnX + (rtl ? width - buttonWidth : 0), y: 0, width: buttonWidth,
        height: max(44, ceil(size.height + 2 * Theme.Spacing.extraSmall)))
      divider.frame = CGRect(
        x: metrics.columnX, y: button.frame.maxY + Theme.Spacing.small, width: width,
        height: 1 / max(1, style.scale))
    }

    fileprivate func showDetails(width: CGFloat, id: String) {
      guard expanded else {
        clearPlatformDetails()
        if window == nil {
          removeToolItems()
          removeMixed()
        } else {
          toolItems?.removeFromSuperview()
          mixed?.removeFromSuperview()
        }
        return
      }
      if items.count == 1, case .activity(let row) = items[0], row.activity?.kind == .reasoning {
        removeMixed()
        showReasoning(row, width: width)
      } else if toolRow != nil {
        removeMixed()
        clearPlatformDetails()
        if toolItems == nil {
          let view = TranscriptTableFoldToolGroup(style: style, disclosures: disclosures)
          view.group.setRowSizeChanged { [weak self] in self?.itemsSizeChanged() }
          toolItems = view
        }
        if let toolItems, !toolItems.isMountedInSuperview { addSubview(toolItems) }
      } else {
        removeReasoning()
        removeToolItems()
        if showMixed(width: width, id: id) { return }
        removeMixed()
        let content = TranscriptTableFoldItemsRoot(
          id: id, items: items, decorations: decorations, width: width,
          environment: style.environment)
        hostedDetails.show(content, in: self) { [weak self] in
          self?.placeDetails()
          self?.notifyRowSizeChanged()
        }
      }
    }

    private func showMixed(width: CGFloat, id: String) -> Bool {
      guard items.count > 1, let shown else { return false }
      let view = mixed ?? TranscriptWorkedContent(style: style, disclosures: disclosures)
      guard view.show(items, id: id, version: shown.version, width: width, rightToLeft: rtl) else {
        return false
      }
      hostedDetails.close()
      if mixed == nil {
        mixed = view
        view.changed = { [weak self] in self?.itemsSizeChanged() }
      }
      if !view.isMountedInSuperview { addSubview(view) }
      return true
    }

    private func showReasoning(_ row: Row, width: CGFloat) {
      hostedDetails.close()
      removeToolItems()
      let thought =
        reasoning
        ?? MobileReasoningFold(style: style, disclosures: disclosures, showsLeadingRule: true)
      if reasoning == nil {
        reasoning = thought
        addSubview(thought)
        thought.changed = { [weak self] in
          self?.placeDetails()
          self?.notifyRowSizeChanged()
        }
      }
      thought.show(row, width: width, rightToLeft: rtl)
    }

    private func removeReasoning() {
      reasoning?.removeFromSuperview()
      reasoning = nil
    }

    fileprivate func clearPlatformDetails() {
      removeReasoning()
      hostedDetails.close()
    }

    fileprivate func placeDetails(refreshMixed: Bool = true) {
      let origin = CGPoint(x: divider.frame.minX, y: detailsTop)
      let width = divider.frame.width
      if expanded, let reasoning {
        reasoning.frame = CGRect(origin: origin, size: CGSize(width: width, height: reasoning.height))
      } else if expanded, let mixed, let shown {
        if refreshMixed {
          _ = mixed.show(
            items, id: shown.id, version: shown.version, width: width, rightToLeft: rtl)
        }
        mixed.frame = CGRect(origin: origin, size: CGSize(width: width, height: mixed.height))
      } else if expanded, let toolItems, let toolRow, let shown {
        toolItems.show(toolRow, version: shown.version, width: width, rightToLeft: rtl)
        toolItems.frame = CGRect(
          origin: origin, size: CGSize(width: width, height: toolItems.group.idealHeight))
      } else {
        hostedDetails.place(at: origin, width: width)
      }
      updateIdealHeight()
    }

    fileprivate var contentHeight: CGFloat {
      detailsTop
        + (expanded
          ? reasoning?.height ?? mixed?.height ?? toolItems?.frame.height ?? hostedDetails.height
          : 0)
    }

    fileprivate func showPlatformFlash() {
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
    }

    fileprivate func finishToggle(previousHeight _: CGFloat) {
      notifyRowSizeChanged()
    }
  }
#endif
