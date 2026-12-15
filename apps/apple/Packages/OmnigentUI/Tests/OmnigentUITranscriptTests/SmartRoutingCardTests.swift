#if os(macOS) || os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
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
      let root = TranscriptView(
        state: state, liveRows: nil, actions: .init(), scrollToLatestRequest: 0)
      #if os(macOS)
        let window = transcriptScreen({ root.makeView(in: $0) }, width: 590, height: 640)
        defer { window.close() }
        try await letOpeningEnd(window)
        let list = try #require(
          TranscriptScrollDriver(screen: window).scrollView?.documentView as? NSTableView)
        let controller = try #require(list.delegate as? TranscriptTableController)
        let index = try #require(controller.model.index(of: "tool:route"))
        let card = try #require(controller.realizedCell(at: index) as? TranscriptRoutingCard)
      #else
        let window = try InProcessWindow(view: root.makeView(), width: 360, height: 640)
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
    func decisionAndRaw() async throws {
      let disclosures = TranscriptDisclosures()
      let cell = TranscriptRoutingCard(style: .init(environment: .init()), disclosures: disclosures)
      #if os(macOS)
        let window = OffscreenWindow(NSView(), width: 340, height: 600)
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
      try await checkRawResponse(cell, in: window) { source, version, width in
        show(entry("route", output: source), version, width: width)
      }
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

    #if os(macOS)
      private func checkRawResponse(
        _ cell: TranscriptRoutingCard, in window: OffscreenWindow<NSView>,
        show: (String, Int, CGFloat) -> Void
      ) async throws {
        let panel = try #require(
          cell.face.subviews.compactMap { $0 as? MacCodeBlock.Panel }.first)
        let text = panel.textView
        let header = try #require(panel.subviews.compactMap { $0 as? MessageCodeHeaderView }.first)
        #expect(text.string == output && text.isSelectable)
        #expect(header.downloadButton.accessibilityIdentifier() == "markdown.code.download")
        let selected = NSRange(location: 2, length: 15)
        text.setSelectedRange(selected)
        let updated = output + "\n"
        show(updated, 2, 260)
        cell.frame.size = CGSize(width: 260, height: cell.idealHeight)
        window.settle()
        #expect(cell.face.subviews.contains(panel) && text.selectedRange() == selected)
        #expect(text.string == updated)
        try window.click(header.copyButton)
        #expect(SystemSideEffects.pasteboard.string(forType: .string) == updated)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
          SystemSideEffects.answer(panel: .cancel)
          try? FileManager.default.removeItem(at: file)
        }
        SystemSideEffects.answer(panel: .OK, panelURL: file)
        try window.click(header.downloadButton)
        #expect(await window.waitUntil { FileManager.default.fileExists(atPath: file.path) })
        #expect(try String(contentsOf: file, encoding: .utf8) == updated)
        let environment = cell.style.environment
        var saved: [Bool] = []
        environment.saveToolCodeWrap = { saved.append($0) }
        try window.click(header.wrapButton)
        #expect(saved == [false])
        #expect(await window.waitUntil { panel.scroll.hasHorizontalScroller })
        environment.toolCodeWraps = true
        #expect(await window.waitUntil { !panel.scroll.hasHorizontalScroller && header.wrapsLines })
        #expect(text.selectedRange() == selected)
        #expect(cell.face.toggle.accessibilityPerformPress())
        #expect(!cell.face.subviews.contains(panel))
        #expect(cell.face.toggle.accessibilityPerformPress())
        #expect(cell.face.subviews.contains(panel) && text.selectedRange() == selected)
      }
    #else
      private func checkRawResponse(
        _ cell: TranscriptRoutingCard, in window: InProcessWindow,
        show: (String, Int, CGFloat) -> Void
      ) async throws {
        let panel = try #require(
          cell.face.subviews.compactMap { $0 as? MobileBoundedCodeBlock.Panel }.first)
        #expect(panel.text.text == output && panel.text.isSelectable)
        let selection = NSRange(location: 2, length: 15)
        panel.text.selectedRange = selection
        let updated = output + "\n"
        show(updated, 2, 260)
        await window.settle()
        #expect(cell.face.subviews.contains(panel) && panel.text.text == updated)
        #expect(panel.text.selectedRange == selection)
        cell.face.toggle.sendActions(for: .primaryActionTriggered)
        #expect(!cell.face.subviews.contains(panel))
        cell.face.toggle.sendActions(for: .primaryActionTriggered)
        #expect(cell.face.subviews.contains(panel) && panel.text.selectedRange == selection)
      }
    #endif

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
