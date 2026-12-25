import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif


final class TranscriptSentMessageCell: TranscriptNativeCellView, TranscriptGroupCard,
  TranscriptFlashRow
{
  let style: TranscriptNativeTextStyle
  let header = TranscriptSentHeader(frame: .zero)
  private let (card, bodySlot) = (NativeStack(.vertical, spacing: Gap.small), NativeSlot())
  private let (clock, observer) = (TranscriptSecondClock(), TranscriptObservation())
  private let (disclosures, grouped): (TranscriptDisclosures, Bool)
  private var (entry, message, recipientName) = (
    nil as ToolEntry?, nil as OutboundSessionMessage?, nil as String?
  )
  private var (canOpen, styleSerial) = (false, -1)
  private var richSlot: TranscriptPieceSlot?
  private(set) var memberExpanded = false
  var memberHeight: CGFloat { idealHeight }
  var kind: TranscriptTableCellKind? { .sentMessage }
  var memberSizeChanged: (() -> Void)?
  var flashFrame: CGRect { card.frame }
  #if os(macOS)
    private var bodyView: MacSentMessageBody?
  #endif
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false) {
    (self.style, self.disclosures, self.grouped) = (style, disclosures, grouped)
    super.init(frame: .zero)
    a11y(role: .group)
    bodySlot.isHidden = true
    card.setViews([header, bodySlot])
    addSubview(card)
    header.openRecipient = { [weak self] in
      if let self, canOpen, let msg = message {
        style.environment.values?.conversationActions.openSession?(msg.recipient)
      }
    }
    header.toggleBody = { [weak self] in self?.toggle() }
  }
  required init?(coder: NSCoder) { nil }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    let next = TranscriptTableShown(id: row.id, version: version, width: width)
    if shown?.id == row.id, shown?.version == version, let entry, let message {
      show(.outbound(entry, message), as: next)
    } else if let member = row.toolMember {
      show(member, as: next)
    }
  }
  func show(_ member: TranscriptToolMember, as next: TranscriptTableShown) {
    guard case .outbound(let entry, let msg) = member else { return }
    let open = disclosures.madeChoice(member.disclosureKey) ?? false
    guard shown != next || memberExpanded != open || styleSerial != style.serial else { return }
    let newDest = message?.recipient != msg.recipient
    (self.entry, message, shown, styleSerial, memberExpanded) = (
      entry, msg, next, style.serial, open
    )
    if newDest { observeDestination(redraw: false) }
    identify("outbound-session-message-\(entry.id)")
    render()
    updateClock()
    if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
  }
  private func observeDestination(redraw: Bool) {
    guard let message else { return }
    let dest = observer.retrack(
      {
        let acts = style.environment.values?.conversationActions
        let name = SessionOrigin.name(acts?.sessionTitle?(message.recipient))
        return (name, name != nil && acts?.openSession != nil)
      }, onChange: { [weak self] in self?.observeDestination(redraw: true) })
    let changed = recipientName != dest.0 || canOpen != dest.1
    (recipientName, canOpen) = dest
    if redraw && changed {
      updateHeader()
      resized()
    }
  }
  private func toggle() {
    guard let entry else { return }
    memberExpanded.toggle()
    disclosures.choice("outbound-\(entry.id)").isExpanded = memberExpanded
    render()
    notifySize()
  }
  private func updateHeader() {
    guard let message else { return }
    header.show(
      message, name: recipientName, canOpen: canOpen, expanded: memberExpanded, style: style)
  }
  private func closeBody() {
    #if os(macOS)
      bodyView?.close()
      bodyView = nil
    #endif
    richSlot?.sizeChanged = nil
    (richSlot, bodySlot.content, bodySlot.isHidden) = (nil, nil, true)
  }
  private func render() {
    guard let shown, let entry, let msg = message else { return }
    updateHeader()
    updateDuration()
    let sent = msg.status == .sent
    card.setSurface(
      background: .clear, border: sent ? .separator : .clear, borderWidth: sent ? 1 : 0,
      cornerRadius: Theme.Radius.medium)
    if memberExpanded {
      let colW = style.toolCardMetrics(width: shown.width, grouped: grouped).columnWidth
      let width = max(0, colW - 2 * (sent ? Gap.medium : 0))
      let showRich = { [weak self] in
        guard let self else { return }
        let slot = richSlot ?? TranscriptPieceSlot(frame: .zero)
        slot.sizeChanged = { [weak self] in self?.resized() }
        let root = TranscriptClosureContent(width: width, env: style.environment) { ctx, _ in
          let err = msg.error.map {
            contentLabel($0, font: ctx.font(.caption1), color: .secondaryText)
          }
          return NativeStack(
            spacing: Gap.small,
            views: [err, MarkdownView(msg.body).makeView(in: ctx)].compactMap { $0 }
          )
        }
        slot.show(root)
        _ = slot.size(at: width)
        (richSlot, bodySlot.content, bodySlot.isHidden) = (slot, slot, false)
      }
      #if os(macOS)
        if let split = MacSentMessageBody.split(for: msg.body, style: style) {
          richSlot?.sizeChanged = nil
          richSlot = nil
          let body = bodyView ?? MacSentMessageBody(frame: .zero)
          body.sizeChanged = { [weak self] in self?.resized() }
          body.show(
            msg.body, error: msg.error, rowID: entry.id, pieces: split.pieces, style: style,
            width: width)
          (bodyView, bodySlot.content, bodySlot.isHidden) = (body, body, false)
        } else {
          bodyView?.close()
          bodyView = nil
          showRich()
        }
      #else
        showRich()
      #endif
    } else {
      closeBody()
    }
    place()
  }
  private func updateDuration() {
    header.setDuration(
      entry.flatMap { message?.showsDuration(for: $0) == true ? $0.executionTime(at: Date()) : nil }
    )
  }
  override func attachmentChanged() { updateClock() }
  private func updateClock() {
    let hasStart = (entry?.call?.createdAt?.timeIntervalSince1970 ?? 0) > 0
    let running =
      isAttachedToWindow && entry?.isRunning == true && entry?.result?.createdAt == nil
      && hasStart && entry.map { message?.showsDuration(for: $0) == true } == true
    clock.update(running: running) { [weak self] in
      self?.updateDuration()
      self?.resized()
    }
  }
  private func place() {
    guard let shown else { return }
    let col = style.toolCardMetrics(width: shown.width, grouped: grouped)
    let sent = message?.status == .sent
    let pad = sent ? min(Gap.medium, col.columnWidth / 2) : 0
    card.insets = .init(horizontal: pad, vertical: sent ? Gap.small : Gap.tiny)
    let hgt = ceil(card.preferredSize(in: .init(width: col.columnWidth)).height)
    card.frame = cgRect(col.columnX, 0, col.columnWidth, hgt)
    card.layoutNow()
    idealHeight = hgt + (grouped ? 0 : Gap.row)
  }
  private func resized() {
    let prev = idealHeight
    place()
    if idealHeight != prev { notifySize() }
  }
  private func notifySize() {
    memberSizeChanged?()
    notifyRowSizeChanged()
  }
}
final class TranscriptSentHeader: NativeLayoutView {
  private let (verb, preview, duration) = (
    NativeLabel("", secondary: true, lines: 1), NativeLabel("", secondary: true, lines: 1),
    NativeLabel("", secondary: true, lines: 1)
  )
  private let (icon, chevron) = (
    NativeIcon(tintColor: .secondaryLabel), NativeIcon(tintColor: .secondaryLabel)
  )
  let (recipient, toggle): (NativeButtonBase, NativeButtonBase)
  var (openRecipient, toggleBody) = (nil as (() -> Void)?, nil as (() -> Void)?)
  private var (rtl, status) = (false, OutboundSessionMessage.Status.sent)
  override init(frame: CGRect) {
    #if os(macOS)
      (recipient, toggle) = (NSButton(), NSButton())
      for btn in [recipient, toggle] {
        btn.isBordered = false
        btn.setLineBreakMode(.byTruncatingTail)
      }
    #else
      (recipient, toggle) = (UIButton(type: .system), UIButton(type: .custom))
      recipient.setLineBreakMode(.byTruncatingTail)
    #endif
    super.init(frame: frame)
    duration.isHidden = true
    addSubviews([icon, verb, recipient, preview, duration, chevron, toggle])
    a11y(id: "message-destination", role: .group)
    for lbl in [verb, preview, duration] { lbl.configureAccessibility(isElement: false) }
    recipient.setPrimaryAction(target: self, action: #selector(open))
    toggle.setPrimaryAction(target: self, action: #selector(disclose))
    setAccessibleElements([recipient, toggle])
  }
  @objc private func open() { openRecipient?() }
  @objc private func disclose() { toggleBody?() }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let wid = limit.width ?? bounds.width
    return cgSize(wid, fit(width: wid))
  }
  override func arrange(in rect: CGRect) { _ = fit(width: rect.width) }
  func show(
    _ msg: OutboundSessionMessage, name: String?, canOpen: Bool, expanded: Bool, style: TranscriptNativeTextStyle
  ) {
    let title = name.map { "@\($0)" } ?? sloc("another session")
    let (detail, ctx) = (msg.detail(expanded: expanded) ?? "", style.environment.values ?? .init())
    (status, rtl) = (msg.status, ctx.isRightToLeft)
    let font = ctx.font(.caption1)
    (verb.maximumNumberOfLines, preview.maximumNumberOfLines, verb.font, preview.font) = (
      status == .sent ? 1 : 0, status == .unconfirmed ? 0 : 1, font, font
    )
    duration.font = .monospacedDigit(size: font.pointSize)
    (verb.value, preview.value) = (msg.status.verb, detail)
    icon.show(symbol: msg.status.symbol, tintColor: .secondaryLabel)
    chevron.show(
      symbol: expanded ? "chevron.up" : (rtl ? "chevron.left" : "chevron.right"),
      tintColor: .secondaryLabel)
    recipient.a11y(
      id: canOpen ? "message-destination-open-\(msg.recipient)" : nil,
      label: "\(msg.status.verb) \(title)", role: canOpen ? .button : .staticText)
    toggle.a11y(label: sloc(expanded ? "Hide message" : "Show message"), value: detail)
    let link = Theme.link.resolve(in: ctx)
    #if os(macOS)
      recipient.attributedTitle = styledText(
        title, font: font, color: canOpen ? link : .secondaryLabelColor)
      recipient.isEnabled = canOpen
      recipient.setToolTip(canOpen ? name.map { "Open \($0)" } : nil)
    #else
      recipient.titleLabel?.font = font
      recipient.setTitle(title, for: .normal)
      recipient.setTitleColor(canOpen ? link : .secondaryLabel, for: .normal)
      recipient.isUserInteractionEnabled = canOpen
    #endif
  }
  func setDuration(_ text: String?) {
    duration.isHidden = text == nil
    guard let text else { return }
    let ptSz =
      preview.font?.pointSize ?? NativeFont.preferredFont(forTextStyle: .caption1).pointSize
    (duration.font, duration.value) = (.monospacedDigit(size: ptSz), text)
  }
  func fit(width: CGFloat) -> CGFloat {
    let gap = Gap.tiny
    let hgt = ceil(
      max(
        verb.intrinsicContentSize.height, recipient.intrinsicContentSize.height, Theme.Control.icon)
    )
    let (iconW, arrowW) = (ceil(hgt * 0.7), ceil(hgt * 0.65))
    let (verbW, nameW, prevW) = (
      verb.value.isEmpty ? 0 : verb.lineWidth, ceil(recipient.intrinsicContentSize.width),
      preview.value.isEmpty ? 0 : preview.lineWidth
    )
    let timeW = duration.isHidden ? 0 : ceil(duration.intrinsicContentSize.width) + gap
    let rowW =
      iconW + verbW + nameW + 2 * gap + Gap.small + prevW + (prevW > 0 ? gap : 0) + timeW + arrowW
    let stacked = status != .sent && rowW > width
    var (edge, top, lineH): (CGFloat, CGFloat, CGFloat) = (0, 0, hgt)
    func put(_ view: NativeView, _ proposed: CGFloat, gap nextGap: CGFloat = 0) {
      let span = min(max(0, proposed), max(0, width - edge))
      view.placeRTL(edge, top, span, lineH, in: width, rtl)
      edge = min(width, edge + span + nextGap)
    }
    func nextLine() { (top, edge, lineH) = (top + lineH + gap, 0, hgt) }
    if stacked { lineH = max(hgt, verb.height(for: width - iconW - gap)) }
    put(icon, iconW, gap: gap)
    put(verb, verbW, gap: gap)
    if stacked { nextLine() }
    let avail = max(0, width - edge - Gap.small - arrowW - gap)
    put(
      recipient, min(nameW, stacked ? width : max(avail / 2, avail - prevW - timeW)), gap: Gap.small
    )
    if stacked { nextLine() }
    let (start, noteRoom) = (edge, max(0, width - edge - arrowW - timeW - gap))
    if stacked && status == .unconfirmed { lineH = max(hgt, preview.height(for: noteRoom)) }
    put(preview, min(prevW, noteRoom), gap: prevW > 0 ? gap : 0)
    if !duration.isHidden { put(duration, timeW - gap, gap: gap) }
    put(chevron, arrowW)
    toggle.frame = cgRect(rtl ? width - edge : start, top, edge - start, lineH)
    return top + lineH
  }
}
#if os(macOS)
  extension TranscriptRespondingView: TranscriptTableAccessorySurface {
    var idealSize: CGSize { cgSize(offeredWidth, lineHeight) }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      show(width: width, preparing: accessory == .preparing)
    }
  }
  final class MacSentMessageBody: TranscriptFlippedView, NativeMeasuring {
    private var (warning, runs, gaps, pendingResize) = (
      nil as NSTextField?, [] as [TranscriptTableTextRun], [] as [CGFloat], false
    )
    var sizeChanged: (() -> Void)?
    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let wid = limit.width ?? bounds.width
      return cgSize(wid, fit(width: wid))
    }
    static func split(for source: String, style: TranscriptTableTextStyle) -> MessageTextSplit? {
      guard style.isEnabled, style.usesNativeTableGrid, let ctx = style.environment.values,
        ctx.markdownOutputRendering == .rich
      else { return nil }
      let split = MessageTextSplits.shared.split(source, ramp: style.ramp)
      guard ctx.workspaceFileLinks == nil || split.cited.isEmpty else { return nil }
      for piece in split.pieces {
        guard piece.inlineMath.isEmpty else { return nil }
        if case .block(let block) = piece.content {
          guard case .table(let tbl) = block, MacMarkdownTable.supports(tbl) else { return nil }
        }
      }
      return split
    }
    func show(
      _ source: String, error: String? = nil, rowID: String? = nil, pieces: [MessageTextPiece],
      style: TranscriptTableTextStyle, width: CGFloat
    ) {
      guard let ctx = style.environment.values, let textStyle = style.style else { return }
      if let error {
        let lbl = mount(&warning) { NativeLabel("", secondary: true) }
        (lbl.stringValue, lbl.font) = (error, ctx.font(.caption1))
      } else {
        detachView(&warning)
      }
      var next: [TranscriptTableTextRun] = []
      for (idx, piece) in pieces.enumerated() {
        let old = idx < runs.count ? runs[idx] : nil
        let run: TranscriptTableTextRun
        switch piece.content {
        case .text(let blocks):
          let doc = MessageTextBlocksView.document(
            source: .init(text: source, piece: piece.id), blocks: blocks, linked: [],
            style: textStyle, links: nil)
          let reused = old.flatMap { $0.document === doc ? $0 : nil }
          run = reused ?? .live(MessageTextViews.shared.checkOut(doc))
          run.setOpenURL { [weak env = style.environment] in env?.openLink($0) }
          run.setCopyFileCitation(ctx.copyFileCitation)
        case .block(let block):
          let grid = old?.view as? TranscriptTableGridView ?? TranscriptTableGridView(style: style)
          grid.sizeChanged = { [weak self] in self?.invalidateIntrinsicContentSize() }
          grid.show(block, rowID: rowID, piece: piece.id, width: width)
          run = .block(grid)
        }
        if old?.view !== run.view {
          old?.release()
          addSubview(run.view)
        }
        next.append(run)
      }
      for run in runs.dropFirst(pieces.count) { run.release() }
      (runs, gaps) = (next, pieces.map(\.gapAbove))
    }
    func fit(width: CGFloat) -> CGFloat {
      var top: CGFloat = 0
      if let warning {
        top =
          warning.stackFrame(0, 0, width, RoutingText.height(warning, width: width))
          + (runs.isEmpty ? 0 : Gap.small)
      }
      for (run, gap) in zip(runs, gaps) {
        let rect = CGRect(
          origin: cgPoint(0, top + gap), size: run.size(for: width, fillsWidth: true))
        run.view.place(in: rect)
        top = rect.maxY
      }
      return ceil(top)
    }
    override func invalidateIntrinsicContentSize() {
      guard sizeChanged != nil, !pendingResize else { return }
      pendingResize = true
      MainRunLoop.onMain { [weak self] in
        self?.pendingResize = false
        self?.sizeChanged?()
      }
    }
    func close() {
      sizeChanged = nil
      for run in runs {
        run.setCopyFileCitation(nil)
        run.setOpenURL(nil)
        run.release()
      }
      (runs, gaps) = ([], [])
    }
  }
