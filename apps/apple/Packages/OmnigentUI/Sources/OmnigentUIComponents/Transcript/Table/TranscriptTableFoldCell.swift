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
  private var (mixed, toolItems) = (
    nil as TranscriptWorkedContent?, nil as TranscriptTableFoldToolGroup?
  )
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
    !items.isEmpty && (disclosures.madeChoice(WorkedFold.disclosureKey(items: items)) ?? isLive)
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
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
    #endif
    if isRestyle, abs(prev - idealHeight) >= 0.5 { notifyRowSizeChanged() }
  }
  @objc private func toggle() {
    guard !items.isEmpty else { return }
    expanded.toggle()
    disclosures.choice(WorkedFold.disclosureKey(items: items)).isExpanded = expanded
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
      let top = button.stackFrame(colX, 0, btnSz.width, btnSz.height)
      let divH = Self.dividerHeight
    #else
      button.applyLayoutDirection(rtl)
      var cfg = UIButton.Configuration.plain()
      var attr = AttributedString(title)
      attr.font = UIFont.systemFont(ofSize: style.ramp.body)
      let sym = expanded ? "chevron.down" : "chevron.forward"
      (cfg.attributedTitle, cfg.image, cfg.imagePlacement, cfg.imagePadding) = (
        attr, UIImage(systemName: sym), .trailing, Theme.Spacing.small
      )
      (cfg.contentInsets, cfg.baseForegroundColor) = (.zero, .secondaryLabel)
      cfg.preferredSymbolConfigurationForImage = .init(
        pointSize: style.captionFont.pointSize, weight: .semibold)
      button.configuration = cfg
      let state = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      button.configureAccessibility(label: title, value: state)
      let nat = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      let btnW = min(width, max(44, ceil(nat.width)))
      let btnH = max(44, ceil(nat.height + 2 * Theme.Spacing.extraSmall))
      let top = button.stackFrame(colX + (rtl ? width - btnW : 0), 0, btnW, btnH)
      let divH = 1 / max(1, style.scale)
    #endif
    divider.frame = CGRect(x: colX, y: top + Theme.Spacing.small, width: width, height: divH)
    showDetails(width: width, id: shown.id)
    placeDetails(refreshMixed: false)
  }
  private func showDetails(width: CGFloat, id: String) {
    guard expanded, let shown else {
      #if os(macOS)
        clearDetails(drop: true)
      #else
        clearDetails(drop: window == nil)
      #endif
      return
    }
    #if os(iOS)
      let isThought =
        if items.count == 1, case .activity(let row) = items[0] {
          row.activity?.kind == .reasoning
        } else { false }
      let (allowNative, allowMixed) = (true, items.count > 1 || isThought)
    #else
      let (allowNative, allowMixed) = (style.usesNativeTableGrid, style.usesNativeTableGrid)
    #endif
    if allowNative, let toolRow {
      clearDetails(drop: true, keep: .tools)
      let view = mount(&toolItems) {
        TranscriptTableFoldToolGroup(style: style, disclosures: disclosures)
      }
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
    let root = TranscriptTableFoldItemsRoot(
      id: id, items: items, decorations: decorations, width: width, environment: style.environment)
    hostedDetails.show(root, in: self) { [weak self] in self?.itemsSizeChanged() }
  }
  private enum DetailMode {
    case none
    case tools
    case mixed
    case hosted
  }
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
  private var detailsTop: CGFloat { divider.frame.maxY + (expanded ? Theme.Spacing.small : 0) }
  private var contentHeight: CGFloat {
    guard expanded else { return detailsTop }
    return detailsTop + (toolItems?.group.idealHeight ?? mixed?.height ?? hostedDetails.height)
  }
  private func placeDetails(refreshMixed: Bool = true) {
    let (origin, width) = (CGPoint(x: divider.frame.minX, y: detailsTop), divider.frame.width)
    if expanded {
      if let toolItems, let toolRow, let shown {
        #if os(macOS)
          let refresh = refreshMixed
        #else
          let refresh = true
        #endif
        if refresh {
          toolItems.show(toolRow, version: shown.version, width: width, rightToLeft: rtl)
        }
        let span = toolItems.group.idealHeight
        toolItems.frame = CGRect(origin: origin, size: CGSize(width: width, height: span))
      } else if let mixed, let shown {
        if refreshMixed {
          _ = mixed.show(
            items, id: shown.id, version: shown.version, width: width, rightToLeft: rtl)
        }
        mixed.frame = CGRect(origin: origin, size: CGSize(width: width, height: mixed.height))
      } else {
        hostedDetails.place(at: origin, width: width)
      }
    }
    idealHeight = (contentHeight + Theme.Spacing.row).rounded(.up)
    if flashingRowID != nil { flashView?.frame = flashFrame }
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
      (self.style, self.cli, disclosures, self.loadOlder) = (
        style, cli, folds.disclosures, loadOlder
      )
      super.init(frame: .zero)
    }
  #else
    private var hydration: TranscriptCollectionLoadingCaption?
    private var (progress, spinner, caption) = (
      nil as UIStackView?, nil as UIActivityIndicatorView?, nil as NativeLabel?
    )
    init(style: TranscriptCollectionTextStyle, loadOlder: @escaping () -> Void) {
      (self.style, disclosures, self.loadOlder) = (style, style.disclosures, loadOlder)
      super.init(frame: .zero)
    }
  #endif
  required init?(coder: NSCoder) { nil }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard case .header(let hdr) = row.content else { return }
    #if os(macOS)
      let serial = hdr.plan == nil ? style.serial : cli.serial
      let top = TranscriptTableHeaderView.topPadding(isCLI: hdr.isCLI)
    #else
      guard hdr.usesNativeCollectionHeader else { return }
      let serial = style.serial
      let top = TranscriptTableHeaderView.topPadding(isCLI: hdr.isCLI, hasHinge: style.hasHinge)
    #endif
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    let choice = hdr.plan.map { disclosures.madeChoice(PlanCard.disclosureKey($0)) ?? false }
    guard next != shown || styleSerial != serial || choice != plan?.expanded else { return }
    (styleSerial, shown, history) = (serial, next, hdr.history)
    let avail = hdr.isCLI ? max(0, width) : style.metrics(width: width).columnWidth
    let gap = TranscriptTableHeaderView.rowGap(isCLI: hdr.isCLI)
    idealHeight = layoutHeaderControls(hdr, top: top, gap: gap, width: width, available: avail)
    if let section = hdr.plan, let open = choice {
      showPlan(section, expanded: open, at: idealHeight, width: width, gap: gap)
    } else {
      detachView(&plan)
    }
    #if os(iOS)
      updateAnimation()
    #endif
  }
  private func showPlan(
    _ section: EventSection, expanded: Bool, at top: CGFloat, width: CGFloat, gap: CGFloat
  ) {
    let card = mount(&plan) { NativePlanCardView(frame: .zero) }
    let key = PlanCard.disclosureKey(section)
    let ctx = style.environment.unobservedValues ?? NativeViewContext()
    card.update(section, expanded: expanded, environment: ctx) { [weak self, weak card] open in
      guard let self, let card, plan === card else { return }
      #if os(iOS)
        guard style.environment.unobservedValues?.isEnabled != false else { return }
      #endif
      disclosures.choice(key).isExpanded = open
      #if os(iOS)
        disclosures.changed()
      #endif
      showPlan(section, expanded: open, at: top, width: width, gap: gap)
      notifyRowSizeChanged()
    }
    #if os(macOS)
      let col = cli.column(width: width)
      let lead = col.leading
    #else
      let pts =
        style.cli?.text.points
        ?? UIFontMetrics(forTextStyle: .body).scaledValue(
          for: CGFloat(ctx.transcriptAppearance.fontSize), compatibleWith: currentTraits)
      let col = TranscriptTableCLIColumn(
        rowWidth: width, points: pts, layoutWidth: style.layoutWidth, maxWidth: style.maxWidth,
        scale: style.scale, hasHinge: style.hasHinge)
      let lead =
        style.layoutDirection == .rightToLeft ? width - col.leading - col.width : col.leading
    #endif
    card.frame = CGRect(origin: CGPoint(x: lead, y: top), size: card.size(at: col.width))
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
        view.identify(
          initialRead ? EmptyTranscriptView.loadingIdentifier : TranscriptTableHeader.History.loadingIdentifier)
        let fitH = view.contentSizeThatFits(width: available).height
        return view.stackFrame(floor((width - available) / 2), top + pad, available, fitH) + pad
          + gap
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
        let fitH = view.contentSizeThatFits(width: available).height
        let end = view.stackFrame(floor((width - available) / 2), top + pad, available, fitH)
        return end + pad + TranscriptTableHeaderView.rowGap(isCLI: false)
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
          (stack.axis, stack.alignment, stack.spacing) = (.vertical, .center, Theme.Spacing.small)
          stack.configureAccessibility(
            id: TranscriptTableHeader.History.loadingIdentifier, label: TranscriptTableHeader.History.loadingTitle, role: .staticText,
            isElement: true)
          return stack
        }
        caption?.font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: currentTraits)
        let limit = CGSize(width: available, height: UIView.layoutFittingCompressedSize.height)
        let size = stack.systemLayoutSizeFitting(
          limit, withHorizontalFittingPriority: .required,
          verticalFittingPriority: .fittingSizeLevel)
        return stack.stackFrame(floor((width - size.width) / 2), top, size.width, ceil(size.height))
          + gap
      }
      spinner?.stopAnimating()
      progress?.removeFromSuperview()
    #endif
    guard showsLoad else { return top }
    let control = mount(&button) {
      NativeButton(
        TranscriptTableHeader.History.loadTitle, symbol: TranscriptTableHeader.History.loadSymbol, role: .link, id: TranscriptTableHeader.History.loadIdentifier
      ) { [weak self] in if self?.history == .offersOlder { self?.loadOlder() } }
    }
    let fit = control.contentSizeThatFits(width: available)
    #if os(macOS)
      let minSide: CGFloat = 0
    #else
      let minSide: CGFloat = 44
    #endif
    let size = CGSize(
      width: min(available, max(minSide, ceil(fit.width))), height: max(minSide, ceil(fit.height)))
    return control.stackFrame(floor((width - size.width) / 2), top, size.width, size.height) + gap
  }
  #if os(iOS)
    override func attachmentChanged() { updateAnimation() }
    private func updateAnimation() {
      guard history == .loading else { return }
      if isAttachedToWindow { spinner?.startAnimating() } else { spinner?.stopAnimating() }
    }
    private var currentTraits: UITraitCollection {
      let cat =
        style.environment.values?.dynamicTypeSize.category
        ?? traitCollection.preferredContentSizeCategory
      return UITraitCollection(preferredContentSizeCategory: cat)
    }
  #endif
}
#if os(macOS)
  extension TranscriptTableRow {
    nonisolated var usesNativeCell: Bool {
      switch content {
      case .segment(let entry):
        if case .worked = entry.segment { return true }
        return nativeToolKind != nil
      case .header(let hdr): return hdr.usesNativeHistoryCell
      case .footer(let ftr): return ftr.usesNativeWorkingLine
      case .block: return false
      }
    }
  }
  @MainActor final class TranscriptTableFolds {
    let disclosures: TranscriptDisclosures
    init(disclosures: TranscriptDisclosures = TranscriptDisclosures()) { self.disclosures = disclosures }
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
      systemSymbolName: "chevron.right", accessibilityDescription: nil
    )?.withSymbolConfiguration(symbolStyle)
    private static let tintedChevron = chevronImage?.withSymbolConfiguration(
      symbolStyle.applying(.init(paletteColors: [.labelColor])))
    static var animates: Bool {
      Theme.Motion.isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var toggled: (() -> Void)?
    let title = NSTextFieldCell(textCell: "")
    private var (titleSize, isHovered, hoverColor, size) = (
      NSSize.zero, false, nil as NSColor?, CGFloat(0)
    )
    @objc dynamic private var hoverOpacity: CGFloat = 0 { didSet { needsDisplay = true } }
    @objc dynamic private var chevronAngle: CGFloat = 0 { didSet { needsDisplay = true } }
    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
      let anim = key == #keyPath(chevronAngle) || key == #keyPath(hoverOpacity)
      return anim ? CABasicAnimation() : super.defaultAnimation(forKey: key)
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
      onHover { [weak self] in self?.setHovered($0) }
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
      hoverColor = hover
      setToolTip(tooltip)
      if isHovered { setNeedsRedraw() }
      configureAccessibility(id: "worked-fold-\(identifier)", label: text)
    }
    static func controlHeight(font: NSFont) -> CGFloat {
      let text = (font.ascender - font.descender + font.leading).rounded(.up)
      let pad = 2 * Theme.Spacing.extraSmall
      return max(Theme.Control.target, max(text, chevronImage?.size.height ?? 0) + pad)
    }
    override var fittingSize: NSSize {
      let sym = Self.chevronImage?.size ?? .zero
      return NSSize(
        width: titleSize.width + Theme.Spacing.small + max(sym.width, sym.height),
        height: Self.controlHeight(font: title.font ?? .systemFont(ofSize: size)))
    }
    override func draw(_ dirtyRect: NSRect) {
      if hoverOpacity > 0, let hoverColor {
        let color = hoverColor.withAlphaComponent(hoverColor.alphaComponent * hoverOpacity)
        bounds.fillRounded(radius: Theme.Radius.small, color: color)
      }
      let titleY = ((bounds.height - titleSize.height) / 2).rounded()
      let titleRect = CGRect(
        x: -Self.labelInset, y: titleY, width: titleSize.width + 2 * Self.labelInset,
        height: titleSize.height)
      title.draw(withFrame: titleRect, in: self)
      guard let img = Self.tintedChevron, let ctx = NSGraphicsContext.current?.cgContext else {
        return
      }
      let imgY = ((bounds.height - img.size.height) / 2).rounded()
      let rect = CGRect(
        x: titleSize.width + Theme.Spacing.small, y: imgY, width: img.size.width,
        height: img.size.height)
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
  final class TranscriptTableSpacerCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    private(set) var idealHeight: CGFloat = 0
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      (shown, kind) = (.init(id: row.id, version: version, width: width), .native(row.kind))
      idealHeight =
        if case .footer(let ftr) = row.content {
          TranscriptTableFooterView.bottomPadding(isCLI: ftr.isCLI, hasContent: false)
        } else { 0 }
    }
    func settle() {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  @MainActor struct TranscriptHistoryProgress {
    func initialView(in ctx: NativeViewContext) -> NativeStack {
      let caption = LoadingCaptionView(title: EmptyTranscriptView.loadingTitle)
      caption.identify(EmptyTranscriptView.loadingIdentifier)
      return NativeStack(.vertical, alignment: .center, views: [caption])
    }
  }
  struct TranscriptTableCaptionLabel {
    static let font = NSFont.preferredFont(forTextStyle: .caption1)
    static let textHeight = ceil(font.ascender - font.descender + font.leading)
    static let baseline = NSLayoutManager().defaultBaselineOffset(for: font)
    let image: NSImage?
    let imageFrame: CGRect
    let (textTop, height): (CGFloat, CGFloat)
    init(symbol: String, font: NSFont = Self.font, weight: NSFont.Weight = .regular) {
      let base =
        font == Self.font ? Self.baseline : NSLayoutManager().defaultBaselineOffset(for: font)
      let textH = ceil(font.ascender - font.descender + font.leading)
      let cfg = NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: weight)
      let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg)
      image = img
      let size = img?.size ?? .zero
      let top = img.map { base - font.capHeight / 2 - (size.height - $0.alignmentRect.midY) } ?? 0
      textTop = -min(0, top)
      imageFrame = CGRect(origin: CGPoint(x: 0, y: textTop + top), size: size)
      height = max(textH, top + size.height) + textTop
    }
  }
#endif
