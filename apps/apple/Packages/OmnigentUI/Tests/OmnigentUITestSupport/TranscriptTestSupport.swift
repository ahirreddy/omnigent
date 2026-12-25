#if os(macOS) || os(iOS)
  import Foundation
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

  @testable import OmnigentUIComponents

  typealias TFix = TranscriptFixture
  nonisolated enum TranscriptFixture {
    static let header = SessionHeader(id: "session-1", title: "A session")
    static func activityRow(
      _ kind: ActivityKind, id: String = "row", title: String = "Title", summary: String = "",
      status: String? = nil, details: [DetailSection] = [], isFailure: Bool = false,
      recovery: FailureRecovery? = nil, isStreaming: Bool = false, attachments: [Attachment] = []
    ) -> Row {
      Row(
        id: id, role: .tool, isStreaming: isStreaming,
        activity: Activity(
          kind: kind, title: title, summary: summary, status: status, details: details,
          isFailure: isFailure, recovery: recovery), attachments: attachments)
    }
    static func toolCall(
      _ id: String, title: String = "Bash", summary: String = "ls -la",
      status: String? = "completed", details: [DetailSection] = [], isFailure: Bool = false,
      attachments: [Attachment] = []
    ) -> Row {
      Row(
        id: id, role: .tool,
        activity: Activity(
          kind: .toolCall, title: title, summary: summary, status: status, details: details,
          isFailure: isFailure), attachments: attachments, callId: id, responseId: "resp-1")
    }
    static func toolResult(
      _ id: String, callID: String, output: String = "total 0", isFailure: Bool = false
    ) -> Row {
      Row(
        id: id, role: .tool,
        activity: Activity(
          kind: .toolResult, title: "Result", status: isFailure ? "failed" : "completed",
          details: [DetailSection(id: "output", title: "Output", text: output, isCode: true)],
          isFailure: isFailure), callId: callID, responseId: "resp-1")
    }
    static func user(_ id: String, _ text: String = "A question") -> Row {
      Row(id: id, role: .user, text: text)
    }
    static func questionReply(_ id: String) -> Row {
      Row(
        id: id, role: .user, text: "\u{21AA} Re: Color?\nBlue\n\nLarge",
        questionReplies: [.init(question: "Color?", answer: "Blue"), .init(answer: "Large")])
    }
    static func answer(_ id: String, _ text: String = "An answer", responseID: String = "resp-1")
      -> Row
    { Row(id: id, role: .assistant, text: text, responseId: responseID) }
    static func conv(_ rows: [Row], status: TurnStatus = .idle, hasMore: Bool = false)
      -> ConversationViewState
    {
      var head = header
      head.status = status
      return ConversationViewState(header: head, rows: rows, hasMoreHistory: hasMore)
    }
    static func turns(_ count: Int, startingAt first: Int = 0) -> [Row] {
      (first..<(first + count)).flatMap { idx in
        [
          user("u\(idx)", "Question \(idx)"),
          answer(
            "a\(idx)", (0..<12).map { "Line \($0) of answer \(idx)" }.joined(separator: "\n\n"),
            responseID: "r\(idx)"),
        ]
      }
    }
  }
  @MainActor @Observable final class LiveConversation {
    var state: ConversationViewState
    var scrollRequest = 0
    init(_ state: ConversationViewState) { self.state = state }
    static func rowless(hasMore: Bool) -> LiveConversation { of([], hasMore: hasMore) }
    static func of(_ rows: [Row], hasMore: Bool = false) -> LiveConversation {
      LiveConversation(TFix.conv(rows, hasMore: hasMore))
    }
    static func session(turns: Int = 10, hasMore: Bool = false) -> LiveConversation {
      of(
        TFix.turns(turns, startingAt: 10) + [
          TFix.user("u-last", "Short?"), TFix.answer("a-last", "Yes.", responseID: "r-last"),
        ], hasMore: hasMore)
    }
    func prependPage(_ rows: [Row], hasMore: Bool? = nil) {
      state.rows.insert(contentsOf: rows, at: 0)
      if let hasMore { state.hasMoreHistory = hasMore }
      state.revision += 1
      (state.isLoadingHistory, state.historyReads) = (false, state.historyReads + 1)
    }
    func append(_ rows: Row...) { append(contentsOf: rows) }
    func append(contentsOf rows: [Row]) {
      (state.revision, _) = (state.revision + 1, state.rows.append(contentsOf: rows))
    }
    func stream(_ id: String, _ text: String) {
      var reply = TFix.answer(id, text, responseID: id)
      reply.isStreaming = true
      _ = (state.rows.removeAll { $0.id == id }, append(reply))
    }
  }
