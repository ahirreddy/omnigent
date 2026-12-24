#if os(macOS) || os(iOS)
  import Observation
  import OmnigentPlatform
#endif

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  /// A cross-session delivery in the table or nested in an expanded group of tools.
  final class TranscriptSentMessageCell: LoopingPlatformView, TranscriptGroupCard {
    let style: TranscriptNativeTextStyle
    let header = TranscriptSentHeader(frame: .zero)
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
    private(set) var idealHeight: CGFloat = 0
    var memberHeight: CGFloat { idealHeight }
    var kind: TranscriptTableCellKind? { .sentMessage }
    var memberSizeChanged: (() -> Void)?
    var flashView: LoopingPlatformView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { outline.frame }
    #if os(macOS)
      private let outline = NSBox()
      private var rich: TranscriptTablePieceView<TranscriptSentDetails>?
      private var bodyView: MacSentMessageBody?
      var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
      override var isFlipped: Bool { true }
    #else
      private let outline = UIView()
      private let rich = TranscriptCollectionHostedContent()
      var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    #endif

    init(
      style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false
    ) {
      self.style = style
      self.disclosures = disclosures
      self.grouped = grouped
      super.init(frame: .zero)
      #if os(macOS)
        setAccessibilityRole(.group)
        outline.boxType = .custom
        outline.borderColor = .separatorColor
        outline.borderWidth = 1
        outline.cornerRadius = Theme.Radius.medium
        outline.titlePosition = .noTitle
        outline.fillColor = .clear
        outline.setAccessibilityElement(false)
      #else
        outline.isUserInteractionEnabled = false
        outline.layer.cornerRadius = Theme.Radius.medium
        outline.layer.borderWidth = 1
      #endif
      addSubview(outline)
      addSubview(header)
      header.openRecipient = { [weak self] in
        guard let self, canOpen, let message else { return }
        style.environment.values?.conversationActions.openSession?(message.recipient)
      }
      header.toggleBody = { [weak self] in self?.toggle() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
      guard shown != next || memberExpanded != expanded || styleSerial != style.serial else {
        return
      }
      let newRecipient = self.message?.recipient != message.recipient
      self.entry = entry
      self.message = message
      shown = next
      styleSerial = style.serial
      memberExpanded = expanded
      if newRecipient { observeDestination(redraw: false) }
      #if os(macOS)
        setAccessibilityIdentifier("outbound-session-message-\(entry.id)")
      #else
        accessibilityIdentifier = "outbound-session-message-\(entry.id)"
        outline.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
      #endif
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
        #if os(macOS)
          showDetails(root)
        #else
          rich.show(root, in: self) { [weak self] in self?.resized() }
        #endif
      } else {
        #if os(macOS)
          clearBody()
          rich?.sizeChanged = nil
          rich?.removeFromSuperview()
          rich = nil
        #else
          rich.close()
        #endif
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

    #if os(macOS)
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateClock()
      }
    #else
      override func didMoveToWindow() {
        super.didMoveToWindow()
        updateClock()
      }
    #endif

    private func updateClock() {
      #if os(macOS)
        let attached = unsafe window != nil
      #else
        let attached = window != nil
      #endif
      guard attached, let entry, entry.isRunning, entry.result?.createdAt == nil,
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
        x: metrics.columnX + inset, y: vertical, width: width,
        height: header.fit(width: width))
      var bottom = header.frame.maxY
      if memberExpanded {
        let origin = CGPoint(x: header.frame.minX, y: bottom + Theme.Spacing.small)
        #if os(macOS)
          let height = bodyView?.fit(width: width) ?? rich?.idealHeight ?? 0
          let details: NSView? = bodyView ?? (rich as NSView?)
          details?.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
        #else
          let height = rich.height
          rich.place(at: origin, width: width)
        #endif
        bottom = origin.y + height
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
      #if os(macOS)
        idealSizeChanged?(self)
      #else
        sizeChanged?(self)
      #endif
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
#endif

#if os(macOS)
  extension TranscriptSentMessageCell {
    fileprivate func clearBody() {
      bodyView?.close()
      bodyView?.removeFromSuperview()
      bodyView = nil
    }

    fileprivate func showDetails(_ root: TranscriptSentDetails) {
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

  extension TranscriptSentMessageCell: TranscriptTableFlashCell {
    func settle() {}
  }
#elseif os(iOS)
  extension TranscriptSentMessageCell: TranscriptCollectionFlashRow {
    var rowView: UIView { self }
    func idealHeight(at width: CGFloat) -> CGFloat { idealHeight }
    func didLeaveScreen() { endFlash() }
  }
#endif

// MARK: - TranscriptSentHeader

#if os(macOS) || os(iOS)
  /// A delivery's destination link and independent message disclosure.
  final class TranscriptSentHeader: LoopingPlatformView {
    #if os(macOS)
      private(set) var duration: NSTextField?
      let recipient = NSButton()
      let toggle = NSButton()
      private let verb = NSTextField(labelWithString: "")
      private let preview = NSTextField(labelWithString: "")
      private let icon = NSImageView()
      private let chevron = NSImageView()
      override var isFlipped: Bool { true }
    #else
      private(set) var duration: UILabel?
      let recipient = UIButton(type: .system)
      let toggle = UIButton(type: .custom)
      private let verb = UILabel()
      private let preview = UILabel()
      private let icon = UIImageView()
      private let chevron = UIImageView()
    #endif
    var openRecipient: (() -> Void)?
    var toggleBody: (() -> Void)?
    private var rtl = false
    private var status: OutboundSessionMessage.Status = .sent

    override init(frame: CGRect) {
      super.init(frame: frame)
      for view in [icon, verb, recipient, preview, chevron, toggle] { addSubview(view) }
      #if os(macOS)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("message-destination")
        for label in [verb, preview] {
          label.maximumNumberOfLines = 1
          label.lineBreakMode = .byTruncatingTail
          label.textColor = .secondaryLabelColor
          label.setAccessibilityElement(false)
        }
        for button in [recipient, toggle] {
          button.isBordered = false
          button.target = self
          button.cell?.lineBreakMode = .byTruncatingTail
        }
        toggle.action = #selector(disclose)
        recipient.action = #selector(open)
        for image in [icon, chevron] {
          image.imageScaling = .scaleProportionallyDown
          image.setAccessibilityElement(false)
          image.contentTintColor = .secondaryLabelColor
        }
      #else
        for label in [verb, preview] {
          label.numberOfLines = 1
          label.textColor = .secondaryLabel
          label.isAccessibilityElement = false
        }
        for image in [icon, chevron] {
          image.contentMode = .scaleAspectFit
          image.tintColor = .secondaryLabel
          image.isAccessibilityElement = false
        }
        recipient.titleLabel?.lineBreakMode = .byTruncatingTail
        recipient.addTarget(self, action: #selector(open), for: .primaryActionTriggered)
        toggle.addTarget(self, action: #selector(disclose), for: .primaryActionTriggered)
        accessibilityIdentifier = "message-destination"
        accessibilityElements = [recipient, toggle]
      #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
      let font = configureCaptions(style: style)
      let recipientID = canOpen ? "message-destination-open-\(message.recipient)" : nil
      #if os(macOS)
        verb.stringValue = message.status.verb
        preview.stringValue = detail
        recipient.attributedTitle = NSAttributedString(
          string: title,
          attributes: [
            .font: font, .foregroundColor: canOpen ? link : NSColor.secondaryLabelColor,
          ])
        recipient.isEnabled = canOpen
        recipient.setAccessibilityRole(canOpen ? .button : .staticText)
        recipient.setAccessibilityLabel("\(message.status.verb) \(title)")
        recipient.setAccessibilityIdentifier(recipientID)
        recipient.toolTip = canOpen ? name.map { "Open \($0)" } : nil
        toggle.setAccessibilityLabel(action)
        toggle.setAccessibilityValue(detail)
        icon.image = NSImage(systemSymbolName: message.status.symbol, accessibilityDescription: nil)
        chevron.image = NSImage(systemSymbolName: arrow, accessibilityDescription: nil)
      #else
        verb.text = message.status.verb
        preview.text = detail
        recipient.titleLabel?.font = font
        recipient.setTitle(title, for: .normal)
        recipient.setTitleColor(canOpen ? link : .secondaryLabel, for: .normal)
        recipient.isUserInteractionEnabled = canOpen
        recipient.accessibilityTraits = canOpen ? .button : .staticText
        recipient.accessibilityLabel = "\(message.status.verb) \(title)"
        recipient.accessibilityIdentifier = recipientID
        toggle.accessibilityLabel = action
        toggle.accessibilityValue = detail
        icon.image = UIImage(systemName: message.status.symbol)
        chevron.image = UIImage(systemName: arrow)
      #endif
    }

    #if os(macOS)
      private typealias CaptionFont = NSFont
    #else
      private typealias CaptionFont = UIFont
    #endif

    private func configureCaptions(style: TranscriptNativeTextStyle) -> CaptionFont {
      #if os(macOS)
        let font = NSFont.preferredFont(forTextStyle: .caption1)
        verb.maximumNumberOfLines = status == .sent ? 1 : 0
        verb.lineBreakMode = status == .sent ? .byTruncatingTail : .byWordWrapping
        preview.maximumNumberOfLines = status == .unconfirmed ? 0 : 1
        preview.lineBreakMode = status == .unconfirmed ? .byWordWrapping : .byTruncatingTail
      #else
        let font = style.captionFont
        verb.numberOfLines = status == .sent ? 1 : 0
        verb.lineBreakMode = status == .sent ? .byTruncatingTail : .byWordWrapping
        preview.numberOfLines = status == .unconfirmed ? 0 : 1
        preview.lineBreakMode = status == .unconfirmed ? .byWordWrapping : .byTruncatingTail
      #endif
      verb.font = font
      preview.font = font
      duration?.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
      return font
    }

    func setDuration(_ text: String?) {
      guard let text else {
        duration?.removeFromSuperview()
        duration = nil
        return
      }
      #if os(macOS)
        let label = duration ?? NSTextField(labelWithString: "")
        if duration == nil {
          label.textColor = .secondaryLabelColor
          label.font = .monospacedDigitSystemFont(
            ofSize: preview.font?.pointSize ?? NSFont.smallSystemFontSize, weight: .regular)
          label.setAccessibilityElement(false)
          addSubview(label, positioned: .below, relativeTo: toggle)
        }
        label.stringValue = text
      #else
        let label = duration ?? UILabel()
        if duration == nil {
          label.textColor = .secondaryLabel
          label.font = .monospacedDigitSystemFont(ofSize: preview.font.pointSize, weight: .regular)
          label.isAccessibilityElement = false
          insertSubview(label, belowSubview: toggle)
        }
        label.text = text
      #endif
      duration = label
    }

    func fit(width: CGFloat) -> CGFloat {
      let gap = Theme.Spacing.tiny
      let height = ceil(
        max(
          verb.intrinsicContentSize.height, recipient.intrinsicContentSize.height,
          Theme.Control.icon))
      let iconWidth = ceil(height * 0.7)
      let arrowWidth = ceil(height * 0.65)
      let verbWidth = captionWidth(verb)
      let nameWidth = ceil(recipient.intrinsicContentSize.width)
      let previewWidth = captionWidth(preview)
      let timeWidth = duration.map { ceil($0.intrinsicContentSize.width) + gap } ?? 0
      let actionsWidth = previewWidth + (previewWidth > 0 ? gap : 0) + timeWidth + arrowWidth
      let originWidth = iconWidth + verbWidth + nameWidth + 2 * gap
      let stacked = status != .sent && originWidth + Theme.Spacing.small + actionsWidth > width
      var edge: CGFloat = 0
      var top: CGFloat = 0
      var lineHeight = height
      func place(_ view: LoopingPlatformView, _ proposed: CGFloat, gap nextGap: CGFloat = 0) {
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
      if stacked {
        lineHeight = wrappedHeight(verb, width: width - iconWidth - gap, minimum: height)
      }
      place(icon, iconWidth, gap: gap)
      place(verb, verbWidth, gap: gap)
      if stacked { nextLine() }
      let available = max(0, width - edge - Theme.Spacing.small - arrowWidth - gap)
      let nameRoom = stacked ? width : max(available / 2, available - previewWidth - timeWidth)
      place(recipient, min(nameWidth, nameRoom), gap: Theme.Spacing.small)
      if stacked { nextLine() }

      let start = edge
      let noteRoom = max(0, width - edge - arrowWidth - timeWidth - gap)
      if stacked && status == .unconfirmed {
        lineHeight = wrappedHeight(preview, width: noteRoom, minimum: height)
      }
      place(preview, min(previewWidth, noteRoom), gap: previewWidth > 0 ? gap : 0)
      if let duration { place(duration, timeWidth - gap, gap: gap) }
      place(chevron, arrowWidth)
      toggle.frame = CGRect(
        x: rtl ? width - edge : start, y: top, width: edge - start, height: lineHeight)
      return top + lineHeight
    }

    #if os(macOS)
      private typealias Caption = NSTextField
    #else
      private typealias Caption = UILabel
    #endif

    private func captionWidth(_ label: Caption) -> CGFloat {
      #if os(macOS)
        label.stringValue.isEmpty
          ? 0 : ceil(label.cell?.cellSize.width ?? label.intrinsicContentSize.width)
      #else
        ceil(label.intrinsicContentSize.width)
      #endif
    }

    private func wrappedHeight(_ label: Caption, width: CGFloat, minimum: CGFloat) -> CGFloat {
      guard width > 0 else { return minimum }
      let available = CGSize(width: width, height: .greatestFiniteMagnitude)
      #if os(macOS)
        let bounds = CGRect(origin: .zero, size: available)
        let height = label.cell?.cellSize(forBounds: bounds).height ?? minimum
      #else
        let height = label.sizeThatFits(available).height
      #endif
      return max(minimum, ceil(height))
    }

  }
#endif

// MARK: - MacSentMessageBody

#if os(macOS)
  /// Selectable Markdown inside a message to another session or a side question.
  final class MacSentMessageBody: NSView {
    private var warning: NSTextField?
    private var runs: [TranscriptTableTextRun] = []
    private var gaps: [CGFloat] = []
    private var pendingResize = false
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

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
        let label = warning ?? NSTextField(wrappingLabelWithString: "")
        if warning == nil {
          warning = label
          addSubview(label)
        }
        label.stringValue = error
        label.font = values.font(.caption1)
        label.textColor = .secondaryLabelColor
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
