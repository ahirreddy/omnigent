#if os(macOS) || os(iOS)
  #if os(macOS)
    import AppKit
    import OmnigentViewTesting
  #else
    import UIKit
  #endif
  import SwiftUI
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
    @Test("A native group reuses child controls and measures only the tool output the reader opens")
    func nativeGroupMembers() throws {
      let entries = try #require(try reopenedToolGroup().toolGroup).entries
      let disclosures = TranscriptDisclosures()
      let children = TranscriptToolGroupChildren(
        style: .init(environment: .init()), disclosures: disclosures)
      #if os(macOS)
        let screen = OffscreenWindow(Color.clear, width: 300, height: 360)
        defer { screen.close() }
        children.frame = screen.host.bounds
        screen.host.addSubview(children)
      #endif
      func show(_ entries: [ToolEntry], version: Int) {
        children.show(entries, group: .init(id: "group", version: version, width: 300), width: 300)
      }
      show(entries, version: 0)
      let first = try #require(children.cards.first as? TranscriptToolChildCard)
      let second = try #require(children.cards.last as? TranscriptToolChildCard)
      let height = children.idealHeight
      #expect(first.frame.maxY == second.frame.minY)
      #expect(first.header.frame.width == 300 - Theme.Spacing.large)
      #if os(macOS)
        #expect(first.header.elapsed.stringValue == entries[0].executionTime(at: .distantFuture))
        #expect(first.menu?.items.allSatisfy(\.isEnabled) == true)
        first.header.toggle.performClick(nil)
      #else
        let duration = try #require(entries[0].executionTime(at: .distantFuture))
        #expect(first.header.toggle.accessibilityValue?.contains(duration) == true)
        #expect(first.header.toggle.menu?.children.count == 2)
        first.header.toggle.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(disclosures.madeChoice("tool-read") == true)
      #expect(children.idealHeight > height)
      #expect(first.subviews.count == 2 && second.subviews.count == 1)
      #expect(first.frame.maxY == second.frame.minY)
      disclosures.choice("tool-read").isExpanded = false
      children.refreshDisclosures()
      #expect(children.idealHeight == height && first.subviews.count == 1)
      show(entries.reversed(), version: 1)
      #expect(children.cards.first === second && children.cards.last === first)
      #expect(second.frame.maxY == first.frame.minY)
      let rich = ToolEntry(call: TranscriptFixture.toolCall("route", title: "sys_advise_models"))
      show([entries[0], rich], version: 2)
      #expect(children.cards.first === first && children.cards.last is TranscriptRoutingCard)
      show(entries, version: 3)
      #expect(children.cards.count == 2 && children.idealHeight == height)
    }

    @MainActor
    @Test("A nested file control opens its current operand independently from its tool disclosure")
    func groupFileAction() throws {
      var opened: [WorkspaceFileTarget] = []
      let environment = TranscriptTableEnvironment()
      var values = EnvironmentValues()
      values.workspaceFileLinks = WorkspaceFileLinks(
        root: { "/work/sample" }, home: { nil }, listFolder: { _ in .init(files: []) },
        open: { opened.append($0) })
      environment.values = values
      let disclosures = TranscriptDisclosures()
      let children = TranscriptToolGroupChildren(
        style: .init(environment: environment), disclosures: disclosures)
      #if os(macOS)
        let screen = OffscreenWindow(Color.clear, width: 300, height: 160)
        defer { screen.close() }
        children.frame = screen.host.bounds
        screen.host.addSubview(children)
      #endif
      var entries = try #require(try reopenedToolGroup().toolGroup).entries
      let arguments = #"{"file_path":"/work/sample/source.swift"}"#
      entries[0].call = TranscriptFixture.toolCall(
        "read", title: "Read",
        details: [
          .init(id: "arguments", title: "Arguments", text: arguments, isCode: true)
        ])
      children.show(entries, group: .init(id: "group", version: 0, width: 300), width: 300)
      let card = try #require(children.cards.first as? TranscriptToolChildCard)
      let file = card.header.fileButton
      #expect(!file.isHidden)
      #if os(macOS)
        #expect(file.accessibilityIdentifier() == "tool-file-read")
        file.performClick(nil)
      #else
        #expect(file.accessibilityIdentifier == "tool-file-read")
        file.sendActions(for: .primaryActionTriggered)
      #endif
      #expect(opened == [WorkspaceFileTarget(path: "source.swift")])
      #expect(disclosures.madeChoice("tool-read") == nil)
      entries[0].call = TranscriptFixture.toolCall("read", title: "Grep")
      children.show(entries, group: .init(id: "group", version: 1, width: 300), width: 300)
      #expect(children.cards.first === card && file.isHidden)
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
      let children = try #require(
        cell.subviews.compactMap { $0 as? TranscriptToolGroupChildren }.first)
      #expect(children.cards.compactMap { $0.shown?.id } == ["read", "search"])
      #expect(children.cards.allSatisfy { $0.subviews.count == 1 })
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
