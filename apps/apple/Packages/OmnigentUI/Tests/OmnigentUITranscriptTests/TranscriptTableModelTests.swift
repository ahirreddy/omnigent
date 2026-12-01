import Foundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

/// The table transcript's rows and heights, without AppKit.
@Suite("Transcript table model")
@MainActor
struct TranscriptTableModelTests {
  private func rows(_ state: ConversationViewState) -> TranscriptTableRows {
    TranscriptLayoutMemo().tableRows(for: state, isCLI: false, offersOlder: true)
  }

  private func state(turns: Int, startingAt first: Int = 0) -> ConversationViewState {
    ConversationViewState(
      header: TranscriptFixture.header, rows: TranscriptFixture.turns(turns, startingAt: first))
  }

  @Test("A row is measured once per content version and width")
  func heightsPerVersionAndWidth() throws {
    var model = TranscriptTableModel()
    var conversation = state(turns: 2)
    _ = model.replaceRows(rows(conversation))
    let widened = model.setWidth(600)
    #expect(widened)
    let answer = try #require(model.index(of: "a1"))
    #expect(model.needsMeasure(at: answer))
    let estimate = model.provideHeight(at: answer)

    // The table was given the estimate, so a measured height that differs needs a note.
    let differs = model.record(estimate + 80, at: answer)
    #expect(differs)
    #expect(!model.needsMeasure(at: answer))
    #expect(model.height(at: answer) == estimate + 80)
    _ = model.provideHeight(at: answer)
    let differsAgain = model.record(estimate + 80, at: answer)
    #expect(!differsAgain)

    // New content under the same id: measured again, the old height standing in until then.
    conversation.rows[3].text += "\n\nOne more paragraph"
    let previousOrder = model.ids
    let change = model.replaceRows(rows(conversation))
    let keptOrder = previousOrder.withUnsafeBufferPointer { previous in
      model.ids.withUnsafeBufferPointer {
        Int(bitPattern: $0.baseAddress) == Int(bitPattern: previous.baseAddress)
      }
    }
    #expect(keptOrder, "A content update keeps the row order used by the turn rail")
    #expect(change.changed == [answer])
    #expect(change.inserted.isEmpty && change.removed.isEmpty)
    #expect(model.needsMeasure(at: answer))
    #expect(model.height(at: answer) == estimate + 80)
    let question = try #require(model.index(of: "u1"))
    model.record(40, at: question)

    // Another width: every row is measured again.
    let nudged = model.setWidth(600.2)
    #expect(!nudged)
    let narrowed = model.setWidth(480)
    #expect(narrowed)
    #expect(model.needsMeasure(at: question))
    #expect(model.height(at: question) == 40)
  }

