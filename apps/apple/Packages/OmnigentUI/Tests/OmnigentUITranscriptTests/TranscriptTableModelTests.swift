import enum OmnigentCoreFFI.ActivityKind
import enum OmnigentCoreFFI.RowRole
import enum OmnigentCoreFFI.TurnStatus
import struct OmnigentCoreFFI.Activity
import struct OmnigentCoreFFI.EventSection
import struct OmnigentCoreFFI.SessionHeader
import CoreFoundation
import Foundation
import Observation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

/// The table transcript's rows, heights, incremental offsets, pacer and message navigation.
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

  @Test("A row is measured once per content version and width, and forgets heights when removed")
  func heightsPerVersionAndWidth() throws {
    var model = TranscriptTableModel()
    var conversation = state(turns: 2)
    _ = model.replaceRows(rows(conversation))
    #expect(model.setWidth(600) == true)
    let answer = try #require(model.index(of: "a1"))
    #expect(model.needsMeasure(at: answer))
    let estimate = model.provideHeight(at: answer)

    #expect(model.record(estimate + 80, at: answer) == true)
    #expect(!model.needsMeasure(at: answer) && model.height(at: answer) == estimate + 80)
    _ = model.provideHeight(at: answer)
    #expect(model.record(estimate + 80, at: answer) == false)

    conversation.rows[3].text += "\n\nOne more paragraph"
    let previousOrder = model.ids
    let change = model.replaceRows(rows(conversation))
    let keptOrder = previousOrder.withUnsafeBufferPointer { previous in
      model.ids.withUnsafeBufferPointer {
        Int(bitPattern: $0.baseAddress) == Int(bitPattern: previous.baseAddress)
      }
    }
    #expect(keptOrder && change.changed == [answer] && change.inserted.isEmpty && change.removed.isEmpty)
    #expect(model.needsMeasure(at: answer) && model.height(at: answer) == estimate + 80)

    let question = try #require(model.index(of: "u1"))
    model.record(40, at: question)
    #expect(!model.setWidth(600.2) && model.setWidth(480) && model.needsMeasure(at: question))

    model.invalidateHeights()
    #expect(model.rows.indices.allSatisfy { model.needsMeasure(at: $0) })

    _ = model.replaceRows(rows(state(turns: 1, startingAt: 1)))
    #expect(model.index(of: "a0") == nil && model.heights.measurement(of: "a0") == nil)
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
    #expect(change.changed.contains(try #require(model.index(of: "a3"))) && !change.orderChanged)
    conversation.rows[1].text += " Corrected."
    let corrected = snapshot()
    #expect(corrected.history !== history)
    let changed = model.replaceRows(corrected)
    #expect(changed.changed.contains(try #require(model.index(of: "a0"))))
  }

  @Test("A newly loaded tool call pairs with a result in retained turns, and partial first turns fold")
  func pageCrossingAndPartialTurns() throws {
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

    let full = TranscriptBenchmarks.rows(turns: 8)
    var partial = TranscriptBenchmarks.conversation(Array(full.dropFirst(6)), running: false)
    partial.turnDurations = ["r1": 22, "r2": 6, "r4": 10]
    let partialMemo = TranscriptLayoutMemo()
    let first = partialMemo.tableRows(for: partial, isCLI: false, offersOlder: true)
    let prior = try #require(first.history)
    var model = TranscriptTableModel()
    _ = model.replaceRows(first)
    partial.rows = full
    let paged = partialMemo.tableRows(for: partial, isCLI: false, offersOlder: true)
    #expect(paged.history?.retained?.identity === prior.identity)
    #expect(model.replaceRows(paged).orderChanged)
  }

  @Test("Rows match by id from both ends, and calibrated estimates keep previously given heights")
  func changesByIDAndEstimates() throws {
    var model = TranscriptTableModel()
    _ = model.replaceRows(rows(state(turns: 3, startingAt: 5)))
    let paged = model.replaceRows(rows(state(turns: 5, startingAt: 3)))
    #expect(paged.removed == 1..<1 && paged.inserted == 1..<5)
    var grown = state(turns: 6, startingAt: 3)
    grown.rows.removeLast()
    let appended = model.replaceRows(rows(grown))
    #expect(appended.removed.isEmpty && appended.inserted == 11..<12)

    var estimated = TranscriptTableModel()
    _ = estimated.replaceRows(rows(state(turns: 3)))
    _ = estimated.setWidth(600)
    let far = try #require(estimated.index(of: "a0"))
    let given = estimated.givenHeight(at: far)
    let near = try #require(estimated.index(of: "a2"))
    estimated.record(estimated.height(at: near) * 3, at: near)
    #expect(estimated.height(at: far) > given * 2 && estimated.provideHeight(at: far) == given)
  }

  @Test("Row offsets update sparsely and preserve boundaries across structural edits")
  func rowOffsetsAndStructuralEdits() {
    var offsets = TranscriptRowOffsets()
    var heights = (0..<1025).map { CGFloat($0 % 17 + 1) * 0.5 }
    offsets.rebuild(count: heights.count) { heights[$0] }
    let changed = IndexSet([0, 3, 127, 512, heights.count - 1])
    for index in changed { heights[index] = index.isMultiple(of: 2) ? 0.5 : 29 }
    var reads: [Int] = []
    offsets.update(changed) {
      reads.append($0)
      return heights[$0]
    }
    #expect(reads == Array(changed))

    func replace(_ removed: Range<Int>, count: Int) {
      let inserted = removed.lowerBound..<(removed.lowerBound + count)
      heights.replaceSubrange(removed, with: inserted.map { CGFloat($0 % 29 + 1) * 0.5 })
      var replaceReads: [Int] = []
      offsets.replace(removed, with: inserted) {
        replaceReads.append($0)
        return heights[$0]
      }
      #expect(replaceReads == Array(inserted))
      var top: CGFloat = 0
      for index in heights.indices {
        #expect(offsets.height(of: index) == heights[index] && offsets.top(of: index) == top)
        top += heights[index]
      }
      #expect(offsets.contentHeight == top)
    }
    replace(1024..<1024, count: 4)
    replace(3..<3, count: 50)
    replace(500..<505, count: 2)
    replace(0..<heights.count, count: 0)
    replace(0..<0, count: 3)
  }

  @Test("Row index lookup and turn rail active turn survive prepends and edits")
  func shiftingRowPositionsAndActiveTurn() {
    var index = TranscriptRowIndex()
    var expected: [String] = []
    func edit(_ removed: Range<Int>, _ inserted: [String]) {
      index.replace(removed, with: inserted)
      expected.replaceSubrange(removed, with: inserted)
      #expect(index.ids == expected)
      for id in Set(expected) {
        #expect(index.index(of: id) == expected.lastIndex(of: id))
      }
    }
    edit(0..<0, ["header", "a", "b", "c", "d", "footer"])
    edit(1..<1, ["earlier", "page"])
    edit(1..<2, ["merged", "older"])
    edit(2..<6, [])
    edit(0..<expected.count, [])
    edit(0..<0, ["a"])

    let rail = TurnRailModel()
    var rowIndex = TranscriptRowIndex()
    let turns = ["early", "first", "later"]
    rail.setTurns(turns.map { TranscriptTurn(id: $0, text: $0) })
    rowIndex.replace(
      0..<0, with: ["header", "first"] + (0..<40).map { "tool-\($0)" } + ["later", "footer"])
    rowIndex.replace(1..<1, with: ["early", "reply"])
    rail.setActive(in: rowIndex, visible: 7..<8)
    #expect(rail.activeID == "first")
  }

  @Test("Header and footer models decide when lightweight native cells can render them")
  func headerAndFooterNativeEligibility() {
    let section = EventSection(id: "plan", title: "Plan", summary: "")
    var hydrating = ConversationViewState(header: TranscriptFixture.header)
    hydrating.isHydrating = true
    let settledEmpty = ConversationViewState(header: TranscriptFixture.header)

    #expect(TranscriptTableHeader(history: .offersOlder).historyControl == .offersOlder)
    #expect(TranscriptTableHeader(history: .offersOlder).usesNativeHistoryCell)
    #expect(TranscriptTableHeader(history: .loading, plan: section).historyControl == nil)
    #expect(!TranscriptTableHeader(history: .none, superseded: section).usesNativeHistoryCell)
    #expect(TranscriptTableHeader(isCLI: false, history: .none, empty: hydrating).usesNativeHistoryCell)
    #expect(!TranscriptTableHeader(isCLI: true, history: .none, empty: hydrating).usesNativeHistoryCell)
    #expect(!TranscriptTableHeader(isCLI: false, history: .none, empty: settledEmpty).usesNativeHistoryCell)

    let active = TranscriptTableFooter.Working(isBlocked: false, startedAt: Date(timeIntervalSince1970: 10))
    let blocked = TranscriptTableFooter.Working(isBlocked: true, startedAt: nil)
    #expect(TranscriptTableFooter(isCLI: false, working: nil).usesNativeWorkingLine)
    #expect(TranscriptTableFooter(isCLI: false, working: active).usesNativeWorkingLine)
    #expect(!TranscriptTableFooter(isCLI: false, working: blocked).usesNativeWorkingLine)
    #expect(!TranscriptTableFooter(isCLI: true, working: active).usesNativeWorkingLine)
    #expect(TranscriptTableFooter(isCLI: true, working: active).standaloneCLIWorking == active)
    #expect(TranscriptTableFooter(isCLI: true, working: blocked).standaloneCLIWorking == nil)
    #expect(!TranscriptTableFooter(isCLI: false, working: active, turnFailure: "Failed").usesNativeWorkingLine)
    #expect(!TranscriptTableFooter(isCLI: false, startup: section).usesNativeWorkingLine)
  }

  @Test("Header history state transitions update only the header row and preserve row measurements")
  func headerHistoryTransitionsInModel() throws {
    let memo = TranscriptLayoutMemo()
    var conversation = state(turns: 3)
    conversation.hasMoreHistory = true
    var model = TranscriptTableModel()
    _ = model.replaceRows(memo.tableRows(for: conversation, isCLI: false, offersOlder: true))
    _ = model.setWidth(600)
    let answer = try #require(model.index(of: "a1"))
    model.record(142, at: answer)

    conversation.isLoadingHistory = true
    let loadingChange = model.replaceRows(
      memo.tableRows(for: conversation, isCLI: false, offersOlder: true))
    #expect(loadingChange.changed == [0] && !loadingChange.orderChanged)
    #expect(!model.needsMeasure(at: answer) && model.height(at: answer) == 142)

    conversation.isLoadingHistory = false
    conversation.hasMoreHistory = false
    let doneChange = model.replaceRows(
      memo.tableRows(for: conversation, isCLI: false, offersOlder: true))
    #expect(doneChange.changed == [0] && !doneChange.orderChanged)
    #expect(model.height(at: answer) == 142)
  }

  #if os(macOS)
    @Test("Accessible history skips chrome rows, substitutes mounted controls, and caches versioned labels")
    func accessibleHistoryCachesProxiesAndLabels() {
      var history = TranscriptAccessibleHistory<String>()
      var created: [String] = []
      func makeProxy(_ id: String) -> String {
        created.append(id)
        return "proxy:\(id)"
      }
      let initial = [
        TranscriptTableRow.headerID, "u1", "a1", "u2", TranscriptTableRow.footerID,
      ]
      let first = history.children(ids: initial, mounted: [2: ["live-a1"]], makeProxy: makeProxy)
      #expect(first == ["proxy:u1", "live-a1", "proxy:u2"])
      #expect(created == ["u1", "a1", "u2"])

      let prepended = [
        TranscriptTableRow.headerID, "u0", "u1", "a1", "u2", TranscriptTableRow.footerID,
      ]
      let second = history.children(ids: prepended, mounted: [3: ["live-a1"]], makeProxy: makeProxy)
      #expect(second == ["proxy:u0", "proxy:u1", "live-a1", "proxy:u2"])
      #expect(created == ["u1", "a1", "u2", "u0"])

      var reads = 0
      func readLabel(_ text: String) -> String? {
        reads += 1
        return text
      }
      #expect(history.label(for: "u1", version: 0, read: { readLabel("First") }) == "First")
      #expect(history.label(for: "u1", version: 0, read: { readLabel("Stale") }) == "First")
      #expect(reads == 1)
      #expect(history.label(for: "u1", version: 1, read: { readLabel("Updated") }) == "Updated")
      #expect(reads == 2)
      history.removed("u1")
      #expect(history.label(for: "u1", version: 0, read: { readLabel("Reinserted") }) == "Reinserted")
      #expect(reads == 3)
    }
  #endif
}

