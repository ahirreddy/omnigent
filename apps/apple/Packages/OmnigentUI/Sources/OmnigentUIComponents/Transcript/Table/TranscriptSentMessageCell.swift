#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  import Observation
  import SwiftUI

  /// An acknowledged send in the table or nested in an expanded group of tools.
  final class TranscriptSentMessageCell: LoopingPlatformView, TranscriptGroupCard {
    let style: TranscriptNativeTextStyle
    let header = TranscriptSentHeader(frame: .zero)
    private let disclosures: TranscriptDisclosures
    private let grouped: Bool
    private var entryID = ""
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
      var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
      override var isFlipped: Bool { true }
    #else
      private let outline = UIView()
      private let rich = TranscriptCollectionDisclosureContent()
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
      if shown?.id == row.id, shown?.version == version, let message {
        show(.sent(entryID, message), as: next)
      } else if let member = row.toolMember {
        show(member, as: next)
      }
    }

    func show(_ member: TranscriptToolMember, as next: TranscriptTableShown) {
      guard case .sent(let id, let message) = member else { return }
      let expanded = disclosures.madeChoice(member.disclosureKey) ?? false
      guard shown != next || memberExpanded != expanded || styleSerial != style.serial else {
        return
      }
      let newRecipient = self.message?.recipient != message.recipient
      entryID = id
      self.message = message
      shown = next
      styleSerial = style.serial
      memberExpanded = expanded
      if newRecipient { observeDestination(redraw: false) }
      #if os(macOS)
        setAccessibilityIdentifier("outbound-session-message-\(id)")
      #else
        accessibilityIdentifier = "outbound-session-message-\(id)"
        outline.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
      #endif
      render()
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
      guard message != nil else { return }
      memberExpanded.toggle()
      disclosures.choice("outbound-\(entryID)").isExpanded = memberExpanded
      render()
      notifySize()
    }

    private func updateHeader() {
      guard let message else { return }
      header.show(
        message, name: recipientName, canOpen: canOpen, expanded: memberExpanded, style: style)
    }

    private func render() {
      guard let shown, let message else { return }
      updateHeader()
      if memberExpanded {
        let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
        let width = max(0, metrics.columnWidth - 2 * Theme.Spacing.medium)
        let root = TranscriptSentDetails(
          id: entryID, text: message.body, width: width, environment: style.environment)
        #if os(macOS)
          let host = rich ?? TranscriptTablePieceView(rootView: root)
          if rich == nil {
            rich = host
            host.configure()
            host.sizeChanged = { [weak self] in self?.resized() }
            addSubview(host)
          }
          host.present(root)
        #else
          rich.show(root, in: self, width: width) { [weak self] in self?.resized() }
        #endif
      } else {
        #if os(macOS)
          rich?.sizeChanged = nil
          rich?.removeFromSuperview()
          rich = nil
        #else
          rich.close()
        #endif
      }
      place()
    }

    private func place() {
      guard let shown else { return }
      let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
      let inset = min(Theme.Spacing.medium, metrics.columnWidth / 2)
      let width = max(0, metrics.columnWidth - 2 * inset)
      header.frame = CGRect(
        x: metrics.columnX + inset, y: Theme.Spacing.small, width: width,
        height: header.fit(width: width))
      var bottom = header.frame.maxY
      if memberExpanded {
        let origin = CGPoint(x: header.frame.minX, y: bottom + Theme.Spacing.small)
        #if os(macOS)
          let height = rich?.idealHeight ?? 0
          rich?.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
        #else
          let height = rich.height
          rich.place(at: origin, width: width)
        #endif
        bottom = origin.y + height
      }
      let height = ceil(bottom + Theme.Spacing.small)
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

  private struct TranscriptSentDetails: View {
    let id: String
    let text: String
    let width: CGFloat
    let environment: TranscriptTableEnvironment

    var body: some View {
      MarkdownView(text).id(id)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .transformEnvironment(\.self) { own in
          if let values = environment.values { own = values }
        }
    }
  }
#endif

#if os(macOS)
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
