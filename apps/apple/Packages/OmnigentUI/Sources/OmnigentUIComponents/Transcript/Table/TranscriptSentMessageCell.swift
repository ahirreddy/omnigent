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

/// Cross-session delivery row in the transcript or nested inside an expanded tool group.
final class TranscriptSentMessageCell: TranscriptNativeCellView, TranscriptGroupCard,
  TranscriptFlashRow
{
  let style: TranscriptNativeTextStyle
  let header = TranscriptSentHeader(frame: .zero)
  private let outline = NativeView(frame: .zero)
  private let disclosures: TranscriptDisclosures
  private let grouped: Bool
  private var entry: ToolEntry?
  private var clock: Task<Void, Never>?
  private var message: OutboundSessionMessage?
  private var recipientName: String?
  private var canOpen = false
  private var watch = 0
  private var styleSerial = -1
  private(set) var shown: TranscriptTableShown?
  private(set) var memberExpanded = false
  var memberHeight: CGFloat { idealHeight }
  var kind: TranscriptTableCellKind? { .sentMessage }
  var memberSizeChanged: (() -> Void)?
  var flashView: NativeView?
  var flashingRowID: String?
  var flashFading: Task<Void, Never>?
  var flashFrame: CGRect { outline.frame }
  #if os(macOS)
    private var rich: TranscriptTablePieceView<TranscriptSentDetails>?
    private var bodyView: MacSentMessageBody?
  #else
    private let rich = TranscriptCollectionHostedContent()
  #endif

  init(
    style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false
  ) {
    self.style = style
    self.disclosures = disclosures
    self.grouped = grouped
    super.init(frame: .zero)
    configureAccessibility(role: .group)
    outline.configureAccessibility(isElement: false)
    outline.setUserInteractionEnabled(false)
    outline.setSurface(
      background: .clear, border: .separator, borderWidth: 1, cornerRadius: Theme.Radius.medium)
    addSubview(outline)
    addSubview(header)
    header.openRecipient = { [weak self] in
      guard let self, canOpen, let message else { return }
      style.environment.values?.conversationActions.openSession?(message.recipient)
    }
    header.toggleBody = { [weak self] in self?.toggle() }
  }

  @available(*, unavailable)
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
    self.entry = entry
    self.message = message
    shown = next
    styleSerial = style.serial
    memberExpanded = expanded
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
      MainRunLoop.perform {
        MainActor.assumeIsolated {
          guard let self, self.watch == current else { return }
          self.observeDestination(redraw: true)
        }
      }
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
    guard let message else { return }
    header.show(
      message, name: recipientName, canOpen: canOpen, expanded: memberExpanded, style: style)
  }

  private func render() {
    guard let shown, let entry, let message else { return }
    updateHeader()
    updateDuration()
    outline.isHidden = message.status != .sent
    if memberExpanded {
      let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
      let width = max(0, metrics.columnWidth - 2 * horizontalInset)
      let root = TranscriptSentDetails(
        id: entry.id, message: message, width: width, environment: style.environment)
      showExpandedDetails(root)
    } else {
      closeExpandedDetails()
    }
    place()
  }

  private var horizontalInset: CGFloat { message?.status == .sent ? Theme.Spacing.medium : 0 }

  private func updateDuration() {
    let duration = entry.flatMap { entry in
      message?.showsDuration(for: entry) == true ? entry.executionTime(at: Date()) : nil
    }
    header.setDuration(duration)
  }

  override func attachmentChanged() { updateClock() }

  private func updateClock() {
    guard isAttachedToWindow, let entry, entry.isRunning, entry.result?.createdAt == nil,
      let start = entry.call?.createdAt, start.timeIntervalSince1970 > 0,
      message?.showsDuration(for: entry) == true
    else {
      clock?.cancel()
      clock = nil
      return
    }
    guard clock == nil else { return }
    clock = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self else { return }
        updateDuration()
        resized()
      }
    }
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

