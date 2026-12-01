import CoreFoundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

@Suite("Message navigation")
struct TranscriptNavigationTests {
  private let order = ["u1", "a1", "u2", "a2", "u3", "a3"]
  private let users: Set = ["u1", "u2", "u3"]

  private func target(_ direction: TranscriptNavigation.Direction, visible: Set<String>)
    -> String?
  {
    TranscriptNavigation.target(
      direction, in: order, from: order.firstIndex(where: visible.contains),
      isUserMessage: users.contains)
  }

  @Test("previous and next move from the top row on screen, in transcript order")
  func steps() {
    // Visibility comes in any order; the top row is the first in transcript order.
    #expect(target(.previous, visible: ["a3", "a2", "u3"]) == "u2")
    #expect(target(.next, visible: ["a3", "a2", "u3"]) == "u3")
    #expect(target(.previous, visible: ["u2", "a2"]) == "u1")
    #expect(target(.next, visible: ["u2", "a2"]) == "u3")
  }

  @Test("Long transcripts only visit the rows between the viewport and the adjacent message")
  func adjacentRows() {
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
    visited.removeAll()
    #expect(
      TranscriptNavigation.target(.next, in: history, from: 9_997, isUserMessage: isUser) == 10_000)
    #expect(visited == [9_998, 9_999, 10_000])
  }

  @Test("Native message navigation starts at the visible row, including after a history prepend")
  @MainActor func visibleMessageSteps() throws {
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
      let stale = model.rows.endIndex..<(model.rows.endIndex + 4)
      #expect(model.rows.userMessage(.previous, from: stale) == "u8")
      #expect(model.rows.userMessage(.next, from: stale) == nil)
      #expect(model.rows.userMessage(.next, from: 1..<1) == nil)
    }
  }

  @Test("the ends of the loaded transcript have nothing further")
  func ends() {
    #expect(target(.previous, visible: ["u1", "a1"]) == nil)
    #expect(target(.next, visible: ["a3"]) == nil)
  }

  @Test("with nothing known on screen, previous goes to the newest user message")
  func unknownPosition() {
    #expect(target(.previous, visible: []) == "u3")
    #expect(target(.next, visible: ["transcript-bottom"]) == nil)
  }

  @Test("navigating to an earlier message stops following new output")
  func readEarlier() {
    var follow = TranscriptFollow()
    follow.readEarlier()
    #expect(follow.showsJumpToLatest)
    #expect(!follow.layoutGrew())
    let scrolls = follow.contentChanged()
    #expect(!scrolls)
    #expect(follow.hasUnseenOutput)
  }
}

/// The "Jump to top" pill's response to the reader's scrolling.
struct ScrollTopRevealTests {
  @Test("scrolling up away from the top reveals the pill; scrolling down hides it")
  func scrollingUpRevealsAndDownHides() {
    #expect(ScrollTopReveal.change(delta: -20, isAtTop: false, isRevealed: false) == .reveal)
    #expect(ScrollTopReveal.change(delta: 20, isAtTop: false, isRevealed: true) == .hide)
    #expect(ScrollTopReveal.change(delta: 20, isAtTop: false, isRevealed: false) == .unchanged)
  }

  @Test("at the top, or for a sub-point jitter, nothing changes")
  func topAndJitterLeaveThePill() {
    #expect(ScrollTopReveal.change(delta: -20, isAtTop: true, isRevealed: false) == .unchanged)
    #expect(ScrollTopReveal.change(delta: -0.5, isAtTop: false, isRevealed: false) == .unchanged)
    #expect(ScrollTopReveal.change(delta: 0.5, isAtTop: false, isRevealed: true) == .unchanged)
  }

  @Test("a few points of re-measured rows at the top do not leave it")
  func theTopHasHysteresis() {
    #expect(ScrollTopReveal.isAtTop(0, wasAtTop: false))
    #expect(!ScrollTopReveal.isAtTop(4, wasAtTop: false))
    #expect(ScrollTopReveal.isAtTop(4, wasAtTop: true))
    #expect(!ScrollTopReveal.isAtTop(9, wasAtTop: true))
    // Rows re-measured back and forth across the edge settle instead of flipping each pass.
    var atTop = true
    for offset: CGFloat in [0, 6, 0, 7, 2, 5] {
      atTop = ScrollTopReveal.isAtTop(offset, wasAtTop: atTop)
      #expect(atTop)
    }
  }
}

/// Width measurers whose answer changes the width they measure settle instead of flipping on
/// every layout pass.
struct LayoutThresholdHysteresisTests {
  @Test("a compact layout grows past the threshold by the slack before it is regular")
  func theWidthClassHasSlack() {
    #expect(LayoutWidth.measuring(559, compactBelow: 560, previous: .regular) == .compact)
    #expect(LayoutWidth.measuring(560, compactBelow: 560, previous: .regular) == .regular)
    #expect(LayoutWidth.measuring(570, compactBelow: 560, previous: .compact) == .compact)
    #expect(
      LayoutWidth.measuring(560 + LayoutWidth.regularSlack, compactBelow: 560, previous: .compact)
        == .regular)
    // A scroll bar showing and hiding across the threshold settles on one class.
    var width = LayoutWidth.regular
    for measured: CGFloat in [559, 574, 559, 574] {
      width = LayoutWidth.measuring(measured, compactBelow: 560, previous: width)
      #expect(width == .compact)
    }
  }
}
