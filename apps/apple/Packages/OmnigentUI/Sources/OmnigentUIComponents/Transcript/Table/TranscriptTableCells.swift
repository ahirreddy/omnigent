#if os(macOS) || os(iOS)
  import Observation
  import OmnigentPlatform
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  /// Shared rendering values for visible cells and offscreen measurement.
  @MainActor
  @Observable
  final class TranscriptTableEnvironment {
    #if os(iOS)
      @ObservationIgnored private(set) var unobservedValues: NativeViewContext?
      @ObservationIgnored private(set) var version: UInt64 = 0

      var values: NativeViewContext? {
        get {
          access(keyPath: \.values)
          return unobservedValues
        }
        set {
          withMutation(keyPath: \.values) {
            unobservedValues = newValue
            version &+= 1
          }
        }
      }
    #else
      var toolCodeWraps = true
      @ObservationIgnored var saveToolCodeWrap: (Bool) -> Void = { value in
        UserDefaults.standard.set(value, forKey: codeBlockWordWrapKey)
      }
      var values: NativeViewContext?
    #endif
  }

  @MainActor struct TranscriptTableRowContent {
    let row: TranscriptTableRow?

    func makeView(in context: NativeViewContext, reusing previous: NativeView?) -> NativeView {
      let column = previous as? TranscriptRowColumn ?? TranscriptRowColumn(frame: .zero)
      column.context = context
      let flashed = row != nil && context.transcriptFocus?.flashedRowID == row?.id
      switch row?.content {
      case .segment(let entry):
        #if os(macOS)
          if case .item(.message(let message)) = entry.segment,
            !message.isStreaming, message.awaitingAgentSince == nil, message.originSessionId == nil,
            entry.decorations[message.id]?.workedFor == nil
          {
            column.content = MessageRowView(
              row: message, decoration: entry.decorations[message.id] ?? MessageDecoration(),
              rowSpacing: Theme.Spacing.row
            ).makeView(in: context)
            column.bottom = 0
            break
          }
        #endif
        column.content = TurnSegmentView(entry: entry).makeView(in: context)
        column.bottom = Theme.Spacing.row
      case .block(let entry):
        column.content = CLIBlockView(block: entry.block, decorations: entry.decorations).makeView(
          in: context)
        column.bottom = CLIMetrics.blockGap
      case .header(let header):
        column.content = TranscriptTableHeaderView(header: header).makeView(in: context)
        column.bottom = 0
      case .footer(let footer):
        column.content = TranscriptTableFooterView(footer: footer).makeView(in: context)
        column.bottom = 0
      case nil:
        column.content = nil
        column.bottom = 0
      }
      column.setFlash(flashed)
      return column
    }
  }

  final class TranscriptRowColumn: NativeSlot {
    var context = NativeViewContext()
    var bottom: CGFloat = 0
    var alwaysInset = false
    private var flash: ThemeBackdrop?

    func setFlash(_ active: Bool) {
      guard active != (flash != nil) else { return }
      flash?.removeFromSuperview()
      flash = nil
      if active {
        let highlight = ThemeBackdrop(.card(tint: .warning), in: context, radius: 8)
        #if os(macOS)
          highlight.alphaValue = 0.22
        #else
          highlight.alpha = 0.22
        #endif
        addSubview(highlight)
        flash = highlight
      }
    }
    private func column(_ width: CGFloat) -> (x: CGFloat, width: CGFloat) {
      if context.transcriptAppearance.isCLI && !alwaysInset { return (0, width) }
      let metrics = TranscriptTableTextMetrics(
        width: width, layoutWidth: context.layoutWidth,
        maxWidth: context.transcriptAppearance.contentWidth.maxWidth,
        hasHinge: context.hasDeviceHinge, isRightToLeft: context.isRightToLeft)
      return (metrics.columnX, metrics.columnWidth)
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? bounds.width
      let height = content?.contentSizeThatFits(width: column(width).width).height ?? 0
      return CGSize(width: width, height: height + bottom)
    }

    override func arrange(in rect: CGRect) {
      let metrics = column(rect.width)
      let area = CGRect(
        x: rect.minX + metrics.x, y: rect.minY, width: metrics.width,
        height: max(0, rect.height - bottom))
      content?.place(in: area)
      flash?.place(in: area)
    }
  }

  @MainActor private func banner(_ view: NativeView, in context: NativeViewContext) -> NativeView {
    guard context.transcriptAppearance.isCLI else { return view }
    let column = TranscriptRowColumn(content: view)
    column.context = context
    column.alwaysInset = true
    return column
  }

  @MainActor struct TranscriptTableHeaderView {
    let header: TranscriptTableHeader

    func makeView(in context: NativeViewContext) -> NativeView {
      let isCLI = context.transcriptAppearance.isCLI
      let spacing = Self.rowGap(isCLI: isCLI)
      let stack = NativeStack(
        .vertical, spacing: spacing,
        insets: .init(
          top: Self.topPadding(isCLI: isCLI, hasHinge: context.hasDeviceHinge),
          bottom: hasContent ? spacing : 0))
      let centered = NativeStack(.horizontal)
      centered.appendSpace()
      switch header.history {
      case .loading:
        let loading = LoadingCaptionView(title: TranscriptTableHeader.History.loadingTitle)
        loading.identify(TranscriptTableHeader.History.loadingIdentifier)
        centered.append(loading)
      case .offersOlder:
        let action = ContentAction(
          TranscriptTableHeader.History.loadTitle,
          symbol: TranscriptTableHeader.History.loadSymbol, in: context
        ) {
          context.conversationActions.loadOlder?()
        }
        action.identify(TranscriptTableHeader.History.loadIdentifier)
        centered.append(action)
      case .none: break
      }
      centered.appendSpace()
      if header.history != .none { stack.append(centered) }
      if let plan = header.plan {
        stack.append(banner(PlanCard(section: plan).makeView(in: context), in: context))
      }
      if let superseded = header.superseded, let target = superseded.sessionId {
        stack.append(
          banner(
            SupersededBanner(section: superseded, target: target).makeView(in: context), in: context
          ))
      }
      if let empty = header.empty {
        stack.append(banner(EmptyTranscriptView(state: empty).makeView(in: context), in: context))
      }
      return stack
    }

    /// A small inset under phone chrome, or the stack's outer padding, anchor and row gap.
    static func topPadding(isCLI: Bool, hasHinge: Bool = false) -> CGFloat {
      hasHinge ? Theme.Spacing.small : Theme.Spacing.extraLarge + 1 + rowGap(isCLI: isCLI)
    }

    /// The gap the stack leaves between its rows.
    static func rowGap(isCLI: Bool) -> CGFloat {
      isCLI ? CLIMetrics.blockGap : Theme.Spacing.row
    }

    private var hasContent: Bool {
      header.history != .none || header.plan != nil || header.superseded != nil
        || header.empty != nil
    }

  }

  @MainActor struct TranscriptTableFooterView {
    let footer: TranscriptTableFooter

    func makeView(in context: NativeViewContext) -> NativeView {
      let actions = context.conversationActions
      let stack = NativeStack(
        .vertical, spacing: spacing,
        insets: .init(
          bottom: Self.bottomPadding(
            isCLI: footer.isCLI, hasContent: hasContent, hasHinge: context.hasDeviceHinge)))
      if let decisions = footer.decisions {
        stack.append(
          banner(
            InlineDecisions(state: decisions, actions: actions).makeView(in: context), in: context))
      }
      if let startup = footer.startup {
        stack.append(StartupLine(section: startup).makeView(in: context))
      }
      if let working = footer.working {
        if footer.isCLI {
          stack.append(
            CLIWorkingLine(isBlocked: working.isBlocked, startedAt: working.startedAt).makeView(
              in: context))
        } else {
          stack.append(
            WorkingIndicator(isBlocked: working.isBlocked, startedAt: working.startedAt).makeView(
              in: context))
        }
      }
      if let failure = footer.turnFailure {
        stack.append(
          banner(
            FailureBanner(message: failure, resume: actions.resume).makeView(in: context),
            in: context))
      }
      if let error = footer.sessionError {
        stack.append(
          banner(
            ErrorBanner(message: error, dismiss: actions.dismissError, retry: actions.retry)
              .makeView(in: context), in: context))
      }
      return stack
    }

    /// The space under the footer's content, all of an empty footer: where the stack's end
    /// rests, a row gap and its point-high bottom row under the rows.
    static func bottomPadding(isCLI: Bool, hasContent: Bool, hasHinge: Bool = false) -> CGFloat {
      guard hasContent else { return 1 }
      return hasHinge ? Theme.Spacing.small : TranscriptTableHeaderView.rowGap(isCLI: isCLI) + 1
    }

    private var spacing: CGFloat { TranscriptTableHeaderView.rowGap(isCLI: footer.isCLI) }

    private var hasContent: Bool {
      footer.decisions != nil || footer.startup != nil || footer.working != nil
        || footer.turnFailure != nil || footer.sessionError != nil
    }

  }

  /// What a cell shows, by row id, content version and width.
  struct TranscriptTableShown: Equatable {
    var id: String
    var version: Int
    var width: CGFloat
  }

  /// Reuse pools for composite rows, text and dedicated native controls.
  enum TranscriptTableCellKind: Hashable {
    case hosted(TranscriptTableRowKind)
    case text(TranscriptTableRowKind)
    case cliText(TranscriptTableRowKind)
    case native(TranscriptTableRowKind)
    case toolSummary
    case smartRouting
    case sentMessage
    #if os(macOS)
      case systemNotice, retry, activityMarker
      case disclosure(MacActivityDisclosureKind)
    #endif

    /// A composite row, whose height takes a layout to know.
    var isHosted: Bool {
      if case .hosted = self { return true }
      return false
    }
  }

