#if os(macOS) || os(iOS)
  import struct OmnigentCoreFFI.Attachment
  import enum OmnigentCoreFFI.AttachmentKind
  import struct OmnigentCoreFFI.DetailSection
  import struct OmnigentCoreFFI.EventSection
  import enum OmnigentCoreFFI.TurnStatus
  import struct OmnigentCoreFFI.SessionHeader
  import struct OmnigentCoreFFI.SessionSettings
  import enum OmnigentCoreFFI.ReportedValue
  import enum OmnigentCoreFFI.RowRole
  import enum OmnigentCoreFFI.ActivityKind
  import struct OmnigentCoreFFI.Activity
  import Observation
  import OmnigentPlatform

  @testable import OmnigentUIComponents

  /// A conversation a test changes from outside, as the store does while a session runs.
  @MainActor
  @Observable
  final class LiveConversation {
    var state: ConversationViewState
    var scrollRequest = 0

    init(_ state: ConversationViewState) {
      self.state = state
    }

    /// The screen's state as the app builds it: no rows, which the list reads itself.
    static func rowless(hasMore: Bool) -> LiveConversation {
      var state = ConversationViewState(header: TranscriptFixture.header)
      state.hasMoreHistory = hasMore
      return LiveConversation(state)
    }

    /// Adds rows at the end, with a new revision.
    func append(_ rows: Row...) {
      append(contentsOf: rows)
    }

    /// Adds rows at the end, with a new revision.
    func append(contentsOf rows: [Row]) {
      state.rows.append(contentsOf: rows)
      state.revision += 1
    }

    /// Sends a message from here, as the store does: the send is counted and its row shows.
    func send(_ row: Row) {
      state.sendCount += 1
      append(row)
    }

    /// The server's echo takes the place of the row a send showed.
    func echo(_ sentID: String, as row: Row) {
      state.rows.removeAll { $0.id == sentID }
      append(row)
    }

    /// The streaming reply `id` now reads `text`; its row is added the first time.
    func stream(_ id: String, _ text: String) {
      var reply = TranscriptFixture.answer(id, text, responseID: id)
      reply.isStreaming = true
      state.rows.removeAll { $0.id == id }
      append(reply)
    }
  }
#endif

