import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias RoutingParagraph = NSTextField
  typealias MacSystemNoticeCell = TranscriptSystemNoticeCell
  typealias MacSideQuestionActivity = TranscriptSideQuestionCard
#else
  import UIKit
  typealias RoutingParagraph = UITextView
#endif


final class TranscriptRoutingCard: TranscriptNativeCellView, TranscriptGroupCard,
  TranscriptFlashRow
{
  let style: TranscriptNativeTextStyle
  private let (disclosures, grouped): (TranscriptDisclosures, Bool)
  private let wrapWatcher = TranscriptCodeWrapWatcher()
  private let (heading, icon) = (
    NativeLabel("", lines: 0), NativeIcon(symbol: "brain", tintColor: .secondaryLabel)
  )
  private let toggle = NativeButton(
    "Show raw routing response", id: "smart-routing-raw", iconOnly: true)
  private let progress = NativeSpinner(size: .mini, spinning: false)
  private let headerRow = NativeStack(
    .horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
  private let card = NativeStack(
    .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small))
  private var (key, disclosureSymbol, styleSerial, rtl) = ("", "", -1, false)
  private var raw: ToolCodePanel?
  private var content: (arguments: String?, output: String?, judging: Bool)?
  private(set) var memberExpanded = false
  var memberHeight: CGFloat { idealHeight }
  var kind: TranscriptTableCellKind? { .smartRouting }
  var memberSizeChanged: (() -> Void)?
  var flashFrame: CGRect { card.frame }
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false) {
    (self.style, self.disclosures, self.grouped) = (style, disclosures, grouped)
    super.init(frame: .zero)
    card.configureAccessibility(id: "smart-routing-card", role: .group)
    progress.configureAccessibility(isElement: false)
    toggle.onPress = { [weak self] in self?.toggleRaw() }
    headerRow.append(icon, fixed: Theme.Control.icon)
    headerRow.append(heading, share: 1, hugs: true)
    headerRow.append(progress)
    headerRow.appendSpace()
    headerRow.append(toggle)
    card.setViews([headerRow])
    addSubview(card)
  }
  required init?(coder: NSCoder) { nil }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    if let member = row.toolMember {
      show(member, as: .init(id: row.id, version: version, width: width))
    }
  }
  func show(_ member: TranscriptToolMember, as next: TranscriptTableShown) {
    guard case .routing(let entry, let call) = member else { return }
    let choice = disclosures.madeChoice(member.disclosureKey) ?? false
    guard shown != next || choice != memberExpanded || style.serial != styleSerial else { return }
    let nextData = (call.detail("arguments"), entry.outputToCopy, entry.isRunning)
    let same =
      content.map {
        $0.arguments == nextData.0 && $0.output == nextData.1 && $0.judging == nextData.2
      }
      ?? false
    let rebind = shown?.id != next.id
    let update = rebind || !same || style.serial != styleSerial
    if rebind, shown != nil {
      detachView(&raw)
      card.setViews([headerRow])
    }
    (shown, key, styleSerial, content, memberExpanded) = (
      next, member.disclosureKey, style.serial, nextData, choice
    )
    if update { updateCard(judging: nextData.2, arguments: nextData.0, output: nextData.1) }
    render(updateRaw: update)
    if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
  }
  private func updateCard(judging: Bool, arguments: String?, output: String?) {
    let ctx = style.environment.values ?? NativeViewContext()
    rtl = ctx.isRightToLeft
    let plan = SmartRoutingPlan.read(arguments: arguments, output: output)
    let font = RoutingText.font(style)
    let med = NativeFont.systemFont(ofSize: font.pointSize, weight: .medium)
    let hdr = NSMutableAttributedString(
      attributedString: styledText("Smart routing", font: med, color: .primaryLabel))
    hdr.append(styledText("  " + plan.status(judging: judging), font: font, color: .secondaryLabel))
    heading.attributedText = hdr
    (progress.isHidden, progress.isSpinning, toggle.isHidden) = (!judging, judging, output == nil)
    card.applyCardSurface(in: ctx, radius: Theme.Radius.small)
    for stack in [card, headerRow] { stack.applyLayoutDirection(ctx.layoutDirection) }
    var rows: [NativeView] = [headerRow]
    if judging || plan.isSized {
      rows.append(
        contentsOf: plan.tasks.map { makeTask($0, judging: judging, font: font, ctx: ctx) })
    } else {
      let text = output ?? SmartRoutingPlan.missingDecision
      rows.append(NativeSelectableText(text, font: font, secondary: true))
    }
    card.setViews(rows)
  }
  private func makeTask(
    _ task: SmartRoutingPlan.Task, judging: Bool, font: NativeFont, ctx: NativeViewContext
  ) -> NativeStack {
    let title = NativeLabel("", lines: 1)
    title.attributedText = styledText(
      task.title, font: .monospaced(size: font.pointSize), color: .primaryLabel)
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    line.applyLayoutDirection(ctx.layoutDirection)
    line.append(title, share: 1, hugs: true)
    if !task.agent.isEmpty {
      let lbl = NativeLabel("→ \(task.agent)", font: font, secondary: true, lines: 1)
      line.append(lbl, share: 1, hugs: true)
    }
    line.appendSpace()
    let badge = task.model != nil
    let modelFont = badge ? .monospaced(size: max(9, font.pointSize * 0.76), weight: .medium) : font
    let text = task.model.map(SmartRoutingPlan.shortModelName) ?? (judging ? "Sizing…" : "—")
    let model = NativeLabel(text, font: modelFont, secondary: !badge, lines: 1)
    model.align(.center)
    model.setAccessibilityLabelOptional(task.model)
    model.setToolTip(task.model)
    let pad = ContentInsets(horizontal: badge ? 6 : 0, vertical: badge ? 2 : 0)
    let pill = NativeStack(.horizontal, insets: pad, views: [model])
    if badge {
      pill.setSurface(background: .transcriptQuaternaryLabel, cornerRadius: 8, continuous: false)
    }
    line.append(pill)
    let box = NativeStack(.vertical, spacing: 2, views: [line])
    box.applyLayoutDirection(ctx.layoutDirection)
    if !task.rationale.isEmpty {
      box.append(NativeSelectableText(task.rationale, font: font, secondary: true))
    }
    return box
  }
  private func toggleRaw() {
    guard content?.output != nil else { return }
    memberExpanded.toggle()
    disclosures.choice(key).isExpanded = memberExpanded
    render(updateRaw: false)
    notifySize()
  }
  private func render(updateRaw: Bool) {
    let sym = TranscriptChevron.symbol(expanded: memberExpanded, rtl: rtl)
    if sym != disclosureSymbol {
      disclosureSymbol = sym
      toggle.setSymbol(sym)
      let state = memberExpanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      toggle.configureAccessibility(value: state)
    }
    if memberExpanded, let output = content?.output {
      let panel = raw ?? ToolCodePanel()
      if updateRaw || raw == nil {
        TranscriptToolDetailStyle(style: style).showCode(
          output, language: "json", maxLines: 30, in: panel)
        wrapWatcher.watch(in: style.environment) { [weak self] in
          guard let self else { return }
          guard memberExpanded else {
            raw = nil
            return
          }
          guard raw != nil else { return }
          let prev = idealHeight
          render(updateRaw: true)
          if idealHeight != prev { notifySize() }
        }
        raw = panel
      }
      display(panel, when: true)
    } else {
      raw?.removeFromSuperview()
      if updateRaw { raw = nil }
    }
    place()
  }
  override func attachmentChanged() { if !memberExpanded, !isAttachedToWindow { raw = nil } }
  override func didLeaveScreen() {
    if !memberExpanded { raw = nil }
    super.didLeaveScreen()
  }
  private func place() {
    guard let shown else { return }
    let col = style.toolCardMetrics(width: shown.width, grouped: grouped)
    var bottom = ceil(card.preferredSize(in: .init(width: col.columnWidth)).height)
    if memberExpanded, content?.output != nil, let raw {
      let (pad, inner) = (Theme.Spacing.small, max(0, col.columnWidth - 2 * Theme.Spacing.small))
      bottom = raw.stackFrame(col.columnX + pad, bottom, inner, raw.height(for: inner)) + pad
    }
    card.frame = CGRect(x: col.columnX, y: 0, width: col.columnWidth, height: ceil(bottom))
    card.layoutNow()
    idealHeight = card.frame.height + (grouped ? 0 : Theme.Spacing.row)
  }
  private func notifySize() {
    memberSizeChanged?()
    notifyRowSizeChanged()
  }
}
enum RoutingText {
  static func font(_ style: TranscriptNativeTextStyle) -> NativeFont {
    (style.environment.values ?? NativeViewContext()).font(.callout)
  }
  static func paragraph() -> RoutingParagraph {
    #if os(macOS)
      let view = NSTextField(wrappingLabelWithString: "")
      (view.textColor, view.isSelectable) = (.secondaryLabelColor, true)
      return view
    #else
      let view = UITextView()
      (view.isScrollEnabled, view.isEditable, view.isSelectable) = (false, false, true)
      (view.textContainerInset, view.textContainer.lineFragmentPadding) = (.zero, 0)
      (view.backgroundColor, view.textColor) = (.clear, .secondaryLabel)
      return view
    #endif
  }
  static func set(_ view: RoutingParagraph, text: String, font: NativeFont) {
    view.font = font
    #if os(macOS)
      if view.stringValue != text { view.stringValue = text }
    #else
      if view.text != text { view.text = text }
    #endif
  }
  static func height(_ view: RoutingParagraph, width: CGFloat) -> CGFloat {
    #if os(macOS)
      let rect = CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
      return ceil(view.cell?.cellSize(forBounds: rect).height ?? view.intrinsicContentSize.height)
    #else
      ceil(view.sizeThatFits(CGSize(width: max(1, width), height: .greatestFiniteMagnitude)).height)
    #endif
  }
}
final class TranscriptSystemNoticeCell: TranscriptNativeCellView, TranscriptFlashRow {
  let style: TranscriptNativeTextStyle
  private let isExpandedState: (String) -> Bool
  private let setExpandedState: (String, Bool) -> Void
  private let (icon, chevron) = (
    NativeIcon(tintColor: .secondaryLabel), NativeIcon(tintColor: .secondaryLabel)
  )
  private let (title, toggle) = (
    NativeLabel("", secondary: true), TranscriptOverlayToggle.makeOverlayToggle()
  )
  private let headerRow = NativeStack(
    .horizontal, spacing: Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.tiny),
    alignment: .center)
  private var (detail, body, expanded, serial) = (
    nil as RoutingParagraph?, nil as String?, false, -1
  )
  private(set) var flashFrame = CGRect.zero
  #if os(macOS)
    var kind: TranscriptTableCellKind? { .systemNotice }
    private var noticeValues: NativeViewContext? { style.environment.values }
    convenience init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.init(
        style: style, isExpanded: { folds.isExpanded($0, isLive: false) },
        setExpanded: { folds.setExpanded($1, for: $0) })
    }
  #else
    var kind: TranscriptTableCellKind? { .native(.activity) }
    private var noticeValues: NativeViewContext? { style.environment.unobservedValues }
    convenience init(style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures) {
      self.init(
        style: style, isExpanded: { disclosures.madeChoice($0) == true },
        setExpanded: { key, open in
          disclosures.choice(key).isExpanded = open
          disclosures.changed()
        })
    }
  #endif
  init(
    style: TranscriptNativeTextStyle, isExpanded: @escaping (String) -> Bool,
    setExpanded: @escaping (String, Bool) -> Void
  ) {
    (self.style, isExpandedState, setExpandedState) = (style, isExpanded, setExpanded)
    super.init(frame: .zero)
    for view in [icon, title, chevron] as [NativeView] {
      view.configureAccessibility(isElement: false)
      view.setInteractionEnabled(false)
    }
    headerRow.append(icon)
    headerRow.append(title, share: 1, hugs: true)
    headerRow.append(chevron)
    addDecorative([headerRow], interactive: false)
    toggle.configureAccessibility(role: .button, isElement: true)
    toggle.setPrimaryAction(target: self, action: #selector(disclose))
    addSubview(toggle)
  }
  required init?(coder: NSCoder) { nil }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    let open = isExpandedState(TranscriptMarker.noticeKey(row.id))
    guard shown != next || serial != style.serial || expanded != (body != nil && open),
      let notice = row.systemNotice, let ctx = noticeValues
    else { return }
    let changed = shown?.id != row.id || shown?.version != version || serial != style.serial
    if changed {
      if shown?.id != row.id { removeDetail() }
      body = TranscriptMarker.noticeBody(notice)
      configure(notice, id: row.id, ctx: ctx)
    }
    (serial, shown) = (style.serial, next)
    if changed || expanded != (body != nil && open) {
      expanded = body != nil && open
      updateDisclosure(ctx)
    }
    place(ctx)
    showFlash(ctx.transcriptFocus?.flashedRowID)
  }
  private func configure(_ notice: Activity, id: String, ctx: NativeViewContext) {
    applyLayoutDirection(ctx.isRightToLeft)
    let (font, bold) = (ctx.font(.callout), ctx.font(.callout, weight: .semibold))
    let prefix = styledText(ctx.localized("System:"), font: bold, color: .secondaryLabel)
    let label = NSMutableAttributedString(attributedString: prefix)
    label.append(styledText(" " + notice.title, font: font, color: .secondaryLabel))
    title.attributedText = label
    title.align(ctx.isRightToLeft ? .right : .left)
    icon.showSymbol(TranscriptMarker.noticeSymbol(notice.status), pointSize: font.pointSize)
    identify("system-notice-\(id)")
    let hasBody = body != nil
    #if os(macOS)
      let isElem = true
    #else
      let isElem = !hasBody
    #endif
    configureAccessibility(role: hasBody ? .group : .staticText, isElement: isElem)
    setAccessibilityLabelOptional(hasBody ? nil : label.string)
    (chevron.isHidden, toggle.isHidden, toggle.isEnabled) = (
      !hasBody, !hasBody, hasBody && ctx.isEnabled
    )
    toggle.setPointerInteractive(hasBody)
    toggle.setToggleHover(style.palette?.hover)
    toggle.configureAccessibility(label: label.string, role: .button, isElement: hasBody)
    toggle.identify(hasBody ? "system-notice-toggle-\(id)" : nil)
    toggle.setAccessibilityHelpOptional(hasBody ? ctx.localized("Shows details") : nil)
  }
  @objc private func disclose() {
    guard let shown, toggle.isEnabled, body != nil, let ctx = noticeValues else { return }
    expanded.toggle()
    setExpandedState(TranscriptMarker.noticeKey(shown.id), expanded)
    updateDisclosure(ctx)
    place(ctx)
    notifyRowSizeChanged()
  }
  private func updateDisclosure(_ ctx: NativeViewContext) {
    guard body != nil else {
      toggle.setAccessibilityValueOptional(nil)
      return
    }
    toggle.setAccessibilityValueOptional(ctx.localized(expanded ? "Expanded" : "Collapsed"))
    toggle.setAccessibilityExpandedState(expanded)
    let sym = TranscriptChevron.symbol(expanded: expanded, rtl: ctx.isRightToLeft)
    chevron.showSymbol(sym, pointSize: ctx.font(.caption1).pointSize, weight: .semibold)
  }
  private func removeDetail() {
    #if os(macOS)
      detail?.abortEditing()
    #endif
    detachView(&detail)
  }
  private func place(_ ctx: NativeViewContext) {
    guard let shown else { return }
    let (col, rtl) = (style.metrics(width: shown.width), ctx.isRightToLeft)
    let width = col.columnWidth
    headerRow.applyLayoutDirection(ctx.layoutDirection)
    let fit = headerRow.preferredSize(in: .init(width: width))
    #if os(macOS)
      let minHdr: CGFloat = 0
    #else
      let minHdr: CGFloat = body != nil ? Theme.Control.target : 0
    #endif
    let (hdrW, hdrH) = (min(width, ceil(fit.width)), max(minHdr, ceil(fit.height)))
    headerRow.frame = CGRect(x: col.columnX + (width - hdrW) / 2, y: 0, width: hdrW, height: hdrH)
    headerRow.layoutNow()
    toggle.frame = headerRow.frame
    var bottom = toggle.frame.maxY
    if expanded, let body {
      bottom = placeDetail(body, col: col, top: bottom, rtl: rtl, ctx: ctx)
    } else {
      removeDetail()
    }
    flashFrame = CGRect(x: col.columnX, y: 0, width: width, height: bottom)
    idealHeight = flashFrame.height + Theme.Spacing.row
    flashView?.frame = flashFrame
    setNeedsRedraw()
  }
  private func placeDetail(
    _ body: String, col: TranscriptTableTextMetrics, top: CGFloat, rtl: Bool, ctx: NativeViewContext
  ) -> CGFloat {
    let font = ctx.font(.callout)
    #if os(macOS)
      let view = mount(&detail) {
        let field = RoutingText.paragraph()
        field.maximumNumberOfLines = TranscriptMarker.noticeLineLimit
        field.cell?.truncatesLastVisibleLine = true
        return field
      }
      RoutingText.set(view, text: body, font: font)
      let align: NSTextAlignment = rtl ? .right : .left
      if view.alignment != align { view.alignment = align }
      let pad = Theme.Spacing.medium - TranscriptTableFoldButton.labelInset
      let span = max(0, col.columnWidth - 2 * pad)
      let topY = top + Theme.Spacing.extraSmall + Theme.Spacing.small
      return view.stackFrame(col.columnX + pad, topY, span, RoutingText.height(view, width: span))
        + Theme.Spacing.small
    #else
      let view = mount(&detail) {
        let field = UITextView(usingTextLayoutManager: false)
        (field.isEditable, field.isSelectable, field.isScrollEnabled) = (false, true, false)
        field.textContainer.lineFragmentPadding = 0
        field.textContainer.maximumNumberOfLines = TranscriptMarker.noticeLineLimit
        field.textContainer.lineBreakMode = .byTruncatingTail
        let (vPad, hPad) = (Theme.Spacing.small, Theme.Spacing.medium)
        field.textContainerInset = UIEdgeInsets(top: vPad, left: hPad, bottom: vPad, right: hPad)
        field.setSurface(background: .quaternarySystemFill, cornerRadius: Theme.Radius.medium)
        field.textColor = .secondaryLabel
        return field
      }
      RoutingText.set(view, text: body, font: font)
      let span = ceil(
        view.sizeThatFits(CGSize(width: col.columnWidth, height: .greatestFiniteMagnitude)).height)
      return view.stackFrame(col.columnX, top + Theme.Spacing.extraSmall, col.columnWidth, span)
    #endif
  }
  #if os(macOS)
    override func draw(_ dirtyRect: NSRect) {
      guard let detail else { return }
      let pad = Theme.Spacing.small
      let rect = CGRect(
        x: flashFrame.minX, y: detail.frame.minY - pad, width: flashFrame.width,
        height: detail.frame.height + 2 * pad)
      rect.fillRounded(radius: Theme.Radius.medium, color: .quinaryLabelColor)
    }
  #endif
}
extension TranscriptTableRow {
  var sideQuestion: Row? {
    guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
      row.activity?.kind == .sidechat
    else { return nil }
    return row
  }
}
final class TranscriptSideQuestionCard: TranscriptFlippedView {
  private let style: TranscriptNativeTextStyle
  private let (stripe, symbol) = (NativeView(frame: .zero), NativeIcon(tintColor: .secondaryLabel))
  private let (title, summary) = (
    NativeLabel("", secondary: true), NativeLabel("", secondary: true)
  )
  private let (question, answerSlot, hostObserver) = (
    NativeSelectableText(), NativeSlot(), TranscriptObservation()
  )
  private let openTab: ContentButton
  private let openTabBox: SizedContent
  private let headerRow = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
  private let contentStack = NativeStack(
    .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
  private let cardRow = NativeStack(.horizontal, alignment: .fill)
  private var (row, cardWidth, serial, richSource, richSlot) = (
    nil as Row?, CGFloat(0), -1, nil as String?, nil as TranscriptPieceSlot?
  )
  private(set) var height: CGFloat = 0
  var changed: (() -> Void)?
  #if os(macOS)
    private var answer: MacSentMessageBody?
    private var sideQuestionValues: NativeViewContext? { style.environment.values }
  #else
    private let environment: TranscriptCollectionRowEnvironment
    private let prose: TranscriptSecondaryProse
    private var sideQuestionValues: NativeViewContext? { style.environment.unobservedValues }
  #endif
  init(style: TranscriptNativeTextStyle) {
    self.style = style
    #if os(macOS)
      let btn = MacPressButton(frame: .zero)
      (btn.cell, btn.isBordered, btn.imagePosition, btn.contentTintColor) = (
        MacPressButton.AccessibleCell(), false, .imageOnly, .controlAccent
      )
      btn.image = NativeImage.symbol("rectangle.portrait.and.arrow.right")
      openTab = btn
    #else
      let btn = TouchPrimaryActionButton(type: .system)
      btn.setImage(NativeImage.symbol("rectangle.portrait.and.arrow.right"), for: .normal)
      btn.isPointerInteractionEnabled = true
      openTab = btn
      environment = TranscriptCollectionRowEnvironment(style.environment)
      prose = TranscriptSecondaryProse(environment: style.environment, usesSecondaryColor: false) {
        let rich = style.environment.unobservedValues?.markdownOutputRendering == .rich
        return style.isEnabled && rich ? style.palette : nil
      }
    #endif
    openTabBox = SizedContent(openTab, width: Theme.Control.target, height: Theme.Control.target)
    super.init(frame: .zero)
    configureSemanticGroup()
    (clipsToBounds, answerSlot.isHidden) = (true, true)
    stripe.configureAccessibility(isElement: false)
    openTab.setPrimaryAction(target: self, action: #selector(open))
    headerRow.append(symbol)
    headerRow.append(title, share: 1)
    headerRow.append(openTabBox)
    contentStack.setViews([headerRow, question, summary, answerSlot])
    cardRow.append(stripe, fixed: 3)
    cardRow.append(contentStack, share: 1)
    addSubview(cardRow)
  }
  required init?(coder: NSCoder) { nil }
  private var inset: CGFloat { min(Theme.Spacing.medium, cardWidth / 5) }
  private var inner: CGFloat { max(0, cardWidth - 3 - 2 * inset) }
  func show(_ row: Row, width: CGFloat) {
    #if os(iOS)
      environment.prepare()
    #endif
    guard let act = row.activity, let ctx = sideQuestionValues else { return }
    let canOpen = ctx.conversationActions.openSideChat != nil
    let refresh = self.row != row || serial != style.serial || openTab.isHidden == canOpen
    guard refresh || width != cardWidth else { return }
    if self.row?.id != row.id {
      openTab.cancelButtonTracking()
      #if os(macOS)
        question.textField.abortEditing()
      #else
        question.textView.selectedRange = NSRange(location: 0, length: 0)
      #endif
      clearAnswer()
    }
    (self.row, cardWidth, serial) = (row, width, style.serial)
    let source = act.detail("answer")
    if refresh {
      identify("sidechat-\(row.id)")
      configureAppearance(row, ctx: ctx, canOpen: canOpen)
      let prompt = act.detail("question")
      (question.isHidden, question.text) = (prompt == nil, prompt ?? "")
      let noSummary = source != nil || act.summary.isEmpty
      (summary.isHidden, summary.value) = (noSummary, source != nil ? "" : act.summary)
    }
    #if os(macOS)
      if let source {
        if inner >= MessageTextContentView.minimumWidth,
          let split = MacSentMessageBody.split(for: source, style: style)
        {
          closeRichAnswer()
          let body = answer ?? MacSentMessageBody(frame: .zero)
          body.sizeChanged = { [weak self] in self?.resized() }
          body.show(source, pieces: split.pieces, style: style, width: inner)
          (answer, answerSlot.content, answerSlot.isHidden) = (body, body, false)
        } else {
          if answer != nil { clearAnswer() }
          showRichAnswer(source, width: inner)
        }
      } else {
        clearAnswer()
      }
    #else
      if source == nil { clearAnswer() }
    #endif
    place()
  }
  private func configureAppearance(_ row: Row, ctx: NativeViewContext, canOpen: Bool) {
    let (caption, callout) = (ctx.font(.caption1, weight: .semibold), ctx.font(.callout))
    (title.font, title.value, summary.font) = (caption, ctx.localized("Side question"), callout)
    symbol.showSymbol(
      ActivityKind.sidechat.systemImage, pointSize: caption.pointSize, weight: .semibold)
    let qFont = NativeFont.systemFont(ofSize: callout.pointSize, weight: .medium)
    (question.font, question.textColor) = (qFont, .primaryLabel)
    applyLayoutDirection(ctx.isRightToLeft)
    for stack in [cardRow, contentStack, headerRow] {
      stack.applyLayoutDirection(ctx.layoutDirection)
    }
    let align: NSTextAlignment = ctx.isRightToLeft ? .right : .left
    title.align(align)
    summary.align(align)
    question.alignment = align
    (openTab.isHidden, openTabBox.isHidden, openTab.isEnabled) = (
      !canOpen, !canOpen, canOpen && ctx.isEnabled
    )
    let tip = ctx.localized("Open this side question in its own tab")
    openTab.setToolTip(tip)
    openTab.configureAccessibility(
      id: "sidechat-open-tab-\(row.id)", label: ctx.localized("Open in Tab"), help: tip)
    let border = ThemeColor.border.resolve(in: ctx)
    applyCardSurface(in: ctx, border: border)
    stripe.setSurface(background: border)
  }
  @objc private func open() {
    guard openTab.isEnabled, let row, let ctx = sideQuestionValues, ctx.isEnabled else { return }
    ctx.conversationActions.openSideChat?(row)
  }
  override func attachmentChanged() {
    #if os(iOS)
      environment.setMounted(isAttachedToWindow)
    #endif
    observeHost()
  }
  private func observeHost() {
    guard !hostObserver.isActive, isAttachedToWindow else { return }
    let hidden = hostObserver.track {
      style.environment.values?.conversationActions.openSideChat == nil
    } onChange: { [weak self] in
      self?.observeHost()
    }
    if let row, hidden != openTab.isHidden {
      let prev = height
      show(row, width: cardWidth)
      if height != prev { changed?() }
    }
  }
  private func showRichAnswer(_ source: String, width: CGFloat) {
    let slot = richSlot ?? TranscriptPieceSlot(frame: .zero)
    slot.sizeChanged = { [weak self] in self?.resized() }
    if richSource != source || richSlot == nil {
      (richSlot, richSource) = (slot, source)
      #if os(macOS)
        let root = TranscriptClosureContent(width: width, env: style.environment) {
          MarkdownView(source).reusing($1, in: $0)
        }
      #else
        let root = TranscriptClosureContent(width: width, rowEnv: environment) {
          MarkdownView(source).reusing($1, in: $0)
        }
      #endif
      slot.show(root)
    }
    _ = slot.size(at: width)
    (answerSlot.content, answerSlot.isHidden) = (slot, false)
  }
  private func closeRichAnswer() {
    richSlot?.sizeChanged = nil
    (richSlot, richSource) = (nil, nil)
  }
  private func clearAnswer() {
    #if os(macOS)
      answer?.close()
      answer = nil
    #else
      prose.close()
    #endif
    closeRichAnswer()
    (answerSlot.content, answerSlot.isHidden) = (nil, true)
  }
  private func resized() {
    let prev = height
    place()
    if height != prev { changed?() }
  }
  private func place() {
    let pad = inset
    #if os(macOS)
      contentStack.insets = .init(pad)
      height = ceil(cardRow.preferredSize(in: .init(width: cardWidth)).height)
    #else
      let source = row?.activity?.detail("answer")
      let bot = source == nil ? pad : 0
      contentStack.insets = .init(top: pad, leading: pad, bottom: bot, trailing: pad)
      if let source {
        let rtl = style.layoutDirection == .rightToLeft
        (answerSlot.content, answerSlot.isHidden) = (nil, true)
        let topH = ceil(cardRow.preferredSize(in: .init(width: cardWidth)).height)
        let origin = CGPoint(x: rtl ? pad : pad + 3, y: topH + Theme.Spacing.small)
        if let span = prose.show(source, streaming: false, in: self, at: origin, width: inner) {
          closeRichAnswer()
          height = ceil(origin.y + span + pad)
        } else {
          contentStack.insets = .init(pad)
          showRichAnswer(source, width: inner)
          height = ceil(cardRow.preferredSize(in: .init(width: cardWidth)).height)
        }
      } else {
        height = ceil(cardRow.preferredSize(in: .init(width: cardWidth)).height)
      }
    #endif
    cardRow.frame = CGRect(x: 0, y: 0, width: cardWidth, height: height)
    cardRow.layoutNow()
  }
}
#if os(macOS)
  extension TranscriptSideQuestionCard: MacActivityDisclosure {}
#else
  final class TranscriptCollectionSideQuestion: TranscriptNativeCellView, TranscriptFlashRow {
    let style: TranscriptCollectionTextStyle
    private let card: TranscriptSideQuestionCard
    var kind: TranscriptTableCellKind? { .text(.activity) }
    var flashFrame: CGRect {
      card.frame.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
    init(style: TranscriptCollectionTextStyle) {
      (self.style, card) = (style, TranscriptSideQuestionCard(style: style))
      super.init(frame: .zero)
      configureSemanticGroup()
      addSubview(card)
      card.changed = { [weak self] in
        if let self, let shown { resizeIfHeightChanged { self.placeCard(width: shown.width) } }
      }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ item: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let row = item.sideQuestion else { return }
      shown = TranscriptTableShown(id: item.id, version: version, width: width)
      identify("sidechat-\(row.id)")
      card.show(row, width: style.metrics(width: width).columnWidth)
      placeCard(width: width)
      showFlash(style.environment.unobservedValues?.transcriptFocus?.flashedRowID)
    }
    private func placeCard(width: CGFloat) {
      let col = style.metrics(width: width)
      card.frame = CGRect(x: col.columnX, y: 0, width: col.columnWidth, height: card.height)
      idealHeight = ceil(card.height + Theme.Spacing.row)
      flashView?.frame = flashFrame
    }
  }
#endif