#endif
#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing

  extension TranscriptTableController {
    func cell<Cell: NSView>(_ id: String, as _: Cell.Type) throws -> Cell {
      let idx = try req(model.index(of: id), "missing row \(id)")
      return try req(realizedCell(at: idx) as? Cell, "missing \(Cell.self) for \(id)")
    }
  }
  @MainActor func withTranscript(
    width: CGFloat = 700, height: CGFloat = 500, actions: ConversationActions = .init(),
    layout: LayoutWidth = .regular, _ content: (Ctx) -> NSView, run body: (Win) async throws -> Void
  ) async throws {
    let root = NativeLayoutView(frame: box(0, 0, width, height))
    var env = Ctx(view: root)
    (env.conversationActions, env.layoutWidth, env.flattensGlass) = (actions, layout, true)
    root.addSubview(content(env))
    try await withWindow(root, width: width, height: height, resetSideEffects: false, body)
  }
  @MainActor func letTasksRun(_ scr: Win, milliseconds: Int = 60) async throws {
    await scr.settleTasks(limit: .milliseconds(milliseconds))
  }
  @MainActor func letOpeningEnd(_ scr: Win) async throws {
    try await TranscriptFollow.waitForFrameLanding()
    await scr.settleTasks(limit: .milliseconds(300))
  }
  @MainActor @Observable final class LiveRowsSource {
    private(set) var rows: [Row]
    private(set) var revision: UInt64 = 1
    init(_ rows: [Row]) { self.rows = rows }
    var reader: LiveTranscriptRows { .init { (rows: self.rows, revision: self.revision) } }
    func prepend(_ page: [Row]) {
      rows.insert(contentsOf: page, at: 0)
      revision += 1
    }
    func readPage(
      _ page: [Row], of convo: LiveConversation, hasMore: Bool, on win: Win
    ) async throws {
      convo.state.isLoadingHistory = true
      _ = (try await letTasksRun(win), prepend(page))
      (convo.state.hasMoreHistory, convo.state.isLoadingHistory) = (hasMore, false)
      convo.state.historyReads += 1
    }
  }
  extension TranscriptFocus {
    static func linking(to messageID: String) -> TranscriptFocus {
      let focus = TranscriptFocus()
      return also({ focus.focus(messageID, in: TFix.header.id) }, focus)
    }
  }
  @MainActor struct TableTranscriptHost {
    let conversation: LiveConversation
    let actions: ConversationActions
    var rows: LiveTranscriptRows?
    func makeView(in ctx: Ctx = .init()) -> NSView {
      let view = ConversationList(frame: .zero)
      return also({ update(view, in: ctx) }, view)
    }
    func update(_ view: NSView, in env: Ctx) { (view as? ConversationList)?.show(self, ctx: env) }
  }
  private final class ConversationList: NativeSlot {
    private let watch = NativeObservation()
    private struct Snapshot: Equatable { let (state, request): (ConversationViewState, Int) }
    func show(_ host: TableTranscriptHost, ctx: Ctx) {
      watch.bind {
        Snapshot(state: host.conversation.state, request: host.conversation.scrollRequest)
      } update: { [weak self] snap in
        guard let self else { return }
        let trn = TranscriptView(
          state: snap.state, liveRows: host.rows, actions: host.actions,
          scrollToLatestRequest: snap.request)
        if let existing = content as? TableTranscriptView { trn.update(existing, in: ctx) }
        if !(content is TableTranscriptView) { content = trn.makeView(in: ctx) }
      }
    }
  }
  @MainActor struct TranscriptScrollDriver {
    let screen: Win
    var scrollView: NSScrollView? {
      screen.views(NSScrollView.self).max { $0.frame.height < $1.frame.height }
    }
    var offset: CGFloat { scrollView?.scrollY ?? 0 }
    var isAtEnd: Bool { abs(offset - maximumOffset) < 1 }
    var maximumOffset: CGFloat {
      guard let scrollView, let doc = scrollView.documentView else { return 0 }
      if let ctrl = (doc as? NSTableView)?.delegate as? TranscriptTableController {
        return ctrl.maximumOffset
      }
      return max(0, doc.frame.height - scrollView.contentView.bounds.height)
    }
    func move(to offset: CGFloat) { _ = (scrollView?.scrollTo(pos(0, offset)), screen.settle()) }
  }
  struct CommittedFrame: Equatable {
    struct Line: Equatable { var (text, frame): (String, CGRect) }
    var (viewport, bottomInset): (CGRect, CGFloat)
    var lines: [Line]
    var lineAtMiddle: Line? {
      let mid = viewport.minY + (viewport.height - bottomInset) / 2
      return lines.min { abs($0.frame.midY - mid) < abs($1.frame.midY - mid) }
    }
  }
  @MainActor final class CommittedFrames {
    private let scrollView: NSScrollView
    let settled: CommittedFrame
    private var frames: [CommittedFrame] = []
    private var initial: CommittedFrame?
    init(_ screen: Win, transcript: NSScrollView? = nil) throws {
      scrollView = try req(transcript ?? TranscriptScrollDriver(screen: screen).scrollView)
      settled = Self.read(scrollView)
    }
    func recording(_ drive: () throws -> Void) rethrows -> [CommittedFrame] {
      (frames, initial) = ([], Self.read(scrollView))
      let acts = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      let obs = CFRunLoopObserverCreateWithHandler(nil, acts, true, 2_500_000) { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          let frm = Self.read(self.scrollView)
          if frm != self.frames.last ?? self.initial { self.frames.append(frm) }
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
      defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), obs, .commonModes) }
      try drive()
      return frames
    }
    private static func read(_ scrollView: NSScrollView) -> CommittedFrame {
      let (viewport, doc) = (scrollView.contentView.bounds, scrollView.documentView)
      var (lines, pending): ([CommittedFrame.Line], [NSView]) = ([], doc.map { [$0] } ?? [])
      while let view = pending.popLast() {
        pending.append(contentsOf: view.subviews)
        if let text = view as? MessageTextKitView, let layout = text.textLayoutManager,
          let str = (layout.textContentManager as? NSTextContentStorage)?.attributedString
        {
          lines += paragraphs(layout, str, false).compactMap {
            let rect = text.convert($0.frame, to: doc)
            return rect.intersects(viewport) ? .init(text: $0.text, frame: rect) : nil
          }
        } else if let drawn = view as? MessageTextRasterView, drawn.drawnText != nil {
          let (storage, layout) = (NSTextContentStorage(), NSTextLayoutManager())
          let container = NSTextContainer(size: dim(drawn.raster.width, 10_000_000))
          storage.addTextLayoutManager(layout)
          (container.lineFragmentPadding, layout.textContainer) = (0, container)
          storage.textStorage?.setAttributedString(drawn.document.text)
          lines += paragraphs(layout, drawn.document.text, true).compactMap {
            let rect = drawn.convert($0.frame.offsetBy(dx: 0, dy: drawn.raster.topInset), to: doc)
            return rect.intersects(viewport) ? .init(text: $0.text, frame: rect) : nil
          }
        } else if let field = view as? NSTextField {
          let rect = field.frameIn(doc)
          if rect.intersects(viewport) { lines.append(.init(text: field.stringValue, frame: rect)) }
        }
      }
      lines.sort { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
      return .init(viewport: viewport, bottomInset: scrollView.contentInsets.bottom, lines: lines)
    }
    private static func paragraphs(
      _ layout: NSTextLayoutManager, _ string: NSAttributedString, _ ensuresLayout: Bool
    ) -> [CommittedFrame.Line] {
      guard let content = layout.textContentManager else { return [] }
      var lines: [CommittedFrame.Line] = []
      _ = layout.enumerateTextLayoutFragments(
        from: layout.documentRange.location, options: ensuresLayout ? [.ensuresLayout] : []
      ) { frag in
        guard let range = frag.textElement?.elementRange else { return true }
        let start = content.offset(from: content.documentRange.location, to: range.location)
        let text = string.messageCopyText(
          in: rng(start, content.offset(from: range.location, to: range.endLocation))
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty,
          let bnd = frag.textLineFragments.map(\.typographicBounds).reduce(
            CGRect?.none, { $0?.union($1) ?? $1 })
        {
          let org = frag.layoutFragmentFrame
          lines.append(.init(text: text, frame: bnd.offsetBy(dx: org.minX, dy: org.minY)))
        }
        return true
      }
      return lines
    }
  }
#endif