#endif

#if os(macOS)
  import AppKit

  /// A table cell: it shows one row at a width and reports when its content's ideal size
  /// changes (a fold opening, an image arriving) instead of asking Auto Layout.
  @MainActor
  protocol TranscriptTableCell: NSView {
    var shown: TranscriptTableShown? { get }
    var kind: TranscriptTableCellKind? { get }
    /// Told when the content's ideal size may have changed.
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)? { get set }
    /// Shows `row`, unless the cell shows that version of it at `width` already.
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat)
    /// The content's height at the width it shows, laid out now if it has to be.
    var idealHeight: CGFloat { get }
    /// Takes no size report until the frame now being made is displayed.
    func settle()
  }

  extension TranscriptTableCellPool where Cell == any TranscriptTableCell {
    /// A pool of the table's cells.
    init() {
      self.init(shownID: { $0.shown?.id }, kind: { $0.kind })
    }
  }
#endif

#if os(macOS) || os(iOS)
  /// Cells not in the list, kept by the row they last showed so a row that comes back shows
  /// without rendering again, and handed to rows of the same kind once the oldest are evicted:
  /// the Mac table's cells, and the row hosts of the iPhone and iPad list.
  @MainActor
  struct TranscriptTableCellPool<Cell> {
    /// How many parked cells keep their row.
    var parkedLimit = 48
    /// How many spare cells of each kind are kept beyond those.
    var spareLimit = 4

    private var parked: [String: Cell] = [:]
    /// Parked row ids, oldest first.
    private var order: [String] = []
    private var spares: [TranscriptTableCellKind: [Cell]] = [:]
    /// The row a cell shows, and its kind.
    private let shownID: (Cell) -> String?
    private let kindOf: (Cell) -> TranscriptTableCellKind?

    init(
      shownID: @escaping (Cell) -> String?, kind: @escaping (Cell) -> TranscriptTableCellKind?
    ) {
      self.shownID = shownID
      kindOf = kind
    }

    var parkedCount: Int { parked.count }

    func parkedCell(for id: String) -> Cell? { parked[id] }

    /// A cell of `kind` for row `id`: the one that last showed it, else a spare of its kind,
    /// else, once the pool is full, the oldest parked cell of its kind; `nil` for a new one.
    mutating func take(id: String, kind: TranscriptTableCellKind) -> Cell? {
      if let cell = parked[id] {
        parked[id] = nil
        order.removeAll { $0 == id }
        // A row whose kind changed (it settled, or the style did) takes another cell.
        guard kindOf(cell) == kind else {
          spare(cell)
          return take(id: id, kind: kind)
        }
        return cell
      }
      if let cell = spares[kind]?.popLast() { return cell }
      guard parked.count >= parkedLimit,
        let oldest = order.first(where: { parked[$0].map(kindOf) == kind }),
        let cell = parked.removeValue(forKey: oldest)
      else { return nil }
      order.removeAll { $0 == oldest }
      return cell
    }

    /// Keeps a cell that left the list, under the row it shows.
    mutating func park(_ cell: Cell) {
      guard let id = shownID(cell) else {
        spare(cell)
        return
      }
      // Cells are views, so the same cell is the same object.
      if let other = parked[id], (other as AnyObject) !== (cell as AnyObject) { spare(other) }
      parked[id] = cell
      order.removeAll { $0 == id }
      order.append(id)
      while order.count > parkedLimit {
        let oldest = order.removeFirst()
        if let cell = parked.removeValue(forKey: oldest) { spare(cell) }
      }
    }

    /// Lets go of the rows that are gone: their cells become spares.
    mutating func keep(where contains: (String) -> Bool) {
      for id in order where !contains(id) {
        if let cell = parked.removeValue(forKey: id) { spare(cell) }
      }
      order.removeAll { !contains($0) }
    }

    private mutating func spare(_ cell: Cell) {
      guard let kind = kindOf(cell) else { return }
      if spares[kind, default: []].count < spareLimit { spares[kind, default: []].append(cell) }
    }
  }
#endif
