import Foundation
import Testing

@testable import OmnigentUIComponents

extension TranscriptTableModelTests {
  @Test(
    "An older page folds the partial first turn and retains only matching complete turns",
    arguments: [false, true], [false, true])
  func pageIntoPartialTurn(correctsOlderAnswer: Bool, isCLI: Bool) throws {
    let full = TranscriptBenchmarks.rows(turns: 8)
    var conversation = TranscriptBenchmarks.conversation(Array(full.dropFirst(6)), running: false)
    conversation.turnDurations = ["r1": 22, "r2": 6, "r4": 10]
    let memo = TranscriptLayoutMemo()
    let first = memo.tableRows(for: conversation, isCLI: isCLI, offersOlder: true)
    let prior = try #require(first.history)
    var model = TranscriptTableModel()
    _ = model.replaceRows(first)
    conversation.rows = full
    if correctsOlderAnswer { conversation.rows[15].text += " Corrected." }
    let page = memo.tableRows(for: conversation, isCLI: isCLI, offersOlder: true)
    #expect((page.history?.retained?.identity === prior.identity) == !correctsOlderAnswer)
    #expect(
      Array(page)
        == Array(
          TranscriptLayoutMemo().tableRows(for: conversation, isCLI: isCLI, offersOlder: true)))
    let change = model.replaceRows(page)
    #expect(change.orderChanged)
    let answer = try #require(model.index(of: "a4"))
    #expect(model.version(at: answer) == (correctsOlderAnswer ? 1 : 0))
  }

  @Test("A CLI history page refreshes timestamp labels after the reader's local day changes")
  func cliPageRefreshesDates() throws {
    let full = TranscriptBenchmarks.rows(turns: 8)
    var conversation = TranscriptBenchmarks.conversation(Array(full.dropFirst(6)), running: false)
    conversation.timestamps = ["a4": Date()]
    let memo = TranscriptLayoutMemo()
    let prior = memo.tableRows(for: conversation, isCLI: true, offersOlder: true)
    let history = try #require(prior.history)
    memo.prefix?.footerFormat = .init(at: Date.distantPast)
    conversation.rows = full
    let page = memo.tableRows(for: conversation, isCLI: true, offersOlder: true)
    #expect(page.history?.retained?.identity !== history.identity)
    #expect(
      Array(page)
        == Array(
          TranscriptLayoutMemo().tableRows(
            for: conversation, isCLI: true, offersOlder: true)))
  }
}