#if os(macOS)
  extension TranscriptSentMessageCell {
    fileprivate func closeExpandedDetails() {
      clearBody()
      rich?.sizeChanged = nil
      rich?.removeFromSuperview()
      rich = nil
    }

    fileprivate func placeExpandedDetails(at origin: CGPoint, width: CGFloat) -> CGFloat {
      let height = bodyView?.fit(width: width) ?? rich?.idealHeight ?? 0
      let details: NSView? = bodyView ?? (rich as NSView?)
      details?.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
      return height
    }

    fileprivate func clearBody() {
      bodyView?.close()
      bodyView?.removeFromSuperview()
      bodyView = nil
    }

    fileprivate func showExpandedDetails(_ root: TranscriptSentDetails) {
      if let split = MacSentMessageBody.split(for: root.message.body, style: style) {
        rich?.sizeChanged = nil
        rich?.removeFromSuperview()
        rich = nil
        let body = bodyView ?? MacSentMessageBody(frame: .zero)
        if bodyView == nil {
          bodyView = body
          body.sizeChanged = { [weak self] in self?.resized() }
          addSubview(body)
        }
        body.show(
          root.message.body, error: root.message.error, rowID: root.id, pieces: split.pieces,
          style: style, width: root.width)
      } else {
        clearBody()
        let host = rich ?? TranscriptTablePieceView(rootView: root)
        if rich == nil {
          rich = host
          host.sizeChanged = { [weak self] in self?.resized() }
          addSubview(host)
        }
        host.present(root)
      }
    }
  }

  extension TranscriptSentHeader {
    fileprivate static func makeRecipientButton() -> NSButton {
      let button = NSButton()
      button.isBordered = false
      button.cell?.lineBreakMode = .byTruncatingTail
      return button
    }

    fileprivate static func makeToggleButton() -> NSButton {
      let button = NSButton()
      button.isBordered = false
      button.cell?.lineBreakMode = .byTruncatingTail
      return button
    }

    fileprivate func configureHeaderAccessibility() {}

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
#else
  extension TranscriptSentMessageCell {
    fileprivate func showExpandedDetails(_ root: TranscriptSentDetails) {
      rich.show(root, in: self) { [weak self] in self?.resized() }
    }

    fileprivate func closeExpandedDetails() { rich.close() }

    fileprivate func placeExpandedDetails(at origin: CGPoint, width: CGFloat) -> CGFloat {
      rich.place(at: origin, width: width)
      return rich.height
    }
  }

  extension TranscriptSentHeader {
    fileprivate static func makeRecipientButton() -> UIButton {
      let button = UIButton(type: .system)
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      return button
    }

    fileprivate static func makeToggleButton() -> UIButton { UIButton(type: .custom) }

    fileprivate func configureHeaderAccessibility() { accessibilityElements = [recipient, toggle] }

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

// MARK: - TranscriptSentHeader

/// Delivery destination link and independent message disclosure header.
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
    for view in [icon, verb, recipient, preview, chevron, toggle] as [NativeView] {
      addSubview(view)
    }
    configureAccessibility(id: "message-destination", role: .group)
    for label in [verb, preview] { label.configureAccessibility(isElement: false) }
    recipient.setPrimaryAction(target: self, action: #selector(open))
    toggle.setPrimaryAction(target: self, action: #selector(disclose))
    configureHeaderAccessibility()
  }

  @available(*, unavailable)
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
    let action = expanded ? String(localized: "Hide message") : String(localized: "Show message")
    let values = style.environment.values ?? NativeViewContext()
    rtl = values.layoutDirection == .rightToLeft
    let link = Theme.link.resolve(in: values)
    let arrow = expanded ? "chevron.up" : (rtl ? "chevron.left" : "chevron.right")
    let font = configureCaptions(in: values)
    let recipientID = canOpen ? "message-destination-open-\(message.recipient)" : nil
    verb.value = message.status.verb
    preview.value = detail
    icon.show(symbol: message.status.symbol, tintColor: .secondaryLabel)
    chevron.show(symbol: arrow, tintColor: .secondaryLabel)
    recipient.configureAccessibility(
      label: "\(message.status.verb) \(title)", role: canOpen ? .button : .staticText)
    recipient.identify(recipientID)
    toggle.configureAccessibility(label: action, value: detail)
    configureRecipient(title: title, font: font, link: link, canOpen: canOpen, name: name)
  }

  private func configureCaptions(in values: NativeViewContext) -> NativeFont {
    let font = values.font(.caption1)
    verb.maximumNumberOfLines = status == .sent ? 1 : 0
    preview.maximumNumberOfLines = status == .unconfirmed ? 0 : 1
    verb.font = font
    preview.font = font
    duration?.font = .monospacedDigit(size: font.pointSize)
    return font
  }

  func setDuration(_ text: String?) {
    guard let text else {
      duration?.removeFromSuperview()
      duration = nil
      return
    }
    let label = duration ?? NativeLabel("", secondary: true, lines: 1)
    if duration == nil {
      let size = preview.font?.pointSize ?? NativeFont.preferredFont(forTextStyle: .caption1).pointSize
      label.font = .monospacedDigit(size: size)
      label.configureAccessibility(isElement: false)
      insertSubview(label, below: toggle)
      duration = label
    }
    label.value = text
  }

  func fit(width: CGFloat) -> CGFloat {
    let gap = Theme.Spacing.tiny
    let height = ceil(
      max(
        verb.intrinsicContentSize.height, recipient.intrinsicContentSize.height,
        Theme.Control.icon))
    let iconWidth = ceil(height * 0.7)
    let arrowWidth = ceil(height * 0.65)
    let verbWidth = verb.value.isEmpty ? 0 : verb.lineWidth
    let nameWidth = ceil(recipient.intrinsicContentSize.width)
    let previewWidth = preview.value.isEmpty ? 0 : preview.lineWidth
    let timeWidth = duration.map { ceil($0.intrinsicContentSize.width) + gap } ?? 0
    let actionsWidth = previewWidth + (previewWidth > 0 ? gap : 0) + timeWidth + arrowWidth
    let originWidth = iconWidth + verbWidth + nameWidth + 2 * gap
    let stacked = status != .sent && originWidth + Theme.Spacing.small + actionsWidth > width
    var edge: CGFloat = 0
    var top: CGFloat = 0
    var lineHeight = height
    func place(_ view: NativeView, _ proposed: CGFloat, gap nextGap: CGFloat = 0) {
      let length = min(max(0, proposed), max(0, width - edge))
      view.frame = CGRect(
        x: rtl ? width - edge - length : edge, y: top, width: length, height: lineHeight)
      edge = min(width, edge + length + nextGap)
    }
    func nextLine() {
      top += lineHeight + gap
      edge = 0
      lineHeight = height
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

// MARK: - MacSentMessageBody

#if os(macOS)
  /// Selectable Markdown inside a message to another session or a side question.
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
        let label = warning ?? NativeLabel("", secondary: true)
        if warning == nil {
          warning = label
          addSubview(label)
        }
        label.stringValue = error
        label.font = values.font(.caption1)
      } else {
        warning?.removeFromSuperview()
        warning = nil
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
          run.setOpenURL { [weak environment = style.environment] url in
            guard let values = environment?.values else { return }
            TranscriptTableTextCell.openURL(in: values)(url)
          }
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
      runs = next
      gaps = pieces.map(\.gapAbove)
    }

    func fit(width: CGFloat) -> CGFloat {
      var top: CGFloat = 0
      if let warning {
        let height = MacToolDetailStyle.height(warning, width: width)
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
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          self?.pendingResize = false
          self?.sizeChanged?()
        }
      }
    }

    func close() {
      sizeChanged = nil
      for run in runs {
        run.setCopyFileCitation(nil)
        run.setOpenURL(nil)
        run.release()
      }
      runs.removeAll()
      gaps.removeAll()
    }
  }
#endif
