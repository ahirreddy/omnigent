#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS) || os(iOS)
  import OmnigentPlatform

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
      private typealias RawPanel = MacCodeBlock.Panel
      private var observingWrap = false
      var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
      override var isFlipped: Bool { true }
    #else
      private typealias RawPanel = MobileBoundedCodeBlock.Panel
      var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    #endif
    private var raw: RawPanel?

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
        raw?.removeFromSuperview()
        raw = nil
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
      render(updateRaw: update)
      if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
    }

    private func toggle() {
      guard content?.output != nil else { return }
      memberExpanded.toggle()
      disclosures.choice(key).isExpanded = memberExpanded
      render(updateRaw: false)
      notifySize()
    }

    private func render(updateRaw: Bool) {
      face.showDisclosure(memberExpanded)
      if memberExpanded, let output = content?.output {
        let panel = raw ?? RawPanel()
        if updateRaw || raw == nil {
          #if os(macOS)
            let environment = style.environment
            let details = MacToolDetailStyle(
              environment.values ?? NativeViewContext(), wrap: environment.toolCodeWrapBinding)
            details.showCode(output, language: "json", maxLines: 30, in: panel)
            observeWrap()
          #else
            style.showCode(output, language: "json", maxLines: 30, in: panel)
          #endif
          raw = panel
        }
        if !face.subviews.contains(panel) { face.addSubview(panel) }
      } else {
        raw?.removeFromSuperview()
        if updateRaw { raw = nil }
      }
      place()
    }

    #if os(macOS)
      private func observeWrap() {
        guard !observingWrap else { return }
        observingWrap = true
        style.environment.onNextCodeWrapChange { [weak self] in
          guard let self else { return }
          self.observingWrap = false
          guard self.memberExpanded else {
            self.raw = nil
            return
          }
          guard self.raw != nil else { return }
          let previous = self.idealHeight
          self.render(updateRaw: true)
          if self.idealHeight != previous { self.notifySize() }
        }
      }
    #endif

    #if os(macOS)
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if !memberExpanded, unsafe window == nil { raw = nil }
      }
    #endif

    private func place() {
      guard let shown else { return }
      let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
      let width = metrics.columnWidth
      var bottom = face.fit(width: width)
      if memberExpanded, content?.output != nil {
        let inset = Theme.Spacing.small
        let inner = max(0, width - 2 * inset)
        let height = raw?.height(for: inner) ?? 0
        raw?.frame = CGRect(x: inset, y: bottom, width: inner, height: height)
        bottom += height + inset
      }
      face.frame = CGRect(x: metrics.columnX, y: 0, width: width, height: ceil(bottom))
      idealHeight = face.frame.height + (grouped ? 0 : Theme.Spacing.row)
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

#endif

#if os(macOS)
  extension TranscriptRoutingCard: TranscriptTableFlashCell {
    func settle() {}
  }
#elseif os(iOS)
  extension TranscriptRoutingCard: TranscriptCollectionFlashRow {
    var rowView: UIView { self }
    func idealHeight(at width: CGFloat) -> CGFloat { idealHeight }
    func didLeaveScreen() {
      if !memberExpanded { raw = nil }
      endFlash()
    }
  }
#endif
