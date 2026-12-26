#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  private typealias TextStyle = TranscriptTableTextStyle
  private typealias Disclosures = TranscriptDisclosures
  private typealias Shown = TranscriptTableShown

  extension CGRect {
    func fillRounded(radius: CGFloat, color: NSColor) {
      color.setFill()
      NSBezierPath(roundedRect: self, xRadius: radius, yRadius: radius).fill()
    }
  }
  nonisolated enum MacActivityDisclosureKind: Hashable {
    case row, reasoning, sideQuestion
    init?(_ row: Row) {
      switch row.activity?.kind {
      case .sidechat: self = .sideQuestion
      case .reasoning: self = .reasoning
      case .systemNotice: return nil
      case .answeredDecision where row.isStreaming: return nil
      default: self = .row
      }
    }
    @MainActor func make(
      keeping prior: NSView? = nil, style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures
    ) -> any MacActivityDisclosure {
      switch self {
      case .sideQuestion: prior as? TranscriptSideQuestionCard ?? .init(style: style)
      case .reasoning: prior as? TranscriptReasoningFold ?? .init(style: style, disclosures: disclosures)
      case .row: prior as? MacActivityRowHost ?? .init(style: style, disclosures: disclosures)
      }
    }
  }
  extension TranscriptTableRow {
    var activityRow: Row? {
      if case .segment(let seg) = content, case .item(.activity(let row)) = seg.segment { row } else { nil }
    }
    func disclosureKind(style: TranscriptTableTextStyle) -> MacActivityDisclosureKind? {
      guard let row = activityRow, let kind = MacActivityDisclosureKind(row) else { return nil }
      return kind == .reasoning && !style.usesNativeTableGrid ? nil : kind
    }
  }
  @MainActor protocol MacActivityDisclosure: NSView {
    var height: CGFloat { get }
    var changed: (() -> Void)? { get set }
    func show(_ row: Row, width: CGFloat)
  }
  extension TranscriptReasoningFold: MacActivityDisclosure {}
  final class MacActivityRowHost: NativeSlot, MacActivityDisclosure {
    private let (style, disclosures): (TextStyle, Disclosures)
    private var (row, width, serial, updating) = (nil as Row?, CGFloat(0), -1, false)
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      (self.style, self.disclosures) = (style, disclosures)
      super.init(frame: .zero)
      sizeDidChange = { [weak self] in
        guard let self, !updating, width > 0 else { return }
        let next = ceil(contentSizeThatFits(width: width).height)
        guard next != height else { return }
        height = next
        changed?()
      }
    }
    func show(_ row: Row, width: CGFloat) {
      guard let ctx = style.environment.values else { return }
      updating = true
      defer { updating = false }
      if self.row != row || serial != style.serial {
        (self.row, serial) = (row, style.serial)
        var viewCtx = ctx.setting(\.transcriptDisclosures, disclosures)
        if ctx.conversationActions.openChild != nil || ctx.conversationActions.openSession != nil {
          let env = style.environment
          viewCtx.conversationActions.openChild = { id in
            (env.values?.conversationActions.openChild ?? env.values?.conversationActions.openSession)?(id)
          }
        }
        content = ActivityRowView(row: row).makeView(in: viewCtx)
      }
      (self.width, height) = (width, ceil(contentSizeThatFits(width: width).height))
    }
  }
  final class MacActivityDisclosureCell: TranscriptNativeCellView, TranscriptFlashRow {
    let style: TranscriptTableTextStyle
    let content: any MacActivityDisclosure
    let kind: TranscriptTableCellKind?
    override var idealHeight: CGFloat {
      get { content.height + Gap.row }
      set {}
    }
    var flashFrame: CGRect { content.frame }
    init(_ type: MacActivityDisclosureKind, style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      (self.style, kind, content) = (style, .disclosure(type), type.make(style: style, disclosures: disclosures))
      super.init(frame: .zero)
      addSubview(content)
      content.changed = { [weak self] in
        guard let self else { return }
        content.frame.size.height = content.height
        (content as? NativeLayoutView)?.layoutNow()
        flashView?.frame = flashFrame
        notifyRowSizeChanged()
      }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let act = row.activityRow else { return }
      shown = Shown(id: row.id, version: version, width: width)
      let col = style.metrics(width: width)
      content.show(act, width: col.columnWidth)
      content.frame = cgRect(col.columnX, 0, col.columnWidth, content.height)
      (content as? NativeLayoutView)?.layoutNow()
      flashView?.frame = flashFrame
      showCurrentFlash()
    }
  }
#endif
