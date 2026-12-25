import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  typealias TranscriptTableFoldCell = TranscriptFoldCell
#else
  import UIKit
#endif

final class TranscriptFoldCell: TranscriptNativeCellView, TranscriptFlashRow {
  let style: TranscriptNativeTextStyle
  private let disclosures: TranscriptDisclosures
  #if os(macOS)
    static let dividerHeight: CGFloat = 1
    let button = TranscriptTableFoldButton()
    var itemsView: NSView? { toolItems ?? mixed as NSView? ?? hostedDetails.view }
    convenience init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.init(style: style, disclosures: folds.disclosures)
    }
  #else
    let button = UIButton(configuration: .plain())
  #endif
  let divider = NativeRule(.horizontal)
  private let hostedDetails = TranscriptHostedContent()
  private var (mixed, toolItems) = (nil as TranscriptWorkedContent?, nil as TranscriptTableFoldToolGroup?)
  private var (toolRow, items) = (nil as TranscriptTableRow?, [] as [TranscriptItem])
  private var decorations: [String: MessageDecoration] = [:]
  private var (title, isLive, expanded, styleSerial, rtl) = ("", false, false, -1, false)
  var kind: TranscriptTableCellKind? { .native(.worked) }
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    (self.style, self.disclosures) = (style, disclosures)
    super.init(frame: .zero)
    addSubviews([button, divider])
    #if os(macOS)
      button.toggled = { [weak self] in self?.toggle() }
    #else
      button.setPrimaryAction(target: self, action: #selector(toggle))
      button.isPointerInteractionEnabled = true
    #endif
  }
  required init?(coder: NSCoder) { nil }
  var isExpanded: Bool {
    !items.isEmpty && disclosures.isOpen(WorkedFold.disclosureKey(items: items), default: isLive)
  }
  var flashFrame: CGRect {
    cgRect(divider.frame.minX, 0, divider.frame.width, contentHeight).insetBy(dx: -Gap.small, dy: -Gap.small)
  }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard case .segment(let entry) = row.content, case .worked(_, _, let items, let live) = entry.segment
    else { return }
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    let open = disclosures.isOpen(WorkedFold.disclosureKey(items: items), default: live)
    let nextRTL = style.environment.values?.isRightToLeft ?? false
    if shown == next, styleSerial == style.serial, expanded == open, rtl == nextRTL {
      #if os(macOS)
        if toolItems != nil || mixed != nil || button.isExpanded != isExpanded {
          expanded = isExpanded
          render()
        }
      #else
        if expanded, toolItems != nil || mixed != nil { placeDetails() }
      #endif
      return
    }
    let isRestyle = shown == next
    if row.id != shown?.id || version != shown?.version {
      if row.id != shown?.id { clearDetails(drop: true) }
      (self.items, toolRow, decorations) = (items, .toolGroup(in: items), entry.decorations)
      (title, isLive) = (WorkedFold.title(items: items), live)
      let tip = entry.duration.map(TurnElapsed.worked)
      #if os(macOS)
        button.show(
          title: title, identifier: items.first?.id ?? "empty", tooltip: tip,
          size: style.labelSize, hover: style.palette?.hover)
      #else
        button.setToolTip(tip)
        button.identify("worked-fold-\(items.first?.id ?? "empty")")
      #endif
    }
    (shown, styleSerial, rtl, expanded) = (next, style.serial, nextRTL, open)
    let prev = idealHeight
    render()
    #if os(iOS)
      showCurrentFlash()
    #endif
    if isRestyle, abs(prev - idealHeight) >= 0.5 { notifyRowSizeChanged() }
  }
  @objc private func toggle() {
    guard !items.isEmpty else { return }
    expanded.toggle()
    disclosures.setOpen(expanded, for: WorkedFold.disclosureKey(items: items))
    let prev = idealHeight
    render()
    #if os(macOS)
      if let itemsView { button.reveal(itemsView) }
      if abs(prev - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    #else
      _ = prev
      notifyRowSizeChanged()
    #endif
  }
  private func render() {
    guard let shown else { return }
    let col = style.metrics(width: shown.width)
    let (colX, width) = (col.columnX, col.columnWidth)
    #if os(macOS)
      button.show(
        title: title, identifier: items.first?.id ?? "empty", tooltip: button.toolTip,
        size: style.labelSize, hover: style.palette?.hover)
      button.isExpanded = expanded
      let btnSz = button.fittingSize
      let (top, divH) = (button.stackFrame(colX, 0, btnSz.width, btnSz.height), Self.dividerHeight)
    #else
      button.applyLayoutDirection(rtl)
      var cfg = UIButton.Configuration.plain()
      var attr = AttributedString(title)
      attr.font = UIFont.systemFont(ofSize: style.ramp.body)
      (cfg.attributedTitle, cfg.image, cfg.imagePlacement, cfg.imagePadding) = (
        attr, UIImage(systemName: expanded ? "chevron.down" : "chevron.forward"), .trailing, Gap.small)
      (cfg.contentInsets, cfg.baseForegroundColor) = (.zero, .secondaryLabel)
      cfg.preferredSymbolConfigurationForImage = .init(pointSize: style.captionFont.pointSize, weight: .semibold)
      button.configuration = cfg
      button.configureAccessibility(label: title, value: sloc(expanded ? "Expanded" : "Collapsed"))
      let nat = button.sizeThatFits(cgSize(width, .greatestFiniteMagnitude))
      let (btnW, btnH) = (min(width, max(44, ceil(nat.width))), max(44, ceil(nat.height + 2 * Gap.extraSmall)))
      let (top, divH) = (button.stackFrame(colX + (rtl ? width - btnW : 0), 0, btnW, btnH), 1 / max(1, style.scale))
    #endif
    divider.frame = cgRect(colX, top + Gap.small, width, divH)
    showDetails(width: width, id: shown.id)
    placeDetails(refreshMixed: false)
  }
  private func showDetails(width: CGFloat, id: String) {
    guard expanded, let shown else {
      clearDetails(drop: platformValue(mac: true, ios: !isAttachedToWindow))
      return
    }
    #if os(iOS)
      let isThought =
        if items.count == 1, case .activity(let row) = items[0] { row.activity?.kind == .reasoning } else { false }
      let (allowNative, allowMixed) = (true, items.count > 1 || isThought)
    #else
      let (allowNative, allowMixed) = (style.usesNativeTableGrid, style.usesNativeTableGrid)
    #endif
    if allowNative, let toolRow {
      clearDetails(drop: true, keep: .tools)
      let view = mount(&toolItems) { TranscriptTableFoldToolGroup(style: style, disclosures: disclosures) }
      view.group.setRowSizeChanged { [weak self] in self?.itemsSizeChanged() }
      #if os(macOS)
        view.show(toolRow, version: shown.version, width: width)
      #endif
      return
    }
    if allowMixed {
      let view = mixed ?? TranscriptWorkedContent(style: style, disclosures: disclosures)
      if view.show(items, id: id, version: shown.version, width: width, rightToLeft: rtl) {
        clearDetails(drop: true, keep: .mixed)
        if mixed == nil {
          mixed = view
          view.changed = { [weak self] in self?.itemsSizeChanged() }
        }
        display(view, when: true)
        return
      }
    }
    clearDetails(drop: true, keep: .hosted)
    let (items, decorations) = (self.items, self.decorations)
    hostedDetails.show(
      TranscriptClosureContent(width: width, env: style.environment) { ctx, _ in
        WorkedFoldItems(items: items, decorations: decorations).makeView(in: ctx)
      }, in: self
    ) { [weak self] in self?.itemsSizeChanged() }
  }
  private enum DetailMode { case none, tools, mixed, hosted }
  private func itemsSizeChanged() { resizeIfHeightChanged(tolerance: 0.5) { placeDetails() } }
  private func clearDetails(drop: Bool, keep: DetailMode = .none) {
    if keep != .hosted { hostedDetails.close() }
    if keep != .tools {
      if drop {
        toolItems?.group.setRowSizeChanged {}
        detachView(&toolItems)
      } else {
        toolItems?.removeFromSuperview()
      }
    }
    if keep != .mixed {
      if drop {
        mixed?.changed = nil
        detachView(&mixed)
      } else {
        mixed?.removeFromSuperview()
      }
    }
  }
  private var detailsTop: CGFloat { divider.frame.maxY + (expanded ? Gap.small : 0) }
  private var contentHeight: CGFloat {
    expanded ? detailsTop + (toolItems?.group.idealHeight ?? mixed?.height ?? hostedDetails.height) : detailsTop
  }
  private func placeDetails(refreshMixed: Bool = true) {
    let (origin, width) = (cgPoint(divider.frame.minX, detailsTop), divider.frame.width)
    if expanded {
      if let toolItems, let toolRow, let shown {
        if platformValue(mac: refreshMixed, ios: true) {
          toolItems.show(toolRow, version: shown.version, width: width, rightToLeft: rtl)
        }
        toolItems.frame = CGRect(origin: origin, size: cgSize(width, toolItems.group.idealHeight))
      } else if let mixed, let shown {
        if refreshMixed { _ = mixed.show(items, id: shown.id, version: shown.version, width: width, rightToLeft: rtl) }
        mixed.frame = CGRect(origin: origin, size: cgSize(width, mixed.height))
      } else { hostedDetails.place(at: origin, width: width) }
    }
    idealHeight = (contentHeight + Gap.row).rounded(.up)
    syncFlashFrame()
  }
  override func didLeaveScreen() {
    if !expanded { clearDetails(drop: true) }
    super.didLeaveScreen()
  }
}
final class TranscriptHistoryCell: TranscriptNativeCellView, TranscriptNativeRowProtocol {
  private let (style, disclosures): (TranscriptNativeTextStyle, TranscriptDisclosures)
  private let loadOlder: () -> Void
  private var (plan, button) = (nil as NativePlanCardView?, nil as NativeButton?)
  private var (styleSerial, history) = (-1, TranscriptTableHeader.History.none)
  var kind: TranscriptTableCellKind? { .native(.header) }
  #if os(macOS)
    private let cli: TranscriptTableCLIStyle
    private var loading: LoadingCaptionView?
    init(
      style: TranscriptTableTextStyle, cli: TranscriptTableCLIStyle, folds: TranscriptTableFolds,
      loadOlder: @escaping () -> Void
    ) {
      (self.style, self.cli, disclosures, self.loadOlder) = (style, cli, folds.disclosures, loadOlder)
      super.init(frame: .zero)
    }
  #else
    private var hydration: TranscriptCollectionLoadingCaption?
    private var (progress, spinner, caption) = (
      nil as UIStackView?, nil as UIActivityIndicatorView?, nil as NativeLabel?)
    init(style: TranscriptCollectionTextStyle, loadOlder: @escaping () -> Void) {
      (self.style, disclosures, self.loadOlder) = (style, style.disclosures, loadOlder)
      super.init(frame: .zero)
    }
  #endif
  required init?(coder: NSCoder) { nil }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard case .header(let hdr) = row.content else { return }
    #if os(macOS)
      let (serial, top) = (hdr.plan == nil ? style.serial : cli.serial, TranscriptTableHeaderView.topPadding(isCLI: hdr.isCLI))
    #else
      guard hdr.usesNativeCollectionHeader else { return }
      let (serial, top) = (style.serial, TranscriptTableHeaderView.topPadding(isCLI: hdr.isCLI, hasHinge: style.hasHinge))
    #endif
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    let choice = hdr.plan.map { disclosures.isOpen(PlanCard.disclosureKey($0)) }
    guard next != shown || styleSerial != serial || choice != plan?.expanded else { return }
    (styleSerial, shown, history) = (serial, next, hdr.history)
    let (avail, gap) = (hdr.isCLI ? max(0, width) : style.metrics(width: width).columnWidth, TranscriptTableHeaderView.rowGap(isCLI: hdr.isCLI))
    idealHeight = layoutHeaderControls(hdr, top: top, gap: gap, width: width, available: avail)
    if let section = hdr.plan, let open = choice {
      showPlan(section, expanded: open, at: idealHeight, width: width, gap: gap)
    } else { detachView(&plan) }
    #if os(iOS)
      updateAnimation()
    #endif
  }
  private func showPlan(_ section: EventSection, expanded: Bool, at top: CGFloat, width: CGFloat, gap: CGFloat) {
    let card = mount(&plan) { NativePlanCardView(frame: .zero) }
    let (key, ctx) = (PlanCard.disclosureKey(section), style.environment.unobservedValues ?? TabCtx())
    card.update(section, expanded: expanded, environment: ctx) { [weak self, weak card] open in
      guard let self, let card, plan === card else { return }
      #if os(iOS)
        guard style.environment.unobservedValues?.isEnabled != false else { return }
      #endif
      disclosures.setOpen(open, for: key, notify: platformValue(mac: false, ios: true))
      showPlan(section, expanded: open, at: top, width: width, gap: gap)
      notifyRowSizeChanged()
    }
    #if os(macOS)
      let col = cli.column(width: width)
      let lead = col.leading
    #else
      let pts = style.cli?.text.points ?? UIFontMetrics(forTextStyle: .body).scaledValue(
        for: CGFloat(ctx.transcriptAppearance.fontSize), compatibleWith: currentTraits)
      let col = TranscriptTableCLIColumn(
        rowWidth: width, points: pts, layoutWidth: style.layoutWidth, maxWidth: style.maxWidth,
        scale: style.scale, hasHinge: style.hasHinge)
      let lead = style.layoutDirection == .rightToLeft ? width - col.leading - col.width : col.leading
    #endif
    card.frame = CGRect(origin: cgPoint(lead, top), size: card.size(at: col.width))
    idealHeight = card.frame.maxY + gap
  }
  private func layoutHeaderControls(
    _ hdr: TranscriptTableHeader, top: CGFloat, gap: CGFloat, width: CGFloat, available: CGFloat
  ) -> CGFloat {
    let initialRead = hdr.empty != nil
    let showsLoading = initialRead || history == .loading
    let showsLoad = !showsLoading && history == .offersOlder
    if !showsLoad { button?.removeFromSuperview() }
    #if os(macOS)
      if showsLoading {
        let pad = initialRead ? EmptyTranscriptView.loadingPadding : 0
        let view = mount(&loading) { LoadingCaptionView(title: "") }
        view.title = initialRead ? EmptyTranscriptView.loadingTitle : TranscriptTableHeader.History.loadingTitle
        view.identify(initialRead ? EmptyTranscriptView.loadingIdentifier : TranscriptTableHeader.History.loadingIdentifier)
        return view.stackFrame(floor((width - available) / 2), top + pad, available, view.contentSizeThatFits(width: available).height) + pad + gap
      }
      loading?.removeFromSuperview()
    #else
      if initialRead {
        progress?.removeFromSuperview()
        spinner?.stopAnimating()
        let cat = currentTraits.preferredContentSizeCategory
        let view = mount(&hydration) { TranscriptCollectionLoadingCaption(category: cat) }
        view.category = cat
        let pad = EmptyTranscriptView.loadingPadding
        return view.stackFrame(floor((width - available) / 2), top + pad, available, view.contentSizeThatFits(width: available).height)
          + pad + TranscriptTableHeaderView.rowGap(isCLI: false)
      }
      hydration?.removeFromSuperview()
      if history == .loading {
        let stack = mount(&progress) {
          let ind = UIActivityIndicatorView(style: .medium)
          ind.hidesWhenStopped = false
          let lbl = NativeLabel(TranscriptTableHeader.History.loadingTitle, secondary: true)
          lbl.align(.center)
          (spinner, caption) = (ind, lbl)
          let stack = UIStackView(arrangedSubviews: [ind, lbl])
          (stack.axis, stack.alignment, stack.spacing) = (.vertical, .center, Gap.small)
          stack.configureAccessibility(
            id: TranscriptTableHeader.History.loadingIdentifier, label: TranscriptTableHeader.History.loadingTitle,
            role: .staticText, isElement: true)
          return stack
        }
        caption?.font = .preferredFont(forTextStyle: .body, compatibleWith: currentTraits)
        let size = stack.systemLayoutSizeFitting(
          cgSize(available, UIView.layoutFittingCompressedSize.height),
          withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        return stack.stackFrame(floor((width - size.width) / 2), top, size.width, ceil(size.height)) + gap
      }
      spinner?.stopAnimating()
      progress?.removeFromSuperview()
    #endif
    guard showsLoad else { return top }
    let control = mount(&button) {
      NativeButton(
        TranscriptTableHeader.History.loadTitle, symbol: TranscriptTableHeader.History.loadSymbol,
        role: .link, id: TranscriptTableHeader.History.loadIdentifier
      ) { [weak self] in if self?.history == .offersOlder { self?.loadOlder() } }
    }
    let (fit, minSide) = (control.contentSizeThatFits(width: available), platformValue(mac: CGFloat(0), ios: 44))
    let size = cgSize(min(available, max(minSide, ceil(fit.width))), max(minSide, ceil(fit.height)))
    return control.stackFrame(floor((width - size.width) / 2), top, size.width, size.height) + gap
  }
  #if os(iOS)
    override func attachmentChanged() { updateAnimation() }
    private func updateAnimation() {
      guard history == .loading else { return }
      if isAttachedToWindow { spinner?.startAnimating() } else { spinner?.stopAnimating() }
    }
    private var currentTraits: UITraitCollection {
      UITraitCollection(
        preferredContentSizeCategory:
          style.environment.values?.dynamicTypeSize.category ?? traitCollection.preferredContentSizeCategory)
    }
  #endif
}
#if os(macOS)
  extension TranscriptTableRow {
    nonisolated var usesNativeCell: Bool {
      switch content {
      case .segment(let entry): if case .worked = entry.segment { true } else { nativeToolKind != nil }
      case .header(let hdr): hdr.usesNativeHistoryCell
      case .footer(let ftr): ftr.usesNativeWorkingLine
      case .block: false
      }
    }
  }
  @MainActor final class TranscriptTableFolds {
    let disclosures: TranscriptDisclosures
    init(disclosures: TranscriptDisclosures = TranscriptDisclosures()) { self.disclosures = disclosures }
    func isExpanded(_ key: String, isLive: Bool) -> Bool { disclosures.isOpen(key, default: isLive) }
    func setExpanded(_ isExpanded: Bool, for key: String) { disclosures.setOpen(isExpanded, for: key) }
  }
  final class TranscriptTableFoldButton: NSView {
    static let labelInset: CGFloat = 2
    private static let labelColor = NSColor(name: nil) { _ in NSColor.labelColor.withAlphaComponent(0.76) }
    private static let symbolStyle = NSImage.SymbolConfiguration(
      pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
    static let chevronImage = NativeImage.symbol("chevron.right")?.withSymbolConfiguration(symbolStyle)
    private static let tintedChevron = chevronImage?.withSymbolConfiguration(
      symbolStyle.applying(.init(paletteColors: [.labelColor])))
    static var animates: Bool {
      Theme.Motion.isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var toggled: (() -> Void)?
    let title = NSTextFieldCell(textCell: "")
    private var (titleSize, isHovered, hoverColor, size) = (NSSize.zero, false, nil as NSColor?, CGFloat(0))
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
      (title.textColor, title.lineBreakMode, title.usesSingleLineMode) = (Self.labelColor, .byClipping, true)
      configureAccessibility(value: "Collapsed", role: .button, isElement: true)
      onHover { [weak self] in self?.setHovered($0) }
    }
    required init?(coder: NSCoder) { nil }
    func show(title text: String, identifier: String, tooltip: String?, size: CGFloat, hover: NSColor?) {
      if title.stringValue != text || size != self.size {
        title.stringValue = text
        if size != self.size { (self.size, title.font) = (size, .systemFont(ofSize: size)) }
        let measured = title.attributedStringValue.size()
        titleSize = cgSize(ceil(measured.width), ceil(measured.height))
        setNeedsRedraw()
      }
      hoverColor = hover
      setToolTip(tooltip)
      if isHovered { setNeedsRedraw() }
      configureAccessibility(id: "worked-fold-\(identifier)", label: text)
    }
    static func controlHeight(font: NSFont) -> CGFloat {
      let text = (font.ascender - font.descender + font.leading).rounded(.up)
      return max(Theme.Control.target, max(text, chevronImage?.size.height ?? 0) + 2 * Gap.extraSmall)
    }
    override var fittingSize: NSSize {
      let sym = Self.chevronImage?.size ?? .zero
      return cgSize(
        titleSize.width + Gap.small + max(sym.width, sym.height),
        Self.controlHeight(font: title.font ?? .systemFont(ofSize: size)))
    }
    override func draw(_ dirtyRect: NSRect) {
      if hoverOpacity > 0, let hoverColor {
        bounds.fillRounded(radius: Theme.Radius.small, color: hoverColor.withAlphaComponent(hoverColor.alphaComponent * hoverOpacity))
      }
      title.draw(
        withFrame: cgRect(-Self.labelInset, ((bounds.height - titleSize.height) / 2).rounded(), titleSize.width + 2 * Self.labelInset, titleSize.height),
        in: self)
      guard let img = Self.tintedChevron, let ctx = NSGraphicsContext.current?.cgContext else { return }
      let rect = cgRect(titleSize.width + Gap.small, ((bounds.height - img.size.height) / 2).rounded(), img.size.width, img.size.height)
      ctx.saveGState()
      defer { ctx.restoreGState() }
      if chevronAngle != 0 {
        ctx.translateBy(x: rect.midX, y: rect.midY)
        ctx.rotate(by: chevronAngle)
        ctx.translateBy(x: -rect.midX, y: -rect.midY)
      }
      img.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.7)
    }
    func reveal(_ content: NSView) {
      guard Self.animates else { return }
      let rot = chevronAngle
      (chevronAngle, content.alphaValue) = (isExpanded ? 0 : -.pi / 2, 0)
      NSAnimationContext.runAnimationGroup { ctx in
        (ctx.duration, ctx.timingFunction) = (0.2, CAMediaTimingFunction(name: .easeInEaseOut))
        (animator().chevronAngle, content.animator().alphaValue) = (rot, 1)
      }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    private func setHovered(_ hovered: Bool) {
      guard hovered != isHovered else { return }
      isHovered = hovered
      let alpha: CGFloat = hovered ? 1 : 0
      guard Self.animates else {
        hoverOpacity = alpha
        return
      }
      NSAnimationContext.runAnimationGroup { ctx in
        (ctx.duration, ctx.timingFunction) = (0.16, CAMediaTimingFunction(name: .easeOut))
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
  final class TranscriptTableSpacerCell: TranscriptPassiveView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    private(set) var idealHeight: CGFloat = 0
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      (shown, kind) = (.init(id: row.id, version: version, width: width), .native(row.kind))
      idealHeight =
        if case .footer(let ftr) = row.content { TranscriptTableFooterView.bottomPadding(isCLI: ftr.isCLI, hasContent: false) }
        else { 0 }
    }
    func settle() {}
  }
  struct TranscriptTableCaptionLabel {
    static let font = NSFont.preferredFont(forTextStyle: .caption1)
    static let textHeight = ceil(font.ascender - font.descender + font.leading)
    static let baseline = NSLayoutManager().defaultBaselineOffset(for: font)
    let image: NSImage?
    let imageFrame: CGRect
    let (textTop, height): (CGFloat, CGFloat)
    init(symbol: String, font: NSFont = Self.font, weight: NSFont.Weight = .regular) {
      let base = font == Self.font ? Self.baseline : NSLayoutManager().defaultBaselineOffset(for: font)
      let textH = ceil(font.ascender - font.descender + font.leading)
      let cfg = NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: weight)
      let img = NativeImage.symbol(symbol)?.withSymbolConfiguration(cfg)
      image = img
      let size = img?.size ?? .zero
      let top = img.map { base - font.capHeight / 2 - (size.height - $0.alignmentRect.midY) } ?? 0
      textTop = -min(0, top)
      imageFrame = CGRect(origin: cgPoint(0, textTop + top), size: size)
      height = max(textH, top + size.height) + textTop
    }
  }
#endif