  @Test(
    "The open turn reuses settled rows until a historical row changes", arguments: [false, true])
  func settledHistory(isCLI: Bool) throws {
    let memo = TranscriptLayoutMemo()
    var conversation = state(turns: 4)
    var model = TranscriptTableModel()
    func snapshot() -> TranscriptTableRows {
      memo.tableRows(for: conversation, isCLI: isCLI, offersOlder: true)
    }
    let initial = snapshot()
    let history = try #require(initial.history)
    _ = model.replaceRows(initial)
    conversation.rows[7].text += " More output."
    conversation.hasMoreHistory = true
    let streamed = snapshot()
    #expect(streamed.history === history)
    let change = model.replaceRows(streamed)
    #expect(change.changed.contains(0))
    #expect(change.changed.contains(try #require(model.index(of: "a3"))))
    #expect(!change.orderChanged)
    conversation.rows[1].text += " Corrected."
    let corrected = snapshot()
    #expect(corrected.history !== history)
    let changed = model.replaceRows(corrected)
    #expect(changed.changed.contains(try #require(model.index(of: "a0"))))
    #expect(
      Array(model.rows)
        == Array(
          TranscriptLayoutMemo().tableRows(for: conversation, isCLI: isCLI, offersOlder: true)))
  }

  @Test(
    "An older page folds the partial first turn and retains only matching complete turns",
    arguments: [false, true])
  func pageIntoPartialTurn(correctsOlderAnswer: Bool) throws {
    let full = TranscriptBenchmarks.rows(turns: 8)
    var conversation = TranscriptBenchmarks.conversation(Array(full.dropFirst(6)), running: false)
    let memo = TranscriptLayoutMemo()
    let first = memo.tableRows(for: conversation, isCLI: false, offersOlder: true)
    let prior = try #require(first.history)
    var model = TranscriptTableModel()
    _ = model.replaceRows(first)
    conversation.rows = full
    if correctsOlderAnswer { conversation.rows[15].text += " Corrected." }
    let page = memo.tableRows(for: conversation, isCLI: false, offersOlder: true)
    #expect((page.history?.retained?.identity === prior.identity) == !correctsOlderAnswer)
    #expect(
      Array(page)
        == Array(
          TranscriptLayoutMemo().tableRows(for: conversation, isCLI: false, offersOlder: true)))
    let change = model.replaceRows(page)
    #expect(change.orderChanged)
    let answer = try #require(model.index(of: "a4"))
    #expect(model.version(at: answer) == (correctsOlderAnswer ? 1 : 0))
  }

  @Test("A newly loaded tool call can still pair with a result in the retained turns")
  func pageCrossingToolCall() {
    let result = Row(
      id: "result", role: .tool, activity: Activity(kind: .toolResult, title: "read"),
      callId: "call")
    let call = Row(
      id: "request", role: .tool, activity: Activity(kind: .toolCall, title: "read"), callId: "call"
    )
    var conversation = state(turns: 3)
    conversation.rows.insert(result, at: 1)
    let memo = TranscriptLayoutMemo()
    _ = memo.tableRows(for: conversation, isCLI: false, offersOlder: true)
    conversation.rows.insert(
      contentsOf: [TranscriptFixture.user("earlier", "Read the file"), call], at: 0)
    let page = memo.tableRows(for: conversation, isCLI: false, offersOlder: true)
    #expect(page.history?.retained == nil)
    #expect(
      Array(page)
        == Array(
          TranscriptLayoutMemo().tableRows(for: conversation, isCLI: false, offersOlder: true)))
  }

  @Test("Rows are matched by id from both ends")
  func changesByID() {
    var model = TranscriptTableModel()
    _ = model.replaceRows(rows(state(turns: 3, startingAt: 5)))
    // A page of history lands above.
    let paged = model.replaceRows(rows(state(turns: 5, startingAt: 3)))
    #expect(paged.removed == 1..<1)
    #expect(paged.inserted == 1..<5)
    // A turn is added at the end; the footer and the last answer's actions stay.
    var grown = state(turns: 6, startingAt: 3)
    grown.rows.removeLast()
    let appended = model.replaceRows(rows(grown))
    #expect(appended.removed.isEmpty)
    #expect(appended.inserted == 11..<12)
  }

  @Test("Estimates follow the heights measured for their kind")
  func calibratedEstimates() throws {
    var model = TranscriptTableModel()
    _ = model.replaceRows(rows(state(turns: 3)))
    _ = model.setWidth(600)
    let first = try #require(model.index(of: "a0"))
    let second = try #require(model.index(of: "a1"))
    let estimate = model.height(at: second)
    model.record(model.height(at: first) * 2, at: first)
    #expect(abs(model.height(at: second) - estimate * 2) <= 1)
    #expect(model.needsMeasure(at: second))
  }

  @Test("A row keeps the height the list was given while its kind's estimates move")
  func givenHeightsStay() throws {
    var model = TranscriptTableModel()
    _ = model.replaceRows(rows(state(turns: 3)))
    _ = model.setWidth(600)
    let far = try #require(model.index(of: "a0"))
    let given = model.givenHeight(at: far)
    let near = try #require(model.index(of: "a2"))
    model.record(model.height(at: near) * 3, at: near)
    #expect(model.height(at: far) > given * 2)
    #expect(model.givenHeight(at: far) == given)
    #expect(model.provideHeight(at: far) == given)
    _ = model.setWidth(340)
    #expect(model.provideHeight(at: far) == model.height(at: far))
    model.record(given + 50, at: far)
    #expect(model.provideHeight(at: far) == given + 50)
    let fresh = try #require(model.index(of: "u0"))
    #expect(model.givenHeight(at: fresh) == model.height(at: fresh))
  }

  @Test("A new text size measures every row again, the old heights standing in")
  func heightsInvalidated() throws {
    var model = TranscriptTableModel()
    _ = model.replaceRows(rows(state(turns: 2)))
    _ = model.setWidth(600)
    for index in model.rows.indices { model.record(100, at: index) }
    let answer = try #require(model.index(of: "a1"))
    let version = model.version(at: answer)
    model.invalidateHeights()
    #expect(model.rows.indices.allSatisfy { model.needsMeasure(at: $0) })
    #expect(model.version(at: answer) == version + 1)
    #expect(model.height(at: answer) == 100)
  }

  @Test("Rows stack at their heights; a change lays out only the rows from it down")
  func rowOffsets() {
    var offsets = TranscriptRowOffsets()
    #expect(offsets.row(at: 10) == nil)
    #expect(offsets.rows(from: 0, to: 100).isEmpty)
    var heights: [CGFloat] = [10, 20, 30, 40]
    offsets.rebuild(count: heights.count) { heights[$0] }
    #expect(offsets.contentHeight == 100)
    #expect(offsets.top(of: 2) == 30)
    #expect(offsets.height(of: 3) == 40)
    #expect(offsets.row(at: -5) == 0)
    #expect(offsets.row(at: 30) == 2)
    #expect(offsets.row(at: 29.5) == 1)
    #expect(offsets.row(at: 500) == 3)
    #expect(offsets.rows(from: 15, to: 30) == 1..<2)
    #expect(offsets.rows(from: 15, to: 31) == 1..<3)
    #expect(offsets.rows(from: -50, to: 0).isEmpty)
    #expect(offsets.rows(from: 100, to: 200).isEmpty)
    #expect(offsets.rows(from: 90, to: 200) == 3..<4)
    heights[1] = 70
    offsets.update([1]) { heights[$0] }
    #expect(offsets.top(of: 1) == 10)
    #expect(offsets.top(of: 3) == 110)
    #expect(offsets.contentHeight == 150)
  }

  @Test("Rows that leave forget their heights")
  func removedRowsForget() throws {
    var model = TranscriptTableModel()
    _ = model.replaceRows(rows(state(turns: 2)))
    _ = model.setWidth(600)
    let answer = try #require(model.index(of: "a0"))
    model.record(300, at: answer)
    _ = model.replaceRows(rows(state(turns: 1, startingAt: 1)))
    #expect(model.index(of: "a0") == nil)
    #expect(model.heights.measurement(of: "a0") == nil)
    _ = model.replaceRows(rows(state(turns: 2)))
    let back = try #require(model.index(of: "a0"))
    #expect(model.needsMeasure(at: back))
  }

  @Test("The header and footer carry what they show, and only that")
  func headerAndFooter() {
    var conversation = state(turns: 1)
    conversation.hasMoreHistory = true
    conversation.header.status = .running
    let built = rows(conversation)
    #expect(built.first?.id == TranscriptTableRow.headerID)
    #expect(built.last?.id == TranscriptTableRow.footerID)
    guard case .header(let header) = built.first?.content,
      case .footer(let footer) = built.last?.content
    else {
      Issue.record("no header or footer")
      return
    }
    #expect(header.history == .offersOlder)
    #expect(header.empty == nil)
    #expect(footer.working?.isBlocked == false)
    #expect(footer.usesNativeWorkingLine)
    // A streamed delta changes the answer's row, not the footer's.
    var streamed = conversation
    streamed.rows[1].isStreaming = true
    streamed.rows[1].text += " more"
    streamed.revision += 1
    let next = rows(streamed)
    #expect(next.last?.content != built.last?.content)
    streamed.rows[1].text += " and more"
    #expect(rows(streamed).last?.content == next.last?.content)
  }
}

