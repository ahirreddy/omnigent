#if os(macOS) || os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  @MainActor
  @Suite("Native Smart Routing")
  struct SmartRoutingCardTests {
    private let arguments = #"{"tasks":[{"title":"Find callers","agents":[{"agent":"reader"}]}]}"#
    private let output =
      #"{"recommendations":[{"title":"Find callers","agent":"reviewer","model":"claude-sonnet-4","rationale":"Trace every reference to the changed function before modifying its callers."}]}"#

    private func entry(_ id: String, output: String? = nil, judging: Bool = false) -> ToolEntry {
      ToolEntry(
        call: TranscriptFixture.toolCall(
          id, title: "sys_advise_models",
          status: judging ? "running" : "completed",
          details: [.init(id: "arguments", title: "Arguments", text: arguments, isCode: true)]),
        result: output.map { TranscriptFixture.toolResult(id + "-result", callID: id, output: $0) })
    }

    @Test("A routing call stays visible between the other tools in the mounted transcript")
    func visibleRoutingCall() async throws {
      let call = try #require(entry("route", judging: true).call)
      let result = try #require(entry("route", output: output).result)
      let rows = [
        TranscriptFixture.user("question"), TranscriptFixture.toolCall("read"),
        TranscriptFixture.toolResult("read-result", callID: "read"), call, result,
        TranscriptFixture.toolCall("list"),
        TranscriptFixture.toolResult("list-result", callID: "list"),
      ]
      let state = ConversationViewState(header: TranscriptFixture.header, rows: rows)
      let root = TableTranscriptView(
        state: state, liveRows: nil, actions: .init(), scrollToLatestRequest: 0)
      #if os(macOS)
        let window = transcriptScreen(root, width: 590, height: 640)
        defer { window.close() }
        try await letOpeningEnd(window)
        let list = try #require(
          TranscriptScrollDriver(screen: window).scrollView?.documentView as? NSTableView)
        let controller = try #require(list.delegate as? TranscriptTableController)
        let index = try #require(controller.model.index(of: "tool:route"))
        let card = try #require(controller.realizedCell(at: index) as? TranscriptRoutingCard)
      #else
        let window = try InProcessWindow(root, width: 360, height: 640)
        defer { window.close() }
        await window.settle(.milliseconds(300))
        let list = try #require(
          window.views(UICollectionView.self).first {
            $0.delegate is TranscriptCollectionController
          })
        let controller = try #require(list.delegate as? TranscriptCollectionController)
        let index = try #require(controller.model.index(of: "tool:route"))
        let card = try #require(controller.realizedHost(at: index) as? TranscriptRoutingCard)
        #expect(window.labels.contains("Show raw routing response"))
        #expect(window.labels.contains("claude-sonnet-4"))
      #endif
      #expect(controller.model.index(of: "tool-summary:read") == index - 1)
      #expect(controller.model.index(of: "tool-summary:list") == index + 1)
      #expect(card.face.tasks.count == 1 && card.face.tasks.first?.rationale?.isSelectable == true)
      #if os(macOS)
        try window.withAccessibilityTree {
          _ = try window.accessibilityElement("smart-routing-card")
          let element = try window.accessibilityElement("smart-routing-raw")
          let disclosure = try #require(element as? NSButtonCell)
          #expect(disclosure.accessibilityPerformPress())
          #expect(disclosure.accessibilityPerformPress())
        }
      #endif
    }

    @Test(
      "A routing decision retains its controls through judging, selection, raw disclosure and reuse"
    )
    func decisionAndRaw() throws {
      let disclosures = TranscriptDisclosures()
      let cell = TranscriptRoutingCard(style: .init(environment: .init()), disclosures: disclosures)
      #if os(macOS)
        let window = OffscreenWindow(Color.clear, width: 340, height: 600)
        window.host.addSubview(cell)
      #else
        let window = try InProcessWindow(view: cell, width: 340, height: 600)
      #endif
      defer { window.close() }

      func show(_ entry: ToolEntry, _ version: Int, width: CGFloat = 340) {
        let row = TranscriptTableRow(
          .segment(
            .init(
              segment: .item(.toolFragment(.execution(entry))), decorations: [:], duration: nil)))
        #expect(row.nativeToolKind == .smartRouting)
        cell.show(row, version: version, width: width)
      }
      show(entry("route", judging: true), 0)
      try checkJudgingHeader(cell) { show(entry("route", judging: true), 0, width: $0) }
      let task = try #require(cell.face.tasks.first)
      #expect(cell.face.toggle.isHidden && task.rationale == nil)
      show(entry("route", output: output), 1)
      #expect(cell.face.tasks.first === task && !cell.face.toggle.isHidden)
      let paragraph = try #require(task.rationale)
      #expect(paragraph.isSelectable)
      let closed = cell.idealHeight
      #if os(macOS)
        #expect(cell.face.toggle.accessibilityLabel() == "Show raw routing response")
        #expect(paragraph.stringValue.contains("every reference"))
        #expect(cell.face.toggle.accessibilityPerformPress())
      #else
        #expect(cell.face.toggle.accessibilityLabel == "Show raw routing response")
        paragraph.selectedRange = NSRange(location: 6, length: 5)
        cell.face.toggle.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(disclosures.madeChoice("routing-raw-route") == true && cell.idealHeight > closed)
      show(entry("route", output: output), 2, width: 200)
      #expect(cell.memberExpanded && cell.face.tasks.first === task && task.rationale === paragraph)
      #if os(iOS)
        #expect(paragraph.selectedRange == NSRange(location: 6, length: 5))
      #endif
      show(entry("other", output: "Router unavailable"), 0, width: 200)
      #expect(!cell.memberExpanded && cell.face.tasks.isEmpty)
      #expect(cell.face.unavailable?.isSelectable == true)
      show(entry("route", output: output), 3)
      #expect(cell.memberExpanded && cell.face.unavailable == nil)
    }

    private func checkJudgingHeader(_ cell: TranscriptRoutingCard, show: (CGFloat) -> Void) throws {
      #if os(macOS)
        let heading = try #require(cell.face.subviews.compactMap { $0 as? NSTextField }.first)
      #else
        let heading = try #require(cell.face.subviews.compactMap { $0 as? UILabel }.first)
      #endif
      let ordinaryHeader = heading.frame.height
      show(140)
      #expect(heading.frame.height > ordinaryHeader)
      show(340)
    }
  }
#endif
