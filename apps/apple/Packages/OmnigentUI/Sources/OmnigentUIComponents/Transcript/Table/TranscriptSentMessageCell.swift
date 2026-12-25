import CoreGraphics
import Foundation
import Observation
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
  private let outline = NativeView(frame: .zero)
  private let disclosures: TranscriptDisclosures
  private let grouped: Bool
  private var entry: ToolEntry?
  private let clock = TranscriptSecondClock()
  private var message: OutboundSessionMessage?
  private var recipientName: String?
  private var canOpen = false
  private var watch = 0
  private var styleSerial = -1
  private(set) var memberExpanded = false
  var memberHeight: CGFloat { idealHeight }
  var kind: TranscriptTableCellKind? { .sentMessage }
  var memberSizeChanged: (() -> Void)?
  var flashFrame: CGRect { outline.frame }
  private let rich = TranscriptHostedContent()
  #if os(macOS)
    private var bodyView: MacSentMessageBody?
  #endif

  init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false)
  {
    (self.style, self.disclosures, self.grouped) = (style, disclosures, grouped)
    super.init(frame: .zero)
    configureAccessibility(role: .group)
    outline.configureAccessibility(isElement: false)
    outline.setInteractionEnabled(false)
    outline.setSurface(
      background: .clear, border: .separator, borderWidth: 1, cornerRadius: Theme.Radius.medium)
    addSubviews([outline, header])
    header.openRecipient = { [weak self] in
      if let self, canOpen, let message {
        style.environment.values?.conversationActions.openSession?(message.recipient)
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
    guard case .outbound(let entry, let message) = member else { return }
    let expanded = disclosures.madeChoice(member.disclosureKey) ?? false
    guard shown != next || memberExpanded != expanded || styleSerial != style.serial else { return }
    let newRecipient = self.message?.recipient != message.recipient
    (self.entry, self.message, shown, styleSerial, memberExpanded) = (
      entry, message, next, style.serial, expanded
    )
    if newRecipient { observeDestination(redraw: false) }
    identify("outbound-session-message-\(entry.id)")
    outline.setSurface(
      background: .clear, border: .separator, borderWidth: 1, cornerRadius: Theme.Radius.medium)
    render()
    updateClock()
    if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
  }
  private func observeDestination(redraw: Bool) {
    guard let message else { return }
    watch += 1
    let current = watch
    let destination = withObservationTracking {
      let actions = style.environment.values?.conversationActions
      let name = SessionOrigin.name(actions?.sessionTitle?(message.recipient))
      return (name, name != nil && actions?.openSession != nil)
    } onChange: { [weak self] in
      MainRunLoop.onMain { if let self, self.watch == current { self.observeDestination(redraw: true) } }
    }
    let changed = recipientName != destination.0 || canOpen != destination.1
    (recipientName, canOpen) = destination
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
    if let message {
      header.show(
        message, name: recipientName, canOpen: canOpen, expanded: memberExpanded, style: style)
    }
  }
  private func render() {
    guard let shown, let entry, let message else { return }
    updateHeader()
    updateDuration()
    outline.isHidden = message.status != .sent
    if memberExpanded {
      let width = max(
        0,
        style.toolCardMetrics(width: shown.width, grouped: grouped).columnWidth - 2
          * horizontalInset)
      showExpandedDetails(
        TranscriptSentDetails(
          id: entry.id, message: message, width: width, environment: style.environment))
    } else {
      closeExpandedDetails()
    }
    place()
  }
  private var horizontalInset: CGFloat { message?.status == .sent ? Theme.Spacing.medium : 0 }
  private func updateDuration() {
    header.setDuration(
      entry.flatMap { message?.showsDuration(for: $0) == true ? $0.executionTime(at: Date()) : nil }
    )
  }
  override func attachmentChanged() { updateClock() }
  private func updateClock() {
    let running =
      isAttachedToWindow && entry?.isRunning == true && entry?.result?.createdAt == nil
      && (entry?.call?.createdAt?.timeIntervalSince1970 ?? 0) > 0
      && entry.map { message?.showsDuration(for: $0) == true } == true
    clock.update(running: running) { [weak self] in
      self?.updateDuration()
      self?.resized()
    }
  }
  fileprivate func showHostedDetails(_ root: TranscriptSentDetails) {
    rich.show(root, in: self) { [weak self] in self?.resized() }
  }
  fileprivate func placeHostedDetails(at origin: CGPoint, width: CGFloat) -> CGFloat {
    rich.place(at: origin, width: width)
    return rich.height
  }
  private func place() {
    guard let shown else { return }
    let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
    let inset = min(horizontalInset, metrics.columnWidth / 2)
    let vertical = message?.status == .sent ? Theme.Spacing.small : Theme.Spacing.tiny
    let width = max(0, metrics.columnWidth - 2 * inset)
    header.frame = CGRect(
      x: metrics.columnX + inset, y: vertical, width: width, height: header.fit(width: width))
    var bottom = header.frame.maxY
    if memberExpanded {
      let origin = CGPoint(x: header.frame.minX, y: bottom + Theme.Spacing.small)
      bottom = origin.y + placeExpandedDetails(at: origin, width: width)
    }
    let height = ceil(bottom + vertical)
    outline.frame = CGRect(x: metrics.columnX, y: 0, width: metrics.columnWidth, height: height)
    idealHeight = height + (grouped ? 0 : Theme.Spacing.row)
  }
  private func resized() {
    let previous = idealHeight
    place()
    if idealHeight != previous { notifySize() }
  }
  private func notifySize() {
    memberSizeChanged?()
    notifyRowSizeChanged()
  }
}

private struct TranscriptSentDetails: TranscriptTablePieceContent {
  let id: String
  let message: OutboundSessionMessage
  let width: CGFloat
  let environment: TranscriptTableEnvironment
  func makeView(reusing previous: NativeView?) -> NativeView {
    let context = environment.values ?? NativeViewContext()
    let stack = NativeStack(spacing: Theme.Spacing.small)
    if let error = message.error {
      stack.append(contentLabel(error, font: context.font(.caption1), color: .secondaryText))
    }
    stack.append(MarkdownView(message.body).makeView(in: context))
    return stack
  }
}

final class TranscriptSentHeader: TranscriptFlippedView {
  private(set) var duration: NativeLabel?
  private let verb = NativeLabel("", secondary: true, lines: 1)
  private let preview = NativeLabel("", secondary: true, lines: 1)
  private let icon = NativeIcon(tintColor: .secondaryLabel)
  private let chevron = NativeIcon(tintColor: .secondaryLabel)
  let recipient = TranscriptSentHeader.makeRecipientButton()
  let toggle = TranscriptSentHeader.makeToggleButton()
  var openRecipient: (() -> Void)?
  var toggleBody: (() -> Void)?
  private var rtl = false
  private var status: OutboundSessionMessage.Status = .sent
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([icon, verb, recipient, preview, chevron, toggle])
    configureAccessibility(id: "message-destination", role: .group)
    verb.configureAccessibility(isElement: false)
    preview.configureAccessibility(isElement: false)
    recipient.setPrimaryAction(target: self, action: #selector(open))
    toggle.setPrimaryAction(target: self, action: #selector(disclose))
    setAccessibleElements([recipient, toggle])
  }
  required init?(coder: NSCoder) { nil }
  @objc private func open() { openRecipient?() }
  @objc private func disclose() { toggleBody?() }
  func show(
    _ message: OutboundSessionMessage, name: String?, canOpen: Bool, expanded: Bool,
    style: TranscriptNativeTextStyle
  ) {
    let title = name.map { "@\($0)" } ?? String(localized: "another session")
    status = message.status
    let detail = message.detail(expanded: expanded) ?? ""
    let values = style.environment.values ?? NativeViewContext()
    rtl = values.layoutDirection == .rightToLeft
    let font = values.font(.caption1)
    (verb.maximumNumberOfLines, preview.maximumNumberOfLines, verb.font, preview.font) = (
      status == .sent ? 1 : 0, status == .unconfirmed ? 0 : 1, font, font
    )
    duration?.font = .monospacedDigit(size: font.pointSize)
    (verb.value, preview.value) = (message.status.verb, detail)
    icon.show(symbol: message.status.symbol, tintColor: .secondaryLabel)
    chevron.show(
      symbol: expanded ? "chevron.up" : (rtl ? "chevron.left" : "chevron.right"),
      tintColor: .secondaryLabel)
    recipient.configureAccessibility(
      label: "\(message.status.verb) \(title)", role: canOpen ? .button : .staticText)
    recipient.identify(canOpen ? "message-destination-open-\(message.recipient)" : nil)
    toggle.configureAccessibility(
      label: expanded ? String(localized: "Hide message") : String(localized: "Show message"),
      value: detail)
    configureRecipient(
      title: title, font: font, link: Theme.link.resolve(in: values), canOpen: canOpen, name: name)
  }
  func setDuration(_ text: String?) {
    guard let text else {
      detachView(&duration)
      return
    }
    let label = duration ?? NativeLabel("", secondary: true, lines: 1)
    if duration == nil {
      label.font = .monospacedDigit(
        size: preview.font?.pointSize ?? NativeFont.preferredFont(forTextStyle: .caption1).pointSize
      )
      label.configureAccessibility(isElement: false)
      insert(label, below: toggle)
      duration = label
    }
    label.value = text
  }
  func fit(width: CGFloat) -> CGFloat {
    let gap = Theme.Spacing.tiny
    let height = ceil(
      max(
        verb.intrinsicContentSize.height, recipient.intrinsicContentSize.height, Theme.Control.icon)
    )
    let (iconWidth, arrowWidth) = (ceil(height * 0.7), ceil(height * 0.65))
    let verbWidth = verb.value.isEmpty ? 0 : verb.lineWidth
    let nameWidth = ceil(recipient.intrinsicContentSize.width)
    let previewWidth = preview.value.isEmpty ? 0 : preview.lineWidth
    let timeWidth = duration.map { ceil($0.intrinsicContentSize.width) + gap } ?? 0
    let actionsWidth = previewWidth + (previewWidth > 0 ? gap : 0) + timeWidth + arrowWidth
    let stacked =
      status != .sent
      && iconWidth + verbWidth + nameWidth + 2 * gap + Theme.Spacing.small + actionsWidth > width
    var (edge, top, lineHeight): (CGFloat, CGFloat, CGFloat) = (0, 0, height)
    func place(_ view: NativeView, _ proposed: CGFloat, gap nextGap: CGFloat = 0) {
      let length = min(max(0, proposed), max(0, width - edge))
      view.frame = CGRect(
        x: rtl ? width - edge - length : edge, y: top, width: length, height: lineHeight)
      edge = min(width, edge + length + nextGap)
    }
    func nextLine() {
      top += lineHeight + gap
      (edge, lineHeight) = (0, height)
    }
    if stacked { lineHeight = max(height, verb.height(for: width - iconWidth - gap)) }
    place(icon, iconWidth, gap: gap)
    place(verb, verbWidth, gap: gap)
    if stacked { nextLine() }
    let available = max(0, width - edge - Theme.Spacing.small - arrowWidth - gap)
    let nameRoom = stacked ? width : max(available / 2, available - previewWidth - timeWidth)
    place(recipient, min(nameWidth, nameRoom), gap: Theme.Spacing.small)
    if stacked { nextLine() }
    let start = edge
    let noteRoom = max(0, width - edge - arrowWidth - timeWidth - gap)
    if stacked && status == .unconfirmed { lineHeight = max(height, preview.height(for: noteRoom)) }
    place(preview, min(previewWidth, noteRoom), gap: previewWidth > 0 ? gap : 0)
    if let duration { place(duration, timeWidth - gap, gap: gap) }
    place(chevron, arrowWidth)
    toggle.frame = CGRect(
      x: rtl ? width - edge : start, y: top, width: edge - start, height: lineHeight)
    return top + lineHeight
  }
}

#if os(macOS)
  extension TranscriptSentMessageCell {
    fileprivate func closeExpandedDetails() {
      clearBody()
      rich.close()
    }
    fileprivate func placeExpandedDetails(at origin: CGPoint, width: CGFloat) -> CGFloat {
      guard let bodyView else { return placeHostedDetails(at: origin, width: width) }
      let height = bodyView.fit(width: width)
      bodyView.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
      return height
    }
    fileprivate func clearBody() {
      bodyView?.close()
      detachView(&bodyView)
    }
    fileprivate func showExpandedDetails(_ root: TranscriptSentDetails) {
      if let split = MacSentMessageBody.split(for: root.message.body, style: style) {
        rich.close()
        let body = mount(&bodyView) {
          let body = MacSentMessageBody(frame: .zero)
          body.sizeChanged = { [weak self] in self?.resized() }
          return body
        }
        body.show(
          root.message.body, error: root.message.error, rowID: root.id, pieces: split.pieces,
          style: style, width: root.width)
      } else {
        clearBody()
        showHostedDetails(root)
      }
    }
  }

  extension TranscriptSentHeader {
    fileprivate static func makeRecipientButton() -> NSButton { makeBorderlessButton() }
    fileprivate static func makeToggleButton() -> NSButton { makeBorderlessButton() }
    private static func makeBorderlessButton() -> NSButton {
      let button = NSButton()
      button.isBordered = false
      button.setLineBreakMode(.byTruncatingTail)
      return button
    }
    fileprivate func configureRecipient(
      title: String, font: NSFont, link: NSColor, canOpen: Bool, name: String?
    ) {
      recipient.attributedTitle = NSAttributedString(
        string: title,
        attributes: [.font: font, .foregroundColor: canOpen ? link : NSColor.secondaryLabelColor])
      recipient.isEnabled = canOpen
      recipient.setToolTip(canOpen ? name.map { "Open \($0)" } : nil)
    }
  }

  extension TranscriptRespondingView: TranscriptTableAccessorySurface {
    var idealSize: CGSize { CGSize(width: offeredWidth, height: lineHeight) }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      show(width: width, preparing: accessory == .preparing)
    }
  }

  final class MacSentMessageBody: TranscriptFlippedView {
    private var warning: NSTextField?
    private var runs: [TranscriptTableTextRun] = []
    private var gaps: [CGFloat] = []
    private var pendingResize = false
    var sizeChanged: (() -> Void)?
    static func split(for source: String, style: TranscriptTableTextStyle) -> MessageTextSplit? {
      guard style.isEnabled, style.usesNativeTableGrid, let values = style.environment.values,
        values.markdownOutputRendering == .rich
      else { return nil }
      let split = MessageTextSplits.shared.split(source, ramp: style.ramp)
      guard values.workspaceFileLinks == nil || split.cited.isEmpty else { return nil }
      for piece in split.pieces {
        guard piece.inlineMath.isEmpty else { return nil }
        if case .block(let block) = piece.content {
          guard case .table(let table) = block, MacMarkdownTable.supports(table) else { return nil }
        }
      }
      return split
    }
    func show(
      _ source: String, error: String? = nil, rowID: String? = nil, pieces: [MessageTextPiece],
      style: TranscriptTableTextStyle, width: CGFloat
    ) {
      guard let values = style.environment.values, let textStyle = style.style else { return }
      if let error {
        let label = mount(&warning) { NativeLabel("", secondary: true) }
        (label.stringValue, label.font) = (error, values.font(.caption1))
      } else {
        detachView(&warning)
      }
      var next: [TranscriptTableTextRun] = []
      for (index, piece) in pieces.enumerated() {
        let old = index < runs.count ? runs[index] : nil
        let run: TranscriptTableTextRun
        switch piece.content {
        case .text(let blocks):
          let document = MessageTextBlocksView.document(
            source: .init(text: source, piece: piece.id), blocks: blocks, linked: [],
            style: textStyle, links: nil)
          if let old, old.document === document {
            run = old
          } else {
            run = .live(MessageTextViews.shared.checkOut(document))
          }
          run.setOpenURL { [weak environment = style.environment] in environment?.openLink($0) }
          run.setCopyFileCitation(values.copyFileCitation)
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
        let height = RoutingText.height(warning, width: width)
        warning.frame = CGRect(x: 0, y: 0, width: width, height: height)
        top = height + (runs.isEmpty ? 0 : Theme.Spacing.small)
      }
      for (run, gap) in zip(runs, gaps) {
        top += gap
        let frame = CGRect(
          origin: CGPoint(x: 0, y: top), size: run.size(for: width, fillsWidth: true))
        if run.view.frame != frame { run.view.frame = frame }
        top = frame.maxY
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
#else
  extension TranscriptSentMessageCell {
    fileprivate func showExpandedDetails(_ root: TranscriptSentDetails) { showHostedDetails(root) }
    fileprivate func closeExpandedDetails() { rich.close() }
    fileprivate func placeExpandedDetails(at origin: CGPoint, width: CGFloat) -> CGFloat {
      placeHostedDetails(at: origin, width: width)
    }
  }

  extension TranscriptSentHeader {
    fileprivate static func makeRecipientButton() -> UIButton {
      let button = UIButton(type: .system)
      button.setLineBreakMode(.byTruncatingTail)
      return button
    }
    fileprivate static func makeToggleButton() -> UIButton { UIButton(type: .custom) }
    fileprivate func configureRecipient(
      title: String, font: UIFont, link: UIColor, canOpen: Bool, name _: String?
    ) {
      recipient.titleLabel?.font = font
      recipient.setTitle(title, for: .normal)
      recipient.setTitleColor(canOpen ? link : .secondaryLabel, for: .normal)
      recipient.isUserInteractionEnabled = canOpen
    }
  }
#endif

struct TranscriptTurnStatusColumn {
  static let columnWidth: CGFloat = 26
  let glyphX: CGFloat
  let glyphWidth: CGFloat
  let captionX: CGFloat
  let captionWidth: CGFloat
  init(originX: CGFloat, width: CGFloat, glyphWidth: CGFloat, rightToLeft: Bool) {
    let width = max(0, width)
    let column = min(width, Self.columnWidth)
    let gap = min(Theme.Spacing.small, width - column)
    self.glyphWidth = min(glyphWidth, column)
    glyphX = originX + (rightToLeft ? width - self.glyphWidth : 0)
    captionX = originX + (rightToLeft ? 0 : column + gap)
    captionWidth = width - column - gap
  }
}

class TranscriptTurnStatusView: TranscriptNativeCellView {
  enum Content: Equatable {
    case working(String)
    case preparing
    case responding
    var showsElapsedTime: Bool { if case .working = self { true } else { false } }
  }
  let style: TranscriptNativeTextStyle
  private(set) var lineHeight: CGFloat = 0
  private let indicator = LoopingLayerHost()
  private let caption = NativeLabel("", secondary: true)
  private var content: Content?
  private var originX: CGFloat = 0
  private var width: CGFloat = 0
  private var serial = -1
  private var observing = false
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
    let values: NativeViewContext?
    if isAttachedToWindow && !observing {
      observing = true
      values = withObservationTracking {
        style.environment.values
      } onChange: { [weak self] in
        Task { @MainActor in
          guard let self else { return }
          self.observing = false
          if self.isAttachedToWindow { self.refreshLineHeight() }
        }
      }
    } else {
      values = style.environment.values
    }
    if let values { configure(content, in: values) }
  }
  private func configure(_ content: Content, in values: NativeViewContext) {
    let (title, glyph, shape, motion, color, minimumHeight, identifier):
      (String, CGSize, LoopingShape, LoopingMotion, ThemeColor, CGFloat, String?) =
        switch content {
        case .working(let elapsed):
          (
            elapsed, TypingIndicator.size, TypingIndicator.shape, TypingIndicator.motion,
            .secondary, Theme.Control.target, WorkingIndicator.identifier
          )
        case .preparing, .responding:
          {
            let preparing = content == .preparing
            var resource = preparing ? RespondingLabel.preparingTitle : RespondingLabel.title
            resource.locale = values.locale
            let size = preparing ? TypingIndicator.size : LiveIndicator.size
            return (
              String(localized: resource), size,
              preparing ? TypingIndicator.shape : LiveIndicator.shape,
              preparing ? TypingIndicator.motion : LiveIndicator.motion,
              preparing ? .secondary : Theme.running, size.height, nil
            )
          }()
        }
    indicator.configure(
      shape: shape, motion: motion, colors: LoopingColors(color, for: shape, in: values),
      isAnimating: !values.accessibilityReduceMotion && values.appearsActive
        && values.windowIsActive)
    setAccessibleTitle(title, identifier: identifier)
    layoutLine(
      title: title, glyph: glyph, minimumHeight: minimumHeight, content: content, in: values)
  }
  private func layoutLine(
    title: String, glyph: CGSize, minimumHeight: CGFloat, content: Content,
    in values: NativeViewContext
  ) {
    let rtl = values.layoutDirection == .rightToLeft
    let column = TranscriptTurnStatusColumn(
      originX: originX, width: width, glyphWidth: glyph.width, rightToLeft: rtl)
    let available = column.captionWidth
    let callout = values.font(.callout)
    let weight: NativeFontWeight = values.legibilityWeight == .bold ? .semibold : .regular
    caption.font =
      content.showsElapsedTime ? .monospacedDigit(size: callout.pointSize, weight: weight) : callout
    caption.value = title
    caption.align(rtl ? .right : .left)
    let inset = NativeLabel.transcriptLabelInset
    let captionHeight = ceil(
      available > 0
        ? caption.height(for: available + 2 * inset) : caption.contentSizeThatFits().height)
    lineHeight = max(minimumHeight, captionHeight)
    indicator.frame = CGRect(
      x: column.glyphX, y: floor((lineHeight - glyph.height) / 2), width: column.glyphWidth,
      height: glyph.height)
    (indicator.isHidden, caption.isHidden) = (column.glyphWidth < glyph.width, available == 0)
    caption.frame = CGRect(
      x: column.captionX - inset, y: floor((lineHeight - captionHeight) / 2),
      width: available + 2 * inset, height: captionHeight)
  }
  private func setAccessibleTitle(_ title: String?, identifier: String?) {
    configureAccessibility(isElement: title != nil)
    setAccessibilityLabelOptional(title)
    identify(identifier)
  }
  private func refreshLineHeight() {
    let previous = lineHeight
    refreshAppearance()
    if lineHeight != previous { lineHeightChanged() }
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
      case retry(TranscriptTableRow)
      case marker(TranscriptTableRow)
    #endif
    init?(_ item: TranscriptItem) {
      if case .activity(let row) = item, row.activity?.kind == .reasoning {
        self = .thought(row)
        return
      }
      let row = TranscriptTableRow(
        .segment(.init(segment: .item(item), decorations: [:], duration: nil)))
      #if os(macOS)
        if let activity = row.activityRow, let kind = MacActivityDisclosureKind(activity) {
          self = .disclosure(kind, activity)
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
  private let style: TranscriptNativeTextStyle
  private let disclosures: TranscriptDisclosures
  private let rule = NativeRule(.vertical)
  private var id: String?
  private var version = -1
  private var steps: [(id: String, step: Step)] = []
  private var views: [String: NativeView] = [:]
  private var updating = false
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
    let inset = min(width, Theme.Spacing.medium)
    let contentWidth = max(0, width - inset)
    var top: CGFloat = 0
    var remaining = views
    var ordered: [NativeView] = []
    for (id, step) in steps {
      let prior = remaining.removeValue(forKey: id)
      let (view, height) = render(
        step, keeping: prior, version: version, width: contentWidth, rightToLeft: rightToLeft)
      if prior !== view {
        prior?.removeFromSuperview()
        addSubview(view)
        views[id] = view
      }
      if !ordered.isEmpty { top += Theme.Spacing.medium }
      ordered.append(view)
      view.frame = CGRect(x: rightToLeft ? 0 : inset, y: top, width: contentWidth, height: height)
      top += height
    }
    for (id, view) in remaining {
      view.removeFromSuperview()
      views.removeValue(forKey: id)
    }
    let line = min(1, width)
    rule.frame = CGRect(x: rightToLeft ? width - line : 0, y: 0, width: line, height: top)
    height = top
    setTranscriptAccessibilityOrder(ordered)
    return true
  }
  fileprivate func render(
    _ step: Step, keeping prior: NativeView?, version: Int, width: CGFloat, rightToLeft: Bool
  ) -> (NativeView, CGFloat) {
    switch step { #if os(macOS)
      case .disclosure(let kind, let row):
        let view = kind.make(keeping: prior, style: style, disclosures: disclosures)
        view.changed = { [weak self] in self?.childResized() }
        view.show(row, width: width)
        return (view, view.height)
      case .marker(let row):
        let view =
          prior as? MacActivityMarkerCell ?? MacActivityMarkerCell(style: style, grouped: true)
        view.idealSizeChanged = { [weak self] _ in self?.childResized() }
        view.show(row, version: version, width: width)
        return (view, view.idealHeight)
      case .retry(let row):
        let view = prior as? MacRetryCell ?? MacRetryCell(style: style, grouped: true)
        view.show(row, version: version, width: width)
        return (view, view.idealHeight)
    #endif
    case .thought(let row):
      let view =
        prior as? TranscriptReasoningFold
        ?? TranscriptReasoningFold(style: style, disclosures: disclosures, showsLeadingRule: false)
      view.changed = { [weak self] in self?.childResized() }
      view.show(row, width: width, rightToLeft: rightToLeft)
      return (view, view.height)
    case .summary(let row):
      let view =
        prior as? TranscriptToolSummaryCell
        ?? TranscriptToolSummaryCell(style: style, disclosures: disclosures, inWorkedFold: true)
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
  static func styled(_ context: NativeViewContext, disclosures: TranscriptDisclosures)
    -> TranscriptNativeTextStyle
  {
    let environment = TranscriptTableEnvironment()
    environment.values = context
    let style = TranscriptNativeTextStyle(environment: environment, disclosures: disclosures)
    _ = style.refresh()
    return style
  }
}

final class TranscriptInlineStep: NativeSlot {
  private let renderer: TranscriptWorkedContent
  private let step: TranscriptWorkedContent.Step
  private let rtl: Bool
  private var renderedWidth: CGFloat?
  init(_ step: TranscriptWorkedContent.Step, in context: NativeViewContext) {
    self.step = step
    let disclosures = context.transcriptDisclosures ?? TranscriptDisclosures()
    renderer = TranscriptWorkedContent(
      style: TranscriptTableEnvironment.styled(context, disclosures: disclosures),
      disclosures: disclosures)
    rtl = context.isRightToLeft
    super.init(frame: .zero)
    renderer.changed = { [weak self] in self?.invalidateMeasurement() }
  }
  required init?(coder: NSCoder) { nil }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? Theme.transcriptWidth
    let (view, height) = renderer.render(
      step, keeping: content, version: 1, width: width, rightToLeft: rtl)
    if content !== view { content = view }
    renderedWidth = width
    return CGSize(width: width, height: height)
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
    guard case .footer(let footer) = row.content, footer.usesNativeWorkingLine else { return }
    (shown, working) = (.init(id: row.id, version: version, width: width), footer.working)
    if working == nil {
      showLine(nil, originX: 0, width: width)
      idealHeight = TranscriptTableFooterView.bottomPadding(isCLI: footer.isCLI, hasContent: false)
    } else {
      layoutWorkingLine()
    }
    updateClock()
  }
  private func layoutWorkingLine() {
    guard let working, let shown else { return }
    let column = style.metrics(width: shown.width)
    showLine(
      .working(TurnElapsed.label(since: working.startedAt, now: Date())), originX: column.columnX,
      width: column.columnWidth)
    idealHeight =
      lineHeight
      + TranscriptTableFooterView.bottomPadding(
        isCLI: false, hasContent: true, hasHinge: style.environment.values?.hasDeviceHinge ?? false)
  }
  override func lineHeightChanged() {
    let previous = idealHeight
    layoutWorkingLine()
    if idealHeight != previous { notifyRowSizeChanged() }
  }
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