#if os(macOS)
  import AppKit
  import OmnigentViewTesting

  /// Rows a transcript's list reads itself, kept apart from the screen's state as the app's store
  /// keeps them.
  @MainActor
  @Observable
  final class LiveRowsSource {
    private(set) var rows: [Row]
    private(set) var revision: UInt64 = 1

    init(_ rows: [Row]) {
      self.rows = rows
    }

    var reader: LiveTranscriptRows {
      LiveTranscriptRows { (rows: self.rows, revision: self.revision) }
    }

    /// Puts a page of older rows above, with a new revision.
    func prepend(_ page: [Row]) {
      rows.insert(contentsOf: page, at: 0)
      revision += 1
    }

    /// A read of older history as the store reports it: the page reaches the rows read as the
    /// read ends, before the list shows it.
    func readPage(
      _ page: [Row], of conversation: LiveConversation, hasMore: Bool,
      on window: OffscreenWindow<NSView>
    ) async throws {
      conversation.state.isLoadingHistory = true
      try await letTasksRun(window)
      prepend(page)
      conversation.state.hasMoreHistory = hasMore
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
    }
  }

  extension TranscriptFocus {
    /// A focus with a `?message=` link to `messageID` in the fixture's session waiting.
    static func linking(to messageID: String) -> TranscriptFocus {
      let focus = TranscriptFocus()
      focus.focus(messageID, in: TranscriptFixture.header.id)
      return focus
    }
  }

  /// The transcript list kind used in scrolling tests.
  nonisolated enum TranscriptListKind: String, Sendable, CaseIterable {
    case table
  }

  @MainActor
  struct LiveTranscriptHost {
    let conversation: LiveConversation
    let actions: ConversationActions
    var rows: LiveTranscriptRows?

    func makeView(in context: NativeViewContext = .init()) -> NSView {
      let view = ConversationList(frame: .zero)
      update(view, in: context)
      return view
    }

    func update(_ view: NSView, in context: NativeViewContext) {
      (view as? ConversationList)?.show(self, list: HostedTranscriptList.list, context: context)
    }
  }

  private final class ConversationList: NativeSlot {
    private let watch = NativeObservation()

    private struct Snapshot: Equatable {
      let state: ConversationViewState
      let request: Int
    }

    func show(_ host: LiveTranscriptHost, list: TranscriptListKind, context: NativeViewContext) {
      watch.bind {
        Snapshot(state: host.conversation.state, request: host.conversation.scrollRequest)
      } update: { [weak self] snapshot in
        guard let self else { return }
        switch list {
        case .table:
          let transcript = TranscriptView(
            state: snapshot.state, liveRows: host.rows, actions: host.actions,
            scrollToLatestRequest: snapshot.request)
          if let existing = self.content as? TableTranscriptView {
            transcript.update(existing, in: context)
          } else {
            self.content = transcript.makeView(in: context)
          }
        }
      }
    }
  }

  /// The list ``LiveTranscriptHost`` shows.
  @MainActor
  enum HostedTranscriptList {
    static var list = TranscriptListKind.table
  }

  /// Runs `body` with ``LiveTranscriptHost`` showing the transcript in `list`, as a launch that
  /// picks it does.
  @MainActor
  func overTranscriptList<Result>(
    _ list: TranscriptListKind, _ body: () async throws -> Result
  ) async rethrows -> Result {
    let hosted = HostedTranscriptList.list
    HostedTranscriptList.list = list
    defer { HostedTranscriptList.list = hosted }
    return try await body()
  }

  /// The table transcript over a live conversation, independent of the selected list.
  @MainActor
  struct TableTranscriptHost {
    let conversation: LiveConversation
    let actions: ConversationActions
    var rows: LiveTranscriptRows?

    func makeView(in context: NativeViewContext = .init()) -> NSView {
      let view = ConversationList(frame: .zero)
      update(view, in: context)
      return view
    }

    func update(_ view: NSView, in context: NativeViewContext) {
      let host = LiveTranscriptHost(conversation: conversation, actions: actions, rows: rows)
      (view as? ConversationList)?.show(host, list: .table, context: context)
    }
  }

  /// The pane a transcript sits in: its width and the dock under it, which a test changes as a
  /// resize and a growing composer do.
  @MainActor
  @Observable
  final class TranscriptPane {
    var width: CGFloat
    var dock: CGFloat

    init(width: CGFloat, dock: CGFloat) {
      self.width = width
      self.dock = dock
    }
  }

  /// The transcript over a dock that insets it, as the conversation screen lays it out.
  @MainActor
  struct DockedTranscriptHost {
    let conversation: LiveConversation
    let pane: TranscriptPane
    var list = HostedTranscriptList.list

    func makeView(in context: NativeViewContext = .init()) -> NSView {
      let view = Dock(frame: .zero)
      update(view, in: context)
      return view
    }

    func update(_ view: NSView, in context: NativeViewContext) {
      guard let view = view as? Dock else { return }
      let host = LiveTranscriptHost(conversation: conversation, actions: ConversationActions())
      let child = view.content as? ConversationList ?? ConversationList(frame: .zero)
      child.show(host, list: list, context: context)
      view.content = child
      view.watch.bind {
        CGSize(width: pane.width, height: pane.dock)
      } update: { [weak view] size in
        view?.size = size
        view?.requestLayout()
      }
    }

    private final class Dock: NativeSlot {
      let watch = NativeObservation()
      var size = CGSize.zero
      override func arrange(in rect: CGRect) {
        content?.place(
          in: CGRect(
            x: rect.midX - size.width / 2, y: rect.minY,
            width: size.width, height: max(0, rect.height - size.height)))
      }
    }
  }

  /// Reads and moves a hosted transcript's scroll position.
  @MainActor
  struct TranscriptScrollDriver {
    let screen: OffscreenWindow<NSView>

    /// The transcript's scroll view: the tallest one, as the turn rail has its own.
    var scrollView: NSScrollView? {
      screen.allViews.compactMap { $0 as? NSScrollView }.max { $0.frame.height < $1.frame.height }
    }

    /// Points scrolled below the top of the content.
    var offset: CGFloat { scrollView?.contentView.bounds.minY ?? 0 }

    /// How far the content can scroll.
    var maximumOffset: CGFloat {
      guard let scrollView, let document = scrollView.documentView else { return 0 }
      // The table transcript's bars inset its scroll view, not its rows, so it can scroll past
      // them; its controller knows how far.
      if let table = document as? NSTableView,
        let controller = table.delegate as? TranscriptTableController
      {
        return controller.maximumOffset
      }
      return max(0, document.frame.height - scrollView.contentView.bounds.height)
    }

    /// How far through the content the middle of the viewport is, from 0 to 1.
    var fractionRead: CGFloat {
      guard let scrollView else { return 0 }
      let viewport = scrollView.contentView.bounds.height
      return (offset + viewport / 2) / (maximumOffset + viewport)
    }

    /// Visits the end to settle estimated heights before measuring.
    func distanceToEnd() -> CGFloat {
      let reading = offset
      for _ in 0..<3 { move(to: maximumOffset) }
      let distance = offset - reading
      move(to: reading)
      return distance
    }

    /// The table transcript's controller, when the window shows the table.
    var tableController: TranscriptTableController? {
      (scrollView?.documentView as? NSTableView)?.delegate as? TranscriptTableController
    }

    /// The table anchors to a row. The reference stack uses the offset.
    struct ReaderPlace {
      var row: String?
      var offset: CGFloat
    }

    var readerPlace: ReaderPlace {
      if let anchor = tableController?.readingAnchor() {
        return ReaderPlace(row: anchor.id, offset: anchor.offset)
      }
      return ReaderPlace(row: nil, offset: offset)
    }

    /// How far what the reader sees moved since they were at `place`.
    func distance(from place: ReaderPlace) -> CGFloat {
      guard let row = place.row, let controller = tableController else {
        return abs(offset - place.offset)
      }
      guard let index = controller.model.index(of: row) else { return .infinity }
      let top = controller.clipView.bounds.minY + controller.insets.top
      return abs(top - (controller.tableView.rect(ofRow: index).minY + place.offset))
    }

    /// Moves the position with no gesture, as a layout pass does.
    func move(to offset: CGFloat) {
      guard let scrollView else { return }
      scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
      scrollView.reflectScrolledClipView(scrollView.contentView)
      screen.settle()
    }
  }

  /// Keeps a run loop source firing on the main thread, as a stream of events or callbacks does.
  @MainActor
  final class BusyMainRunLoop: NSObject {
    private var isRunning = false

    func start() {
      isRunning = true
      requeue()
    }

    func stop() {
      isRunning = false
    }

    private func requeue() {
      perform(#selector(fire), on: .main, with: nil, waitUntilDone: false)
    }

    @objc private func fire() {
      if isRunning { requeue() }
    }
  }

  /// Presses the Mac's key for the previous or next user message: Option-Command-Up or -Down.
  @MainActor
  func pressMessageKey(
    _ direction: TranscriptNavigation.Direction, on window: OffscreenWindow<NSView>
  ) throws {
    let (keyCode, arrow): (UInt16, String) =
      direction == .previous ? (126, "\u{F700}") : (125, "\u{F701}")
    try window.press(
      keyCode: keyCode, characters: arrow, modifiers: [.command, .option, .numericPad])
    // The jump is an animated scroll: it gets the time a click's own settling gives one.
    window.settle()
  }

  // An expectation on the driver would otherwise print the whole window's view tree.
  extension TranscriptScrollDriver: CustomReflectable {
    nonisolated var customMirror: Mirror { Mirror(reflecting: "transcript scroll driver") }
  }
#endif

#if os(macOS) || os(iOS)
  extension TranscriptFixture {
    /// A message being sent: shown before the server has it, so with no author yet.
    static func sending(_ id: String, _ text: String) -> Row {
      var row = user(id, text)
      row.isEphemeral = true
      return row
    }

    /// `count` turns of a question and an answer long enough that a few fill the window.
    static func turns(_ count: Int, startingAt first: Int = 0) -> [Row] {
      (first..<(first + count)).flatMap { index in
        [
          user("u\(index)", "Question \(index)"),
          answer(
            "a\(index)",
            (0..<12).map { "Line \($0) of answer \(index)" }.joined(separator: "\n\n"),
            responseID: "r\(index)"),
        ]
      }
    }
  }
#endif