@Suite("Transcript rows paced while a reply streams")
struct TranscriptRowsPacerTests {
  @Observable
  final class Store {
    var rows: [Row] = []
    var revision: UInt64 = 0

    func append(_ text: String) {
      rows.append(Row(id: "r\(rows.count)", role: .assistant, text: text))
      revision += 1
    }
  }

  private static func reader(_ store: Store) -> LiveTranscriptRows {
    LiveTranscriptRows { (store.rows, store.revision) }
  }

  private static func settle() async throws {
    try await Task.sleep(for: .milliseconds(300))
  }

  private static func waitForPublished(_ pacer: TranscriptRowsPacer, _ count: Int) async throws {
    for _ in 0..<500 where pacer.published < count {
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  @Test("A burst of deltas reaches the transcript as one update with the latest rows")
  func coalescesBursts() async throws {
    let store = Store()
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40))
    #expect(pacer.rows(from: Self.reader(store)).revision == 0)
    for index in 0..<5 { store.append("delta \(index)") }
    try await Self.waitForPublished(pacer, 1)
    try await Self.settle()
    #expect(pacer.published == 1)
    let shown = pacer.rows(from: Self.reader(store))
    #expect(shown.revision == 5 && shown.rows.count == 5)
    store.append("later")
    try await Self.waitForPublished(pacer, 2)
    #expect(pacer.published == 2)
  }

