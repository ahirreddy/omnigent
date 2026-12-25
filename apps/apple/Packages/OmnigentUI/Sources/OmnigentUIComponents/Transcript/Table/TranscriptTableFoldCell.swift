import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  typealias TranscriptTableFoldCell = TranscriptFoldCell
  typealias TranscriptFoldHeaderButton = TranscriptTableFoldButton
  typealias TranscriptTableHistoryCell = TranscriptHistoryCell
#else
  import UIKit
  typealias TranscriptCollectionFoldView = TranscriptFoldCell
  typealias TranscriptFoldHeaderButton = UIButton
  typealias TranscriptCollectionHistoryView = TranscriptHistoryCell
#endif

final class TranscriptFoldCell: TranscriptNativeCellView, TranscriptFlashRow {
  let style: TranscriptNativeTextStyle
  fileprivate let disclosures: TranscriptDisclosures
  let button = TranscriptFoldCell.makeHeaderButton()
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
  var kind: TranscriptTableCellKind? { .native(.worked) }
  fileprivate let hostedDetails = TranscriptHostedContent()
  #if os(iOS)
    fileprivate var reasoning: MobileReasoningFold?
  #endif

  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    (self.style, self.disclosures) = (style, disclosures)
    super.init(frame: .zero)
    addSubviews([button, divider])
    configureHeaderButton()
  }
  required init?(coder: NSCoder) { nil }
  var isExpanded: Bool {
    !items.isEmpty && (disclosures.madeChoice(WorkedFold.disclosureKey(items: items)) ?? isLive)
  }
  var flashFrame: CGRect {
    CGRect(x: divider.frame.minX, y: 0, width: divider.frame.width, height: contentHeight).insetBy(
      dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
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
      (self.items, toolRow, decorations, title, isLive) = (
        items, TranscriptTableRow.toolGroup(in: items), entry.decorations,
        WorkedFold.title(items: items), live
      )
      updateHeaderMetadata(items: items, duration: entry.duration)
    }
    (shown, styleSerial, rtl, expanded) = (next, style.serial, nextRTL, open)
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
    layoutHeader(metrics: metrics)
    showDetails(width: metrics.columnWidth, id: shown.id)
    placeDetails(refreshMixed: false)
  }
  fileprivate func itemsSizeChanged() {
    let previous = idealHeight
    placeDetails()
    if abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
  }
  fileprivate func mountToolItems() -> TranscriptTableFoldToolGroup {
    mount(&toolItems) {
      let view = TranscriptTableFoldToolGroup(style: style, disclosures: disclosures)
      view.group.setRowSizeChanged { [weak self] in self?.itemsSizeChanged() }
      return view
    }
  }
  fileprivate func mountMixed(id: String, version: Int, width: CGFloat) -> Bool {
    let view = mixed ?? TranscriptWorkedContent(style: style, disclosures: disclosures)
    guard view.show(items, id: id, version: version, width: width, rightToLeft: rtl) else {
      return false
    }
    if mixed == nil {
      mixed = view
      view.changed = { [weak self] in self?.itemsSizeChanged() }
    }
    if view.parentView == nil { addSubview(view) }
    return true
  }
  fileprivate func showHostedDetails(id: String, width: CGFloat) {
    hostedDetails.show(
      TranscriptTableFoldItemsRoot(
        id: id, items: items, decorations: decorations, width: width, environment: style.environment
      ), in: self
    ) { [weak self] in self?.itemsSizeChanged() }
  }
  fileprivate func removeMixed() {
    mixed?.changed = nil
    detachView(&mixed)
  }
  fileprivate func removeToolItems() {
    toolItems?.group.setRowSizeChanged {}
    detachView(&toolItems)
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

final class TranscriptHistoryCell: TranscriptNativeCellView, TranscriptNativeRowProtocol {
  fileprivate typealias History = TranscriptTableHeader.History
  fileprivate let style: TranscriptNativeTextStyle
  private let disclosures: TranscriptDisclosures
  private let loadOlder: () -> Void
  private var plan: NativePlanCardView?
  private var styleSerial = -1
  fileprivate var history = History.none
  var kind: TranscriptTableCellKind? { .native(.header) }
  #if os(macOS)
    fileprivate let cli: TranscriptTableCLIStyle
    fileprivate var button: NSButton?
    fileprivate var progress: TranscriptHistoryProgress?
    init(
      style: TranscriptTableTextStyle, cli: TranscriptTableCLIStyle, folds: TranscriptTableFolds,
      loadOlder: @escaping () -> Void
    ) {
      (self.style, self.cli, disclosures, self.loadOlder) = (
        style, cli, folds.disclosures, loadOlder
      )
      super.init(frame: .zero)
    }
  #else
    fileprivate var hydration: TranscriptCollectionLoadingCaption?
    fileprivate var button: UIButton?
    fileprivate var spinner: UIActivityIndicatorView?
    fileprivate var caption: NativeLabel?
    fileprivate var progress: UIStackView?
    init(style: TranscriptCollectionTextStyle, loadOlder: @escaping () -> Void) {
      (self.style, disclosures, self.loadOlder) = (style, style.disclosures, loadOlder)
      super.init(frame: .zero)
    }
  #endif

  required init?(coder: NSCoder) { nil }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard case .header(let header) = row.content, canShowHeader(header) else { return }
    let serial = headerStyleSerial(header)
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    let choice = header.plan.map { disclosures.madeChoice(PlanCard.disclosureKey($0)) ?? false }
    guard next != shown || styleSerial != serial || choice != plan?.expanded else { return }
    (styleSerial, shown) = (serial, next)
    let available = header.isCLI ? max(0, width) : style.metrics(width: width).columnWidth
    let gap = TranscriptTableHeaderView.rowGap(isCLI: header.isCLI)
    idealHeight = layoutHeaderControls(
      header, top: headerTopPadding(header), gap: gap, width: width, available: available)
    if let section = header.plan, let expanded = choice {
      showPlan(section, expanded: expanded, at: idealHeight, width: width, gap: gap)
    } else {
      detachView(&plan)
    }
    updateAnimation()
  }
  private func showPlan(
    _ section: EventSection, expanded: Bool, at top: CGFloat, width: CGFloat, gap: CGFloat
  ) {
    let card = mount(&plan) { NativePlanCardView(frame: .zero) }
    let key = PlanCard.disclosureKey(section)
    let values = style.environment.unobservedValues ?? NativeViewContext()
    card.update(section, expanded: expanded, environment: values) { [weak self, weak card] open in
      guard let self, let card, plan === card, allowsPlanToggle else { return }
      disclosures.choice(key).isExpanded = open
      didTogglePlan()
      showPlan(section, expanded: open, at: top, width: width, gap: gap)
      notifyRowSizeChanged()
    }
    let (leading, columnWidth) = planFrameMetrics(width: width, values: values)
    card.frame = CGRect(origin: CGPoint(x: leading, y: top), size: card.size(at: columnWidth))
    idealHeight = card.frame.maxY + gap
  }
  @objc fileprivate func requestPage() { if history == .offersOlder { loadOlder() } }
  override func attachmentChanged() { updateAnimation() }
}