extension TranscriptTableModelTests {
  @Test("Native working and empty footers give way to requests, failures and CLI activity")
  func nativeWorkingFooters() {
    let active = TranscriptTableFooter.Working(isBlocked: false, startedAt: nil)
    #expect(TranscriptTableFooter().usesNativeWorkingLine)
    #expect(TranscriptTableFooter(isCLI: true).usesNativeWorkingLine)
    #expect(TranscriptTableFooter(working: active).usesNativeWorkingLine)
    for footer in [
      TranscriptTableFooter(isCLI: true, working: active),
      TranscriptTableFooter(decisions: state(turns: 0), working: active),
      TranscriptTableFooter(working: .init(isBlocked: true, startedAt: nil)),
      TranscriptTableFooter(startup: EventSection(id: "startup", title: "Starting", summary: "")),
      TranscriptTableFooter(working: active, turnFailure: "Failure"),
      TranscriptTableFooter(sessionError: "Disconnected"),
    ] {
      #expect(!footer.usesNativeWorkingLine)
    }
  }

  @Test(
    "The history row invalidates its cached height when the action, progress or chat style changes")
  func historyChanges() {
    var conversation = state(turns: 1)
    let memo = TranscriptLayoutMemo()
    var model = TranscriptTableModel()
    _ = model.setWidth(600)
    for (isCLI, history) in [
      (false, TranscriptTableHeader.History.offersOlder), (false, .loading), (false, .none),
      (true, .none), (true, .offersOlder), (true, .loading),
    ] {
      conversation.hasMoreHistory = history != .none
      conversation.isLoadingHistory = history == .loading
      let rows = memo.tableRows(for: conversation, isCLI: isCLI, offersOlder: true)
      let previous = model.rows.isEmpty ? nil : model.version(at: 0)
      _ = model.replaceRows(rows)
      guard case .header(let header) = model.rows[0].content else {
        Issue.record("Missing history header")
        return
      }
      #expect(header.historyControl == history && header.isCLI == isCLI)
      let section = EventSection(id: "plan", title: "Plan", summary: "")
      #expect(TranscriptTableHeader(history: history, plan: section).historyControl == nil)
      #expect(TranscriptTableHeader(history: history, superseded: section).historyControl == nil)
      #expect(TranscriptTableHeader(history: history, empty: conversation).historyControl == nil)
      if let previous { #expect(model.version(at: 0) != previous) }
      #expect(model.needsMeasure(at: 0))
      _ = model.record(64, at: 0)
      #expect(!model.needsMeasure(at: 0))
    }
  }

  @Test(
    "Resizing an unmeasured message preserves grapheme and blank-line heights and reflects edits",
    arguments: [false, true])
  func resizedEstimates(isCLI: Bool) throws {
    var model = TranscriptTableModel()
    let memo = TranscriptLayoutMemo()
    let text = String(repeating: "👩🏽‍💻", count: 45) + "\n\n"
    var conversation = ConversationViewState(
      header: TranscriptFixture.header, rows: [TranscriptFixture.answer("answer", text)])
    _ = model.replaceRows(memo.tableRows(for: conversation, isCLI: isCLI, offersOlder: false))
    let index = try #require(model.rows.firstIndex { $0.kind == .answer })
    _ = model.setWidth(214)
    #expect(model.provideHeight(at: index) == 156)
    _ = model.setWidth(760)
    #expect(model.provideHeight(at: index) == 116)

    for ending in ["\r\n", "\r"] {
      conversation.rows[0].text = String(repeating: "👩🏽‍💻", count: 45) + ending + ending
      _ = model.replaceRows(memo.tableRows(for: conversation, isCLI: isCLI, offersOlder: false))
      #expect(model.provideHeight(at: index) == 116)
      _ = model.setWidth(214)
      #expect(model.provideHeight(at: index) == 156)
      _ = model.setWidth(760)
    }

    conversation.rows[0].text = String(repeating: "界", count: 110)
    _ = model.replaceRows(memo.tableRows(for: conversation, isCLI: isCLI, offersOlder: false))
    #expect(model.provideHeight(at: index) == 96)
    _ = model.setWidth(214)
    #expect(model.provideHeight(at: index) == 176)
  }
}

extension TranscriptTableModelTests {
  @Test("Sparse changes read only measured heights and preserve every viewport boundary")
  func sparseRowHeights() {
    var offsets = TranscriptRowOffsets()
    var heights = (0..<4099).map { CGFloat($0 % 11 + 1) * 0.5 }
    offsets.rebuild(count: heights.count) { heights[$0] }
    let changed = IndexSet([0, 3, 127, 2048, heights.count - 1])
    for index in changed { heights[index] = index.isMultiple(of: 2) ? 0.5 : 29 }
    var reads: [Int] = []
    offsets.update(changed) {
      reads.append($0)
      return heights[$0]
    }
    #expect(reads == Array(changed))
    var top: CGFloat = 0
    for index in heights.indices {
      if offsets.top(of: index) != top || offsets.height(of: index) != heights[index]
        || offsets.rows(from: top, to: top + heights[index]) != index..<(index + 1)
      {
        Issue.record("Incorrect viewport boundary at row \(index)")
        return
      }
      top += heights[index]
    }
    #expect(offsets.top(of: heights.count) == top)
    #expect(offsets.contentHeight == top)
    offsets.rebuild(count: 0) { _ in 0 }
    #expect(offsets.contentHeight == 0)
    #expect(offsets.row(at: 0) == nil)
  }
}