  @Test("A completed prepend is shown immediately while later output and held pages stay paced")
  @MainActor
  func completedHistoryPage() async throws {
    let store = Store()
    let reader = Self.reader(store)
    let shown = TranscriptRowsPacer(interval: .seconds(60))
    store.append("first")
    _ = shown.rows(from: reader)
    func prepend(_ id: String) {
      store.rows.insert(Row(id: id, role: .user, text: id), at: 0)
      store.revision += 1
    }
    prepend("older")
    shown.showCompletedPage(from: reader)
    #expect(shown.published == 0)
    try await Self.waitForPublished(shown, 1)
    #expect(shown.rows(from: reader).rows.first?.id == "older" && shown.published == 1)

    shown.hold()
    prepend("held")
    shown.showCompletedPage(from: reader)
    #expect(shown.published == 1)
    shown.release()
    #expect(shown.rows(from: reader).rows.first?.id == "held")
  }

  @Test("Hidden and held transcripts catch up on reveal or release without extra ticks")
  func pausesWhileHiddenAndHeld() async throws {
    let store = Store()
    store.append("shown before")
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40))
    #expect(pacer.rows(from: Self.reader(store)).revision == 1)
    pacer.setShown(false)
    store.append("while hidden")
    try await Self.settle()
    #expect(pacer.published == 0)
    pacer.setShown(true)
    #expect(pacer.published == 1)
    #expect(
      pacer.rows(from: Self.reader(store)).rows.map(\.text) == ["shown before", "while hidden"])

    pacer.hold()
    store.append("held page")
    try await Self.settle()
    #expect(pacer.published == 1)
    pacer.release()
    #expect(pacer.published == 2 && pacer.rows(from: Self.reader(store)).revision == 3)
  }

  @Test("Switching sessions or detaching live rows drops stale updates")
  func switchesSessionAndDetaches() async throws {
    let pacer = TranscriptRowsPacer(interval: .milliseconds(10))
    let old = Store()
    old.append("first conversation")
    var state = ConversationViewState(header: TranscriptFixture.header)
    #expect(
      pacer.state(state, reading: Self.reader(old)).rows.map(\.text) == ["first conversation"])
    pacer.hold()
    old.append("old page")

    let new = Store()
    new.append("second conversation")
    state.header.id = "second"
    #expect(
      pacer.state(state, reading: Self.reader(new)).rows.map(\.text) == ["second conversation"])
    try await Self.settle()
    #expect(pacer.published == 0)
    new.append("new reply")
    try await Self.waitForPublished(pacer, 1)
    #expect(
      pacer.state(state, reading: Self.reader(new)).rows.map(\.text) == [
        "second conversation", "new reply",
      ])
    #expect(pacer.state(state, reading: nil).rows.isEmpty)
  }

  @Test("A first page of answers shows once their markdown is parsed; later rows do not wait")
  func firstPageWaitsForMarkdown() async throws {
    let store = Store()
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40), preparingLimit: .seconds(10))
    _ = pacer.rows(from: Self.reader(store))
    let texts = (0..<3).map { "First page answer \($0) with `code` \(UUID())" }
    for text in texts { store.append(text) }
    try await Self.waitForPublished(pacer, 1)
    #expect(pacer.published == 1 && !pacer.isPreparing)
    for text in texts { #expect(MarkdownCache.shared.contains(text)) }
    store.append("A later answer")
    try await Self.waitForPublished(pacer, 2)
    #expect(pacer.published == 2)
  }
}

