#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  import SwiftUI

  final class TranscriptRoutingCard: LoopingPlatformView, TranscriptGroupCard {
    let style: TranscriptNativeTextStyle
    let face = TranscriptRoutingFace(frame: .zero)
    private let disclosures: TranscriptDisclosures
    private let grouped: Bool
    private var key = ""
    private var content: Content?
    private var styleSerial = -1
    private(set) var shown: TranscriptTableShown?
    private(set) var memberExpanded = false
    private(set) var idealHeight: CGFloat = 0
    var memberHeight: CGFloat { idealHeight }
    var kind: TranscriptTableCellKind? { .smartRouting }
    var memberSizeChanged: (() -> Void)?
    var flashView: LoopingPlatformView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { face.frame }
    #if os(macOS)
      private var raw: TranscriptTablePieceView<RawResponse>?
      var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
      override var isFlipped: Bool { true }
    #else
      private let raw = TranscriptCollectionHostedContent()
      var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    #endif

    private struct Content: Equatable {
      let arguments: String?
      let output: String?
      let judging: Bool
    }

    init(
      style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures, grouped: Bool = false
    ) {
      self.style = style
      self.disclosures = disclosures
      self.grouped = grouped
      super.init(frame: .zero)
      addSubview(face)
      face.toggleRaw = { [weak self] in self?.toggle() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      if let member = row.toolMember {
        show(member, as: .init(id: row.id, version: version, width: width))
      }
    }

    func show(_ member: TranscriptToolMember, as next: TranscriptTableShown) {
      guard case .routing(let entry, let call) = member else { return }
      let choice = disclosures.madeChoice(member.disclosureKey) ?? false
      guard shown != next || choice != memberExpanded || style.serial != styleSerial else { return }
      let nextContent = Content(
        arguments: call.detail("arguments"), output: entry.outputToCopy, judging: entry.isRunning)
      let rebind = shown?.id != next.id
      let update = rebind || nextContent != content || style.serial != styleSerial
      if rebind, shown != nil {
        closeRaw()
        face.clearSelection()
      }
      shown = next
      key = member.disclosureKey
      styleSerial = style.serial
      content = nextContent
      memberExpanded = choice
      if update {
        face.show(
          .read(arguments: nextContent.arguments, output: nextContent.output),
          judging: nextContent.judging, output: nextContent.output, style: style)
      }
      render()
      if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
    }

    private func toggle() {
      guard content?.output != nil else { return }
      memberExpanded.toggle()
      disclosures.choice(key).isExpanded = memberExpanded
      render()
      notifySize()
    }

    private func render() {
      face.showDisclosure(memberExpanded)
      if memberExpanded, let output = content?.output, let shown {
        let width = max(
          0,
          style.toolCardMetrics(width: shown.width, grouped: grouped).columnWidth - 2
            * Theme.Spacing.small)
        let root = RawResponse(output: output, width: width, environment: style.environment)
        #if os(macOS)
          let host = raw ?? TranscriptTablePieceView(rootView: root)
          if raw == nil {
            raw = host
            host.configure()
            host.sizeChanged = { [weak self] in self?.resized() }
            face.addSubview(host)
          }
          host.present(root)
        #else
          raw.show(root, in: face, width: width) { [weak self] in self?.resized() }
        #endif
      } else {
        closeRaw()
      }
      place()
    }

    private func closeRaw() {
      #if os(macOS)
        raw?.sizeChanged = nil
        raw?.removeFromSuperview()
        raw = nil
      #else
        raw.close()
      #endif
    }

    private func place() {
      guard let shown else { return }
      let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
      let width = metrics.columnWidth
      var bottom = face.fit(width: width)
      if memberExpanded, content?.output != nil {
        let inset = Theme.Spacing.small
        let inner = max(0, width - 2 * inset)
        #if os(macOS)
          let height = raw?.idealHeight ?? 0
          raw?.frame = CGRect(x: inset, y: bottom, width: inner, height: height)
        #else
          let height = raw.height
          raw.place(at: CGPoint(x: inset, y: bottom), width: inner)
        #endif
        bottom += height + inset
      }
      face.frame = CGRect(x: metrics.columnX, y: 0, width: width, height: ceil(bottom))
      idealHeight = face.frame.height + (grouped ? 0 : Theme.Spacing.row)
    }

    private func resized() {
      let height = idealHeight
      place()
      if height != idealHeight { notifySize() }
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

  private struct RawResponse: View {
    let output: String
    let width: CGFloat
    let environment: TranscriptTableEnvironment

    var body: some View {
      CodeBlockView(code: output, language: "json", maxLines: 30)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .transformEnvironment(\.self) { own in
          if let values = environment.values { own = values }
        }
    }
  }
#endif

#if os(macOS)
  extension TranscriptRoutingCard: TranscriptTableFlashCell {
    func settle() {}
  }
#elseif os(iOS)
  extension TranscriptRoutingCard: TranscriptCollectionFlashRow {
    var rowView: UIView { self }
    func idealHeight(at width: CGFloat) -> CGFloat { idealHeight }
    func didLeaveScreen() { endFlash() }
  }
#endif
