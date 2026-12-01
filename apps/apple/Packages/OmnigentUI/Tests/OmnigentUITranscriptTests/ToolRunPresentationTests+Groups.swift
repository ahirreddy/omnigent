#if os(macOS) || os(iOS)
  #if os(macOS)
    import AppKit
    import OmnigentViewTesting
    import SwiftUI
  #else
    import UIKit
  #endif
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension ToolRunPresentationTests {
    @MainActor
    private func reopenedToolGroup() throws -> TranscriptTableRow {
      let start = Date(timeIntervalSince1970: 10)
      var source = [
        TranscriptFixture.user("question"), TranscriptFixture.toolCall("read", title: "Read"),
        TranscriptFixture.toolResult("read-output", callID: "read"),
        TranscriptFixture.toolCall("search", title: "Grep"),
        TranscriptFixture.toolResult("search-output", callID: "search", isFailure: true),
      ]
      for index in source.indices {
        source[index].createdAt = start.addingTimeInterval(Double(index))
      }
      let state = ConversationViewState(header: TranscriptFixture.header, rows: source)
      let rows = TranscriptLayoutMemo().tableRows(for: state, isCLI: false, offersOlder: false)
      return try #require(rows.first { $0.toolGroup != nil })
    }

    @MainActor
    @Test(
      "A reopened group uses the ordinary tool header and only a watched summary shows elapsed time"
    )
    func reopenedGroupPresentation() throws {
      let row = try reopenedToolGroup()
      let group = try #require(row.toolGroup)
      #expect(group.entries.map(\.id) == ["read", "search"])
      #expect(row.toolExecution == nil && group.timing == nil)
      let summary = TranscriptTableRow(
        .segment(
          .init(
            segment: .item(.toolFragment(.summary(group.entries))), decorations: [:], duration: nil)
        ))
      #expect(summary.toolGroup?.timing?.label(at: .distantFuture) == "3.0s")
      let projection = TranscriptShellPresentation(summary: group.entries, running: false)
      #expect(projection.failureCount == "1 failed")
      #if os(macOS)
        #expect(TranscriptTableCellStyle.native.drawsNatively(row))
        #expect(!TranscriptTableCellStyle.hosted.drawsNatively(row))
      #endif
    }

    @MainActor
    @Test("A historical native group keeps its disclosure and child actions across reuse")
    func reopenedGroupDisclosure() throws {
      let row = try reopenedToolGroup()
      let disclosures = TranscriptDisclosures()
      let cell = TranscriptToolSummaryCell(
        style: .init(environment: .init()), disclosures: disclosures)
      #if os(macOS)
        let screen = OffscreenWindow(Color.clear, width: 280, height: 320)
        defer { screen.close() }
        cell.frame = screen.host.bounds
        screen.host.addSubview(cell)
      #endif
      cell.show(row, version: 0, width: 280)
      let closed = cell.idealHeight
      let toggle = cell.header.toggle
      #expect(cell.subviews.count == 1)
      #if os(macOS)
        #expect(toggle.accessibilityIdentifier() == "tool-group-toggle-read")
        #expect(cell.header.elapsed.stringValue.isEmpty)
        screen.settle()
        let center = CGPoint(x: toggle.bounds.midX, y: toggle.bounds.midY)
        let point = screen.host.convert(center, from: toggle)
        #expect(cell.hitTest(point) === toggle)
        toggle.performClick(nil)
      #else
        #expect(toggle.accessibilityIdentifier == "tool-group-toggle-read")
        toggle.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(disclosures.madeChoice("tools-read") == true)
      #expect(cell.idealHeight > closed && cell.subviews.count == 2)
      let other = TranscriptToolSummaryCell(style: cell.style, disclosures: disclosures)
      other.show(row, version: 0, width: 280)
      #expect(other.idealHeight > closed)
      #if os(macOS)
        cell.removeFromSuperview()
        other.frame = screen.host.bounds
        screen.host.addSubview(other)
        screen.settle()
        other.header.toggle.performClick(nil)
      #else
        other.header.toggle.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(disclosures.madeChoice("tools-read") == false && other.idealHeight == closed)
    }
  }
#endif