@Suite("Message navigation and hysteresis")
struct TranscriptNavigationTests {
  @Test("previous and next step from the visible row across prepends without scanning the whole list")
  @MainActor
  func visibleMessageSteps() throws {
    let history = 1_000..<11_000
    var visited: [Int] = []
    let isUser = { (row: Int) in
      visited.append(row)
      return row.isMultiple(of: 5)
    }
    #expect(
      TranscriptNavigation.target(.previous, in: history, from: 9_997, isUserMessage: isUser)
        == 9_995)
    #expect(visited == [9_996, 9_995])

    var model = TranscriptTableModel()
    for start in [5, 3] {
      let state = ConversationViewState(
        header: TranscriptFixture.header,
        rows: TranscriptFixture.turns(9 - start, startingAt: start))
      _ = model.replaceRows(
        TranscriptLayoutMemo().tableRows(for: state, isCLI: false, offersOlder: true))
      let answer = try #require(model.index(of: "a6"))
      let visible = answer..<(answer + 2)
      #expect(model.rows.userMessage(.previous, from: visible) == "u6")
      #expect(model.rows.userMessage(.next, from: visible) == "u7")
    }
  }

  @Test("top reveal and width class hysteresis settle across small jitter")
  func scrollAndLayoutHysteresis() {
    #expect(ScrollTopReveal.change(delta: -20, isAtTop: false, isRevealed: false) == .reveal)
    #expect(ScrollTopReveal.change(delta: 20, isAtTop: false, isRevealed: true) == .hide)
    #expect(ScrollTopReveal.change(delta: -0.5, isAtTop: false, isRevealed: false) == .unchanged)
    var atTop = true
    for offset: CGFloat in [0, 6, 0, 7, 2, 5] {
      atTop = ScrollTopReveal.isAtTop(offset, wasAtTop: atTop)
      #expect(atTop)
    }
    var width = LayoutWidth.regular
    for measured: CGFloat in [559, 574, 559, 574] {
      width = LayoutWidth.measuring(measured, compactBelow: 560, previous: width)
      #expect(width == .compact)
    }
  }
}
