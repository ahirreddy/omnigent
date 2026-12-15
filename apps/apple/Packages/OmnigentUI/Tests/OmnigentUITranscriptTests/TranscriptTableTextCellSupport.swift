#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow {
    func visibleTranscriptButton(_ identifier: String) -> NSButton? {
      allViews.compactMap { $0 as? NSButton }.first {
        $0.accessibilityIdentifier() == identifier && !$0.isHiddenOrHasHiddenAncestor
      }
    }
  }

  /// The width the text cell suites lay rows out at.
  let textCellWidth: CGFloat = 900

  /// The table transcript showing `rows`, opened.
  @MainActor
  func textTableScreen(
    _ rows: [Row], actions: ConversationActions = ConversationActions(),
    environment: @escaping (inout NativeViewContext) -> Void = { _ in }
  ) async throws -> OffscreenWindow<NSView> {
    let conversation = LiveConversation(
      ConversationViewState(header: TranscriptFixture.header, rows: rows))
    let screen = transcriptScreen(
      { context in
        var values = context
        environment(&values)
        return TableTranscriptHost(conversation: conversation, actions: actions).makeView(
          in: values)
      },
      actions: actions, width: textCellWidth, height: 900)
    try await letTasksRun(screen, milliseconds: 200)
    return screen
  }

  /// The controller of the table transcript on `screen`.
  @MainActor
  func tableController(of screen: OffscreenWindow<NSView>) throws -> TranscriptTableController {
    let driver = TranscriptScrollDriver(screen: screen)
    let table = try #require(driver.scrollView?.documentView as? NSTableView)
    return try #require(table.delegate as? TranscriptTableController)
  }

  /// The text cell showing row `id` on `screen`.
  @MainActor
  func textCell(_ id: String, in screen: OffscreenWindow<NSView>) throws
    -> TranscriptTableTextCell
  {
    let controller = try tableController(of: screen)
    let index = try #require(controller.model.index(of: id), "\(id) is a row")
    return try #require(
      controller.realizedCell(at: index) as? TranscriptTableTextCell, "\(id) is a text cell")
  }

  /// Scrolls `screen`'s transcript so `view`, in one of its rows, is in the middle of it.
  @MainActor
  func scrollToShow(_ view: NSView, in screen: OffscreenWindow<NSView>) throws {
    let driver = TranscriptScrollDriver(screen: screen)
    let scrollView = try #require(driver.scrollView)
    let document = try #require(scrollView.documentView)
    let frame = view.convert(view.bounds, to: document)
    driver.move(to: frame.midY - scrollView.contentView.bounds.height / 2)
  }

  /// A chat environment with the TextKit renderer, which the test adds to.
  @MainActor
  func textCellEnvironment(_ transform: (inout NativeViewContext) -> Void = { _ in })
    -> TranscriptTableEnvironment
  {
    let environment = TranscriptTableEnvironment()
    var values = NativeViewContext()
    transform(&values)
    environment.values = values
    return environment
  }

  /// The style text cells draw in, read from `environment`.
  @MainActor
  func textCellStyle(_ environment: TranscriptTableEnvironment) -> TranscriptTableTextStyle {
    let style = TranscriptTableTextStyle(environment: environment)
    style.refresh()
    return style
  }

  /// A table row showing `message` with `decoration`.
  @MainActor
  func textCellRow(_ message: Row, decoration: MessageDecoration = MessageDecoration())
    -> TranscriptTableRow
  {
    TranscriptTableRow(
      .segment(
        SegmentEntry(
          segment: .item(.message(message)), decorations: [message.id: decoration],
          duration: nil)))
  }

  /// Measures the standalone row at the same width as the table cell.
  @MainActor
  func hostedRowHeight(
    _ row: TranscriptTableRow, _ environment: TranscriptTableEnvironment,
    width: CGFloat = textCellWidth
  ) -> CGFloat {
    let view = TranscriptTableRowContent(row: row)
      .makeView(in: environment.values ?? NativeViewContext(), reusing: nil)
    return ceil(view.contentSizeThatFits(width: width).height)
  }

  /// Computes the height of an offscreen message from its text runs and blocks.
  @MainActor
  func farRowHeight(_ message: TranscriptTableTextMessage, _ style: TranscriptTableTextStyle)
    throws -> CGFloat
  {
    try #require(
      TranscriptTableTextCell.measuredHeight(
        of: message, style: style, width: textCellWidth,
        blockHeight: { block, piece, width in
          let view = TranscriptTableBlockView.make(environment: style.environment)
          view.show(block, piece: piece, width: width)
          return view.idealHeight
        }))
  }

  /// Shows `row` in a new text cell, which must take it, and checks it is as tall as the reference
  /// row and as a far row measures.
  @MainActor
  func shownMatchingReference(
    _ row: TranscriptTableRow, _ environment: TranscriptTableEnvironment,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> TranscriptTableTextCell {
    let style = textCellStyle(environment)
    let cell = TranscriptTableTextCell(style: style)
    cell.show(row, version: 0, width: textCellWidth)
    let message = try #require(
      cell.message, "\(row.id) takes a text cell", sourceLocation: sourceLocation)
    #expect(
      cell.idealHeight == hostedRowHeight(row, environment),
      "\(row.id) is as tall as the reference",
      sourceLocation: sourceLocation)
    #expect(
      try farRowHeight(message, style) == cell.idealHeight, "\(row.id) measures as it shows",
      sourceLocation: sourceLocation)
    return cell
  }
#endif
