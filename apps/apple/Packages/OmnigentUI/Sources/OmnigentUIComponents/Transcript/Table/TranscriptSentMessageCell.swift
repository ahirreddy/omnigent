#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  import Observation
  import OmnigentPlatform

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