#if os(macOS)
  extension TranscriptFoldCell {
    static let dividerHeight: CGFloat = 1
    convenience init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.init(style: style, disclosures: folds.disclosures)
    }
    var itemsView: NSView? { toolItems ?? mixed as NSView? ?? hostedDetails.view }
    fileprivate static func makeHeaderButton() -> TranscriptTableFoldButton {
      TranscriptTableFoldButton()
    }
    fileprivate func configureHeaderButton() { button.toggled = { [weak self] in self?.toggle() } }
    fileprivate func updateHeaderMetadata(items: [TranscriptItem], duration: TimeInterval?) {
      button.show(
        title: title, identifier: items.first?.id ?? "empty",
        tooltip: duration.map(TurnElapsed.worked), size: style.labelSize,
        hover: style.palette?.hover)
    }
    fileprivate func refreshVisibleDetailsIfNeeded() {
      guard toolItems != nil || mixed != nil || button.isExpanded != isExpanded else { return }
      expanded = isExpanded
      render()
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
        mountToolItems().show(toolRow, version: shown.version, width: width)
        return
      }
      if style.usesNativeTableGrid, let shown,
        mountMixed(id: id, version: shown.version, width: width)
      {
        removeToolItems()
        clearPlatformDetails()
        return
      }
      removeMixed()
      removeToolItems()
      showHostedDetails(id: id, width: width)
    }
    fileprivate func placeDetails(refreshMixed: Bool = true) {
      let (origin, width) = (CGPoint(x: divider.frame.minX, y: detailsTop), divider.frame.width)
      if expanded, let toolItems, let toolRow, let shown {
        if refreshMixed { toolItems.show(toolRow, version: shown.version, width: width) }
        toolItems.frame = CGRect(
          origin: origin, size: CGSize(width: width, height: toolItems.group.idealHeight))
      } else if expanded, let mixed, let shown {
        if refreshMixed {
          _ = mixed.show(items, id: shown.id, version: shown.version, width: width)
        }
        mixed.frame = CGRect(origin: origin, size: CGSize(width: width, height: mixed.height))
      } else if expanded {
        hostedDetails.place(at: origin, width: width)
      }
      updateIdealHeight()
    }
    fileprivate var contentHeight: CGFloat {
      detailsTop
        + (expanded ? toolItems?.group.idealHeight ?? mixed?.height ?? hostedDetails.height : 0)
    }
    fileprivate func clearPlatformDetails() { hostedDetails.close() }
    fileprivate func showPlatformFlash() {}
    fileprivate func finishToggle(previousHeight: CGFloat) {
      if let itemsView { button.reveal(itemsView) }
      if abs(previousHeight - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
  }

  extension TranscriptHistoryCell {
    fileprivate func canShowHeader(_ header: TranscriptTableHeader) -> Bool { true }
    fileprivate func headerStyleSerial(_ header: TranscriptTableHeader) -> Int {
      header.plan == nil ? style.serial : cli.serial
    }
    fileprivate func headerTopPadding(_ header: TranscriptTableHeader) -> CGFloat {
      TranscriptTableHeaderView.topPadding(isCLI: header.isCLI)
    }
    fileprivate var allowsPlanToggle: Bool { true }
    fileprivate func didTogglePlan() {}
    fileprivate func planFrameMetrics(width: CGFloat, values _: NativeViewContext) -> (
      leading: CGFloat, width: CGFloat
    ) {
      let column = cli.column(width: width)
      return (column.leading, column.width)
    }
    fileprivate func layoutHeaderControls(
      _ header: TranscriptTableHeader, top: CGFloat, gap: CGFloat, width: CGFloat,
      available: CGFloat
    ) -> CGFloat {
      history = header.history
      let initialRead = header.empty != nil
      let showsProgress = initialRead || history == .loading
      button?.isHidden = history != .offersOlder
      progress?.indicator.isHidden = !showsProgress
      progress?.label.isHidden = !showsProgress
      if showsProgress {
        let padding = initialRead ? EmptyTranscriptView.loadingPadding : 0
        let controls =
          progress
          ?? {
            let controls = TranscriptHistoryProgress()
            addSubviews([controls.indicator, controls.label])
            progress = controls
            return controls
          }()
        let spacing = controls.configure(initialRead: initialRead, in: style.environment.values)
        let (indicator, label) = (controls.indicator, controls.label)
        indicator.frame = centered(
          indicator.fittingSize, at: top + padding, width: width, available: available)
        let labelWidth = initialRead ? available : min(available, label.intrinsicContentSize.width)
        label.frame = centered(
          NSSize(width: labelWidth, height: label.contentSizeThatFits(width: labelWidth).height),
          at: indicator.frame.maxY + spacing, width: width, available: available)
        return ceil(label.frame.maxY) + padding + gap
      }
      guard history == .offersOlder else { return top }
      let control = mount(&button) {
        let button = NSButton(
          title: History.loadTitle, target: self, action: #selector(requestPage))
        (button.isBordered, button.imagePosition, button.contentTintColor) = (
          false, .imageLeading, .controlAccent
        )
        button.image = NativeImage.symbol(History.loadSymbol)
        button.identify(History.loadIdentifier)
        return button
      }
      control.frame = centered(
        control.intrinsicContentSize, at: top, width: width, available: available)
      return control.frame.maxY + gap
    }
    private func centered(_ size: NSSize, at top: CGFloat, width: CGFloat, available: CGFloat)
      -> NSRect
    {
      let fittedWidth = min(available, max(0, ceil(size.width)))
      return NSRect(
        x: floor((width - fittedWidth) / 2), y: top, width: fittedWidth, height: ceil(size.height))
    }
    fileprivate func updateAnimation() {
      guard let indicator = progress?.indicator else { return }
      if !indicator.isHidden, isAttachedToWindow {
        indicator.startAnimation(nil)
      } else {
        indicator.stopAnimation(nil)
      }
    }
  }

  extension TranscriptTableRow {
    nonisolated var usesNativeCell: Bool {
      switch content {
      case .segment(let entry):
        if case .worked = entry.segment { return true }
        return nativeToolKind != nil
      case .header(let header): return header.usesNativeHistoryCell
      case .footer(let footer): return footer.usesNativeWorkingLine
      case .block: return false
      }
    }
  }

  @MainActor final class TranscriptTableFolds {
    let disclosures: TranscriptDisclosures
    init(disclosures: TranscriptDisclosures = TranscriptDisclosures()) {
      self.disclosures = disclosures
    }
    func isExpanded(_ key: String, isLive: Bool) -> Bool { disclosures.madeChoice(key) ?? isLive }
    func setExpanded(_ isExpanded: Bool, for key: String) {
      disclosures.choice(key).isExpanded = isExpanded
    }
  }

  final class TranscriptTableFoldButton: NSView {
    static let labelInset: CGFloat = 2
    private static let labelColor = NSColor(name: nil) { _ in
      NSColor.labelColor.withAlphaComponent(0.76)
    }
    private static let symbolStyle = NSImage.SymbolConfiguration(
      pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
    static let chevronImage = NSImage(
      systemSymbolName: "chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(
        symbolStyle)
    private static let tintedChevron = chevronImage?.withSymbolConfiguration(
      symbolStyle.applying(.init(paletteColors: [.labelColor])))
    static var animates: Bool {
      Theme.Motion.isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var toggled: (() -> Void)?
    let title = NSTextFieldCell(textCell: "")
    private var titleSize: NSSize = .zero
    private var area: NSTrackingArea?
    private var isHovered = false
    private var hoverColor: NSColor?
    private var size: CGFloat = 0
    @objc dynamic private var hoverOpacity: CGFloat = 0 { didSet { needsDisplay = true } }
    @objc dynamic private var chevronAngle: CGFloat = 0 { didSet { needsDisplay = true } }
    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
      key == #keyPath(chevronAngle) || key == #keyPath(hoverOpacity)
        ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }
    var isExpanded = false {
      didSet {
        guard isExpanded != oldValue else { return }
        chevronAngle = isExpanded ? -.pi / 2 : 0
        setAccessibilityValue(isExpanded ? "Expanded" : "Collapsed")
      }
    }
    init() {
      super.init(frame: .zero)
      (title.textColor, title.lineBreakMode, title.usesSingleLineMode) = (
        Self.labelColor, .byClipping, true
      )
      configureAccessibility(value: "Collapsed", role: .button, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(
      title text: String, identifier: String, tooltip: String?, size: CGFloat, hover: NSColor?
    ) {
      if title.stringValue != text || size != self.size {
        title.stringValue = text
        if size != self.size { (self.size, title.font) = (size, .systemFont(ofSize: size)) }
        let measured = title.attributedStringValue.size()
        titleSize = NSSize(width: ceil(measured.width), height: ceil(measured.height))
        setNeedsRedraw()
      }
      setToolTip(tooltip)
      hoverColor = hover
      if isHovered { setNeedsRedraw() }
      configureAccessibility(id: "worked-fold-\(identifier)", label: text)
    }
    static func controlHeight(font: NSFont) -> CGFloat {
      let text = (font.ascender - font.descender + font.leading).rounded(.up)
      return max(
        Theme.Control.target,
        max(text, chevronImage?.size.height ?? 0) + 2 * Theme.Spacing.extraSmall)
    }
    override var fittingSize: NSSize {
      let symbol = Self.chevronImage?.size ?? .zero
      return NSSize(
        width: titleSize.width + Theme.Spacing.small + max(symbol.width, symbol.height),
        height: Self.controlHeight(font: title.font ?? .systemFont(ofSize: size)))
    }
    override func draw(_ dirtyRect: NSRect) {
      if hoverOpacity > 0, let hoverColor {
        hoverColor.withAlphaComponent(hoverColor.alphaComponent * hoverOpacity).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
          .fill()
      }
      title.draw(
        withFrame: CGRect(
          x: -Self.labelInset, y: ((bounds.height - titleSize.height) / 2).rounded(),
          width: titleSize.width + 2 * Self.labelInset, height: titleSize.height), in: self)
      guard let image = Self.tintedChevron, let context = NSGraphicsContext.current?.cgContext
      else { return }
      let rect = CGRect(
        x: titleSize.width + Theme.Spacing.small,
        y: ((bounds.height - image.size.height) / 2).rounded(), width: image.size.width,
        height: image.size.height)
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
      (chevronAngle, content.alphaValue) = (isExpanded ? 0 : -.pi / 2, 0)
      NSAnimationContext.runAnimationGroup { context in
        (context.duration, context.timingFunction) = (
          0.2, CAMediaTimingFunction(name: .easeInEaseOut)
        )
        (animator().chevronAngle, content.animator().alphaValue) = (rotation, 1)
      }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      ensureHoverTracking(&area)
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
        (context.duration, context.timingFunction) = (0.16, CAMediaTimingFunction(name: .easeOut))
        animator().hoverOpacity = alpha
      }
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { toggled?() }
    }
    override func accessibilityPerformPress() -> Bool {
      toggled?()
      return true
    }
  }

  final class TranscriptTableSpacerCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    private(set) var idealHeight: CGFloat = 0
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      (shown, kind) = (
        TranscriptTableShown(id: row.id, version: version, width: width), .native(row.kind)
      )
      if case .footer(let footer) = row.content {
        idealHeight = TranscriptTableFooterView.bottomPadding(
          isCLI: footer.isCLI, hasContent: false)
      } else {
        idealHeight = 0
      }
    }
    func settle() {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  @MainActor struct TranscriptHistoryProgress {
    let indicator = NSProgressIndicator()
    let label = NativeLabel("", secondary: true)
    init() {
      label.align(.center)
      label.configureAccessibility(isElement: false)
      (indicator.style, indicator.controlSize, indicator.isDisplayedWhenStopped) = (
        .spinning, .small, true
      )
      indicator.sizeToFit()
    }
    func configure(initialRead: Bool, in context: NativeViewContext?) -> CGFloat {
      let title =
        initialRead ? EmptyTranscriptView.loadingTitle : TranscriptTableHeader.History.loadingTitle
      if label.value != title {
        (label.value, indicator.controlSize) = (title, initialRead ? .regular : .small)
        indicator.sizeToFit()
        indicator.configureAccessibility(
          id: initialRead
            ? EmptyTranscriptView.loadingIdentifier
            : TranscriptTableHeader.History.loadingIdentifier, label: title)
      }
      let font =
        initialRead
        ? (context?.font(.body) ?? .systemFont(ofSize: NSFont.systemFontSize))
        : .systemFont(ofSize: NSFont.systemFontSize)
      if label.font != font { label.font = font }
      return initialRead ? font.capHeight / 2 : Theme.Spacing.small
    }
    func initialView(in context: NativeViewContext) -> NativeStack {
      let stack = NativeStack(
        .vertical, spacing: configure(initialRead: true, in: context), alignment: .center,
        views: [indicator, label])
      stack.attachmentDidChange = { [weak indicator] attached in
        if attached { indicator?.startAnimation(nil) } else { indicator?.stopAnimation(nil) }
      }
      return stack
    }
  }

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
        image.map { baseline - font.capHeight / 2 - (size.height - $0.alignmentRect.midY) } ?? 0
      textTop = -min(0, top)
      imageFrame = CGRect(origin: CGPoint(x: 0, y: textTop + top), size: size)
      height = max(textHeight, top + size.height) + textTop
    }
  }
#else
  extension TranscriptFoldCell {
    fileprivate static func makeHeaderButton() -> UIButton { UIButton(configuration: .plain()) }
    fileprivate func configureHeaderButton() {
      button.setPrimaryAction(target: self, action: #selector(toggle))
      button.isPointerInteractionEnabled = true
    }
    fileprivate func updateHeaderMetadata(items: [TranscriptItem], duration: TimeInterval?) {
      button.setToolTip(duration.map(TurnElapsed.worked))
      button.identify("worked-fold-\(items.first?.id ?? "empty")")
    }
    fileprivate func refreshVisibleDetailsIfNeeded() {
      if expanded, toolItems != nil || mixed != nil { placeDetails() }
    }
    fileprivate func layoutHeader(metrics: TranscriptTableTextMetrics) {
      let width = metrics.columnWidth
      button.applyLayoutDirection(rtl)
      var label = AttributedString(title)
      label.font = UIFont.systemFont(ofSize: style.ramp.body)
      var config = UIButton.Configuration.plain()
      (config.attributedTitle, config.image, config.imagePlacement, config.imagePadding) = (
        label, UIImage(systemName: expanded ? "chevron.down" : "chevron.forward"), .trailing,
        Theme.Spacing.small
      )
      config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
        pointSize: style.captionFont.pointSize, weight: .semibold)
      (config.contentInsets, config.baseForegroundColor) = (.zero, .secondaryLabel)
      button.configuration = config
      button.configureAccessibility(
        label: title,
        value: expanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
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
        hostedDetails.close()
        removeToolItems()
        let thought = mount(&reasoning) {
          let view = MobileReasoningFold(
            style: style, disclosures: disclosures, showsLeadingRule: true)
          view.changed = { [weak self] in
            self?.placeDetails()
            self?.notifyRowSizeChanged()
          }
          return view
        }
        thought.show(row, width: width, rightToLeft: rtl)
      } else if toolRow != nil {
        removeMixed()
        clearPlatformDetails()
        _ = mountToolItems()
      } else {
        detachView(&reasoning)
        removeToolItems()
        if items.count > 1, let shown, mountMixed(id: id, version: shown.version, width: width) {
          hostedDetails.close()
          return
        }
        removeMixed()
        showHostedDetails(id: id, width: width)
      }
    }
    fileprivate func clearPlatformDetails() {
      detachView(&reasoning)
      hostedDetails.close()
    }
    fileprivate func placeDetails(refreshMixed: Bool = true) {
      let (origin, width) = (CGPoint(x: divider.frame.minX, y: detailsTop), divider.frame.width)
      if expanded, let reasoning {
        reasoning.frame = CGRect(
          origin: origin, size: CGSize(width: width, height: reasoning.height))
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
    fileprivate func finishToggle(previousHeight _: CGFloat) { notifyRowSizeChanged() }
  }

  extension TranscriptHistoryCell {
    fileprivate func canShowHeader(_ header: TranscriptTableHeader) -> Bool {
      header.usesNativeCollectionHeader
    }
    fileprivate func headerStyleSerial(_ header: TranscriptTableHeader) -> Int { style.serial }
    fileprivate func headerTopPadding(_ header: TranscriptTableHeader) -> CGFloat {
      TranscriptTableHeaderView.topPadding(isCLI: header.isCLI, hasHinge: style.hasHinge)
    }
    fileprivate var allowsPlanToggle: Bool {
      style.environment.unobservedValues?.isEnabled != false
    }
    fileprivate func didTogglePlan() { disclosures.changed() }
    fileprivate func planFrameMetrics(width: CGFloat, values: NativeViewContext) -> (
      leading: CGFloat, width: CGFloat
    ) {
      let points =
        style.cli?.text.points
        ?? UIFontMetrics(forTextStyle: .body).scaledValue(
          for: CGFloat(values.transcriptAppearance.fontSize), compatibleWith: currentTraits)
      let column = TranscriptTableCLIColumn(
        rowWidth: width, points: points, layoutWidth: style.layoutWidth, maxWidth: style.maxWidth,
        scale: style.scale, hasHinge: style.hasHinge)
      let leading =
        style.layoutDirection == .rightToLeft
        ? width - column.leading - column.width : column.leading
      return (leading, column.width)
    }
    private var currentTraits: UITraitCollection {
      UITraitCollection(
        preferredContentSizeCategory: style.environment.values?.dynamicTypeSize.category
          ?? traitCollection.preferredContentSizeCategory)
    }
    fileprivate func layoutHeaderControls(
      _ header: TranscriptTableHeader, top: CGFloat, gap: CGFloat, width: CGFloat,
      available: CGFloat
    ) -> CGFloat {
      if history != header.history {
        if history == .offersOlder { button?.removeFromSuperview() }
        if history == .loading {
          spinner?.stopAnimating()
          progress?.removeFromSuperview()
        }
        history = header.history
      }
      let traits = currentTraits
      if header.empty != nil {
        let category = traits.preferredContentSizeCategory
        let view = mount(&hydration) { TranscriptCollectionLoadingCaption(category: category) }
        view.category = category
        view.frame = CGRect(
          x: floor((width - available) / 2), y: top + EmptyTranscriptView.loadingPadding,
          width: available, height: view.contentSizeThatFits(width: available).height)
        return view.frame.maxY + EmptyTranscriptView.loadingPadding
          + TranscriptTableHeaderView.rowGap(isCLI: false)
      }
      hydration?.removeFromSuperview()
      guard history != .none else { return top }
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
      let (view, size): (UIView, CGSize)
      if history == .offersOlder {
        let control = mount(&button) {
          var config = UIButton.Configuration.plain()
          (config.image, config.imagePadding) = (
            NativeImage.symbol(History.loadSymbol), Theme.Spacing.small
          )
          (config.titleLineBreakMode, config.titleAlignment) = (.byWordWrapping, .center)
          let button = UIButton(configuration: config)
          button.configureAccessibility(id: History.loadIdentifier, label: History.loadTitle)
          button.setPrimaryAction(target: self, action: #selector(requestPage))
          return button
        }
        var title = AttributedString(History.loadTitle)
        title.font = font
        control.configuration?.attributedTitle = title
        control.configuration?.preferredSymbolConfigurationForImage = .init(font: font)
        let fit = control.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        (view, size) = (
          control,
          CGSize(width: min(available, max(44, ceil(fit.width))), height: max(44, ceil(fit.height)))
        )
      } else {
        let stack = mount(&progress) {
          let indicator = UIActivityIndicatorView(style: .medium)
          indicator.hidesWhenStopped = false
          let label = NativeLabel(History.loadingTitle, secondary: true)
          label.align(.center)
          (spinner, caption) = (indicator, label)
          let stack = UIStackView(arrangedSubviews: [indicator, label])
          (stack.axis, stack.alignment, stack.spacing) = (.vertical, .center, Theme.Spacing.small)
          stack.configureAccessibility(
            id: History.loadingIdentifier, label: History.loadingTitle, role: .staticText,
            isElement: true)
          return stack
        }
        caption?.font = font
        (view, size) = (
          stack,
          stack.systemLayoutSizeFitting(
            CGSize(width: available, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        )
      }
      view.frame = CGRect(
        x: floor((width - size.width) / 2), y: top, width: size.width, height: ceil(size.height))
      return view.frame.maxY + gap
    }
    fileprivate func updateAnimation() {
      guard history == .loading else { return }
      if isAttachedToWindow { spinner?.startAnimating() } else { spinner?.stopAnimating() }
    }
  }
#endif