#endif
struct TranscriptTurnStatusColumn {
  static let columnWidth: CGFloat = 26
  let (glyphX, glyphWidth, captionX, captionWidth): (CGFloat, CGFloat, CGFloat, CGFloat)
  init(originX: CGFloat, width: CGFloat, glyphWidth: CGFloat, rightToLeft: Bool) {
    let span = max(0, width)
    let col = min(span, Self.columnWidth)
    let gap = min(Gap.small, span - col)
    let gWidth = min(glyphWidth, col)
    (self.glyphWidth, glyphX, captionX, captionWidth) = (
      gWidth, originX + (rightToLeft ? span - gWidth : 0),
      originX + (rightToLeft ? 0 : col + gap), span - col - gap
    )
  }
}
class TranscriptTurnStatusView: TranscriptNativeCellView {
  enum Content: Equatable {
    case working(String)
    case preparing, responding
    var showsElapsedTime: Bool { if case .working = self { true } else { false } }
  }
  let style: TranscriptNativeTextStyle
  private(set) var lineHeight: CGFloat = 0
  private let (indicator, caption, observer) = (
    LoopingLayerHost(), NativeLabel("", secondary: true), TranscriptObservation()
  )
  private var (content, originX, width, serial) = (nil as Content?, CGFloat(0), CGFloat(0), -1)
  init(style: TranscriptNativeTextStyle) {
    self.style = style
    super.init(frame: .zero)
    configureAccessibility(role: .staticText, isElement: false)
    caption.configureAccessibility(isElement: false)
    indicator.configureAccessibility(isElement: false)
  }
  required init?(coder: NSCoder) { nil }
  func showLine(_ next: Content?, originX: CGFloat, width: CGFloat) {
    guard
      next != content || self.originX != originX || self.width != width || serial != style.serial
    else { return }
    let wasVisible = content != nil
    (content, self.originX, self.width, serial) = (next, originX, max(0, width), style.serial)
    guard next != nil else {
      caption.removeFromSuperview()
      indicator.removeFromSuperview()
      lineHeight = 0
      setAccessibleTitle(nil, identifier: nil)
      return
    }
    if !wasVisible { addSubviews([caption, indicator]) }
    refreshAppearance()
  }
  private func refreshAppearance() {
    guard let content else { return }
    let ctx = observer.track(
      when: isAttachedToWindow, { style.environment.values },
      onChange: { [weak self] in if let self, isAttachedToWindow { refreshLineHeight() } })
    if let ctx { configure(content, in: ctx) }
  }
  private func configure(_ content: Content, in ctx: TabCtx) {
    let live = content == .responding
    let (glyph, shape, motion, color) =
      live
      ? (LiveIndicator.size, LiveIndicator.shape, LiveIndicator.motion, Theme.running)
      : (TypingIndicator.size, TypingIndicator.shape, TypingIndicator.motion, ThemeColor.secondary)
    let (title, minH, ident): (String, CGFloat, String?) =
      switch content {
      case .working(let elapsed): (elapsed, Theme.Control.target, WorkingIndicator.identifier)
      case .preparing: (ctx.localized(RespondingLabel.preparingTitle), glyph.height, nil)
      case .responding: (ctx.localized(RespondingLabel.title), glyph.height, nil)
      }
    indicator.configure(
      shape: shape, motion: motion, colors: LoopingColors(color, for: shape, in: ctx),
      isAnimating: ctx.isLiveAnimating)
    setAccessibleTitle(title, identifier: ident)
    let rtl = ctx.isRightToLeft
    let col = TranscriptTurnStatusColumn(
      originX: originX, width: width, glyphWidth: glyph.width, rightToLeft: rtl)
    let (avail, callout, pad) = (
      col.captionWidth, ctx.font(.callout), NativeLabel.transcriptLabelInset
    )
    let weight: NativeFontWeight = ctx.legibilityWeight == .bold ? .semibold : .regular
    caption.font =
      content.showsElapsedTime ? .monospacedDigit(size: callout.pointSize, weight: weight) : callout
    caption.value = title
    caption.align(rtl ? .right : .left)
    let capH = ceil(
      avail > 0 ? caption.height(for: avail + 2 * pad) : caption.contentSizeThatFits().height)
    lineHeight = max(minH, capH)
    indicator.frame = cgRect(
      col.glyphX, floor((lineHeight - glyph.height) / 2), col.glyphWidth, glyph.height)
    (indicator.isHidden, caption.isHidden) = (col.glyphWidth < glyph.width, avail == 0)
    caption.frame = cgRect(
      col.captionX - pad, floor((lineHeight - capH) / 2), avail + 2 * pad, capH)
  }
  private func setAccessibleTitle(_ title: String?, identifier: String?) {
    configureAccessibility(isElement: title != nil)
    setAccessibilityLabelOptional(title)
    identify(identifier)
  }
  private func refreshLineHeight() {
    let prev = lineHeight
    refreshAppearance()
    if lineHeight != prev { lineHeightChanged() }
  }
  func lineHeightChanged() {}
  override func attachmentChanged() { if isAttachedToWindow { refreshLineHeight() } }
}
final class TranscriptRespondingView: TranscriptTurnStatusView {
  var sizeChanged: (() -> Void)?
  var onToggle: (@MainActor () -> Void)?
  private(set) var offeredWidth: CGFloat = 0
  private(set) var accessory: TranscriptTableAccessory?
  func show(width: CGFloat, preparing: Bool) {
    (offeredWidth, accessory) = (width, preparing ? .preparing : .responding)
    showLine(preparing ? .preparing : .responding, originX: 0, width: width)
  }
  override func lineHeightChanged() { sizeChanged?() }
}
final class TranscriptWorkedContent: TranscriptFlippedView {
  enum Step {
    case thought(Row)
    case summary(TranscriptTableRow)
    case tool(TranscriptToolMember)
    #if os(macOS)
      case disclosure(MacActivityDisclosureKind, Row)
      case retry(TranscriptTableRow), marker(TranscriptTableRow)
    #endif
    init?(_ item: TranscriptItem) {
      if case .activity(let row) = item, row.activity?.kind == .reasoning {
        self = .thought(row)
        return
      }
      let row = TranscriptTableRow(
        .segment(.init(segment: .item(item), decorations: [:], duration: nil)))
      #if os(macOS)
        if let act = row.activityRow, let kind = MacActivityDisclosureKind(act),
          kind == .error || kind == .sideQuestion
        {
          self = .disclosure(kind, act)
          return
        }
        if row.retryActivity != nil {
          self = .retry(row)
          return
        }
        if item.isActivityMarker {
          self = .marker(row)
          return
        }
      #endif
      if row.toolGroup != nil {
        self = .summary(row)
      } else if let tool = row.toolMember {
        self = .tool(tool)
      } else {
        return nil
      }
    }
  }
  private let (style, disclosures): (TranscriptNativeTextStyle, TranscriptDisclosures)
  private let rule = NativeRule(.vertical)
  private var (id, version, updating) = (nil as String?, -1, false)
  private var (steps, views) = ([] as [(id: String, step: Step)], [:] as [String: NativeView])
  private(set) var height: CGFloat = 0
  var changed: (() -> Void)?
  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
    (self.style, self.disclosures) = (style, disclosures)
    super.init(frame: .zero)
    addSubview(rule)
  }
  required init?(coder: NSCoder) { nil }
  func show(
    _ items: [TranscriptItem], id: String, version: Int, width: CGFloat, rightToLeft: Bool = false
  ) -> Bool {
    if self.id != id || self.version != version {
      let next = items.compactMap { item in Step(item).map { (item.id, $0) } }
      guard next.count == items.count else { return false }
      (steps, self.id, self.version) = (next, id, version)
    }
    updating = true
    defer { updating = false }
    let pad = min(width, Gap.medium)
    let inner = max(0, width - pad)
    var (top, remaining, ordered): (CGFloat, [String: NativeView], [NativeView]) = (0, views, [])
    for (id, step) in steps {
      let prior = remaining.removeValue(forKey: id)
      let (view, span) = render(
        step, keeping: prior, version: version, width: inner, rtl: rightToLeft)
      if prior !== view {
        prior?.removeFromSuperview()
        addSubview(view)
        views[id] = view
      }
      if !ordered.isEmpty { top += Gap.medium }
      ordered.append(view)
      top = view.stackFrame(rightToLeft ? 0 : pad, top, inner, span)
    }
    for (id, view) in remaining {
      view.removeFromSuperview()
      views.removeValue(forKey: id)
    }
    rule.placeRTL(0, 0, min(1, width), top, in: width, rightToLeft)
    height = top
    setTranscriptAccessibilityOrder(ordered)
    return true
  }
  fileprivate func render(
    _ step: Step, keeping prior: NativeView?, version: Int, width: CGFloat, rtl: Bool
  ) -> (NativeView, CGFloat) {
    switch step {
    #if os(macOS)
      case .disclosure(let kind, let row):
        let view = kind.make(keeping: prior, style: style, disclosures: disclosures)
        view.changed = { [weak self] in self?.childResized() }
        view.show(row, width: width)
        return (view, view.height)
      case .marker(let row):
        let view = prior as? MacActivityMarkerCell ?? .init(style: style, grouped: true)
        view.idealSizeChanged = { [weak self] _ in self?.childResized() }
        view.show(row, version: version, width: width)
        return (view, view.idealHeight)
      case .retry(let row):
        let view = prior as? MacRetryCell ?? .init(style: style, grouped: true)
        view.show(row, version: version, width: width)
        return (view, view.idealHeight)
    #endif
    case .thought(let row):
      let view = prior as? TranscriptReasoningFold ?? .init(style: style, disclosures: disclosures)
      view.changed = { [weak self] in self?.childResized() }
      view.show(row, width: width, rightToLeft: rtl)
      return (view, view.height)
    case .summary(let row):
      let view =
        prior as? TranscriptToolSummaryCell
        ?? .init(style: style, disclosures: disclosures, inWorkedFold: true)
      view.setRowSizeChanged { [weak self] in self?.childResized() }
      view.show(row, version: version, width: width)
      return (view, view.idealHeight)
    case .tool(let member):
      let card = member.card(
        keeping: prior as? any TranscriptGroupCard, style: style, disclosures: disclosures
      ) { [weak self] in self?.childResized() }
      card.show(member, as: .init(id: member.id, version: version, width: width))
      return (card, card.memberHeight)
    }
  }
  private func childResized() { if !updating { changed?() } }
}
extension TranscriptTableEnvironment {
  static func styled(_ ctx: TabCtx, disclosures: TranscriptDisclosures) -> TranscriptNativeTextStyle {
    let env = TranscriptTableEnvironment()
    env.values = ctx
    let style = TranscriptNativeTextStyle(environment: env, disclosures: disclosures)
    _ = style.refresh()
    return style
  }
}
final class TranscriptInlineStep: NativeSlot {
  private let renderer: TranscriptWorkedContent
  private let step: TranscriptWorkedContent.Step
  private let rtl: Bool
  private var renderedWidth: CGFloat?
  init(_ step: TranscriptWorkedContent.Step, in ctx: TabCtx) {
    let disc = ctx.transcriptDisclosures ?? TranscriptDisclosures()
    let styled = TranscriptTableEnvironment.styled(ctx, disclosures: disc)
    (self.step, rtl, renderer) = (
      step, ctx.isRightToLeft, TranscriptWorkedContent(style: styled, disclosures: disc)
    )
    super.init(frame: .zero)
    renderer.changed = { [weak self] in self?.invalidateMeasurement() }
  }
  required init?(coder: NSCoder) { nil }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let wid = limit.width ?? Theme.transcriptWidth
    let (view, span) = renderer.render(step, keeping: content, version: 1, width: wid, rtl: rtl)
    if content !== view { content = view }
    renderedWidth = wid
    return cgSize(wid, span)
  }
  override func arrange(in rect: CGRect) {
    if renderedWidth != rect.width { _ = preferredSize(in: .init(width: rect.width)) }
    super.arrange(in: rect)
  }
}
final class TranscriptWorkingFooterView: TranscriptTurnStatusView, TranscriptNativeRowProtocol {
  var kind: TranscriptTableCellKind? { .native(.footer) }
  private var working: TranscriptTableFooter.Working?
  private let clock = TranscriptSecondClock()
  override init(style: TranscriptNativeTextStyle) {
    super.init(style: style)
    idealHeight = 1
  }
  required init?(coder: NSCoder) { nil }
  func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
    guard case .footer(let ftr) = row.content, ftr.usesNativeWorkingLine else { return }
    (shown, working) = (.init(id: row.id, version: version, width: width), ftr.working)
    if working == nil {
      showLine(nil, originX: 0, width: width)
      idealHeight = TranscriptTableFooterView.bottomPadding(isCLI: ftr.isCLI, hasContent: false)
    } else {
      layoutWorkingLine()
    }
    updateClock()
  }
  private func layoutWorkingLine() {
    guard let working, let shown else { return }
    let col = style.metrics(width: shown.width)
    showLine(
      .working(TurnElapsed.label(since: working.startedAt, now: Date())), originX: col.columnX,
      width: col.columnWidth)
    let hinge = style.environment.values?.hasDeviceHinge ?? false
    idealHeight =
      lineHeight
      + TranscriptTableFooterView.bottomPadding(isCLI: false, hasContent: true, hasHinge: hinge)
  }
  override func lineHeightChanged() { resizeIfHeightChanged { layoutWorkingLine() } }
  private func updateClock() {
    clock.update(running: isAttachedToWindow && working?.startedAt != nil) { [weak self] in
      self?.lineHeightChanged()
    }
  }
  override func attachmentChanged() {
    super.attachmentChanged()
    if isAttachedToWindow { lineHeightChanged() }
    updateClock()
  }
}
