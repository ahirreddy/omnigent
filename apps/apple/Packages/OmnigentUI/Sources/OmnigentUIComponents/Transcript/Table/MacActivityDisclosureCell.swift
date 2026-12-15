#if os(macOS)
  import AppKit
  import OmnigentPlatform

  nonisolated enum MacActivityDisclosureKind: Hashable {
    case terminal, reasoning, details, error, sideQuestion

    init?(_ row: Row) {
      switch row.activity?.kind {
      case .terminal: self = .terminal
      case .error: self = .error
      case .sidechat: self = .sideQuestion
      case .reasoning: self = .reasoning
      case nil, .unknown, .compaction, .routing, .command, .resource, .file, .policy, .clientTask,
        .browser,
        .toolCall, .toolResult, .nativeTool:
        self = .details
      default: return nil
      }
    }

    @MainActor func make(
      keeping prior: NSView? = nil, style: TranscriptTableTextStyle,
      disclosures: TranscriptDisclosures
    ) -> any MacActivityDisclosure {
      switch self {
      case .sideQuestion:
        prior as? MacSideQuestionActivity ?? MacSideQuestionActivity(style: style)
      case .error:
        prior as? MacErrorActivity ?? MacErrorActivity(style: style, disclosures: disclosures)
      case .details:
        prior as? MacDetailedActivity ?? MacDetailedActivity(style: style, disclosures: disclosures)
      case .terminal:
        prior as? MacTerminalActivity ?? MacTerminalActivity(style: style, disclosures: disclosures)
      case .reasoning:
        prior as? MacWorkedReasoning ?? MacWorkedReasoning(style: style, disclosures: disclosures)
      }
    }
  }

  extension TranscriptTableRow {
    var activityRow: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment
      else { return nil }
      return row
    }

    func disclosureKind(style: TranscriptTableTextStyle) -> MacActivityDisclosureKind? {
      guard let row = activityRow, let kind = MacActivityDisclosureKind(row) else { return nil }
      return kind == .reasoning && !style.usesNativeTableGrid ? nil : kind
    }
  }

  @MainActor
  protocol MacActivityDisclosure: NSView {
    var height: CGFloat { get }
    var changed: (() -> Void)? { get set }
    func show(_ row: Row, width: CGFloat)
  }

  extension MacWorkedReasoning: MacActivityDisclosure {}

  /// Standalone activities use the same content and disclosure keys as their steps inside Worked.
  final class MacActivityDisclosureCell: NSView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    let content: any MacActivityDisclosure
    let kind: TranscriptTableCellKind?
    private(set) var shown: TranscriptTableShown?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var idealHeight: CGFloat { content.height + Theme.Spacing.row }
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { content.frame }
    override var isFlipped: Bool { true }

    init(
      _ type: MacActivityDisclosureKind, style: TranscriptTableTextStyle,
      folds: TranscriptTableFolds
    ) {
      self.style = style
      kind = .disclosure(type)
      content = type.make(style: style, disclosures: folds.disclosures)
      super.init(frame: .zero)
      addSubview(content)
      content.changed = { [weak self] in
        guard let self else { return }
        self.content.frame.size.height = self.content.height
        self.flashView?.frame = self.flashFrame
        self.idealSizeChanged?(self)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let activity = row.activityRow else { return }
      shown = TranscriptTableShown(id: row.id, version: version, width: width)
      let column = style.metrics(width: width)
      content.show(activity, width: column.columnWidth)
      content.frame = CGRect(
        x: column.columnX, y: 0, width: column.columnWidth, height: content.height)
      flashView?.frame = flashFrame
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
    }

    func settle() {}
  }

  final class MacRecordedActivityNote: NSView {
    private let note = NSTextField(wrappingLabelWithString: "")
    private let icon = NSImageView()
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
      super.init(frame: frame)
      icon.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
      icon.contentTintColor = .secondaryLabelColor
      icon.setAccessibilityElement(false)
      note.textColor = .secondaryLabelColor
      addSubview(icon)
      addSubview(note)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ text: String, font: NSFont.TextStyle, width: CGFloat, values: NativeViewContext)
      -> CGFloat
    {
      let rtl = values.layoutDirection == .rightToLeft
      note.stringValue = text
      note.font = values.font(font)
      note.alignment = rtl ? .right : .left
      let side = min(width / 3, note.font?.pointSize ?? 0)
      let available = max(0, width - side - Theme.Spacing.extraSmall)
      icon.frame = CGRect(x: rtl ? width - side : 0, y: 0, width: side, height: side)
      note.frame = CGRect(
        x: rtl ? 0 : width - available, y: 0, width: available,
        height: RoutingText.height(note, width: available))
      return max(note.frame.maxY, icon.frame.maxY)
    }
  }
#endif
