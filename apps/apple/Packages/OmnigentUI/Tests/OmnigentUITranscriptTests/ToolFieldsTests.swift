import Testing

@testable import OmnigentUIComponents

/// A tool call's JSON as the web's Fields view labels it.
@Suite("Transcript: tool fields")
struct ToolFieldsTests {
  @Test func anObjectBecomesLabeledFieldsInKeyOrder() {
    let fields = ToolFieldValue.fields(
      json: #"{"path":"a.swift","limit":20,"recursive":true,"note":null,"tags":["x","y"]}"#)
    #expect(fields.map(\.key) == ["limit", "note", "path", "recursive", "tags"])
    #expect(fields.first?.value == .scalar("20"))
    #expect(fields.dropFirst().first?.value == .empty)
    #expect(fields.dropFirst(3).first?.value == .scalar("true"))
    #expect(fields.last?.value == .scalar("x, y"))
  }

  @Test func nestingAndListsOfObjectsStayReadable() {
    let fields = ToolFieldValue.fields(json: #"{"options":{"depth":2},"items":[{"a":1}]}"#)
    guard case .code(let code) = fields.first?.value else {
      Issue.record("a list of objects shows as JSON")
      return
    }
    #expect(code.contains("\"a\" : 1"))
    #expect(fields.last?.value == .fields([ToolField(key: "depth", value: .scalar("2"))]))
  }

  @Test func onlyAnObjectThatFitsIsFields() {
    #expect(ToolFieldValue.fields(json: "plain text").isEmpty)
    #expect(ToolFieldValue.fields(json: "[1, 2]").isEmpty)
    let long = "{\"text\":\"" + String(repeating: "x", count: ToolFieldValue.fieldLimit) + "\"}"
    #expect(ToolFieldValue.fields(json: long).isEmpty)
  }
}

extension ToolFieldsTests {
  @Test func resultChoosesFieldsTextOrCompleteCode() {
    #expect(ToolFieldOutput("  ") == .empty)
    #expect(ToolFieldOutput(" {} ") == .text("{}"))
    #expect(
      ToolFieldOutput(" { \"count\": 1 } ") == .grid([ToolField(key: "count", value: .scalar("1"))])
    )
    let limit = String(repeating: "a", count: 200)
    #expect(ToolFieldOutput(" " + limit) == .text(limit))
    #expect(ToolFieldOutput(limit + "b ") == .code(limit + "b "))
    #expect(ToolFieldOutput(" line one\nline two\n") == .code(" line one\nline two\n"))
  }
}

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  @testable import OmnigentUITestSupport

  @MainActor
  extension ToolFieldsTests {
    private func toolScreen(defaults: UserDefaults) -> OffscreenWindow<AnyView> {
      let arguments = #"{"command":"pwd"}"#
      let output = (1...60).map { "output line \($0)" }.joined(separator: "\n")
      let rows: [Row] = [
        TranscriptFixture.user("user"),
        TranscriptFixture.toolCall(
          "call",
          details: [
            .init(id: "arguments", title: "Arguments", text: arguments, isCode: true)
          ]),
        TranscriptFixture.toolResult("result", callID: "call", output: output),
      ]
      let state = ConversationViewState(header: TranscriptFixture.header, rows: rows)
      return transcriptScreen(
        TableTranscriptView(
          state: state, liveRows: nil, actions: .init(), scrollToLatestRequest: 0
        )
        .defaultAppStorage(defaults),
        width: 620, height: 850)
    }

    @Test("The table resizes its real tool row through Fields, Raw and collapse")
    func detailTableHeight() async throws {
      let suite = "MacToolFields-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      defaults.set(false, forKey: codeBlockWordWrapKey)
      let screen = toolScreen(defaults: defaults)
      defer { screen.close() }
      try await letOpeningEnd(screen)
      let table = try #require(
        TranscriptScrollDriver(screen: screen).scrollView?.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      let index = try #require(
        controller.model.rows.firstIndex { $0.nativeToolKind != nil },
        "Native tool rows in \(controller.model.rows.map(\.id))")
      if let summary = controller.realizedCell(at: index) as? TranscriptToolSummaryCell {
        try screen.click(summary.header.toggle)
        try await letOpeningEnd(screen)
      }
      let shell = try #require(screen.allViews.compactMap { $0 as? TranscriptTableShellCell }.first)
      let closed = table.rect(ofRow: index).height
      shell.header.toggle.scrollToVisible(shell.header.toggle.bounds)
      screen.settle()
      try screen.click(shell.header.toggle)
      try await letOpeningEnd(screen)
      #expect(shell.header.expanded)
      let open = table.rect(ofRow: index).height
      #expect(open > closed + 100)
      let panel = try #require(
        screen.allViews.compactMap { $0 as? MacBoundedCodeBlock.Panel }.first)
      let controls = try #require(screen.allViews.compactMap { $0 as? MessageCodeHeaderView }.first)
      #expect(panel.scroll.hasHorizontalScroller)
      controls.wrapButton.scrollToVisible(controls.wrapButton.bounds)
      screen.settle()
      try screen.click(controls.wrapButton)
      try await letOpeningEnd(screen)
      #expect(defaults.bool(forKey: codeBlockWordWrapKey) && !panel.scroll.hasHorizontalScroller)
      let details = try #require(screen.allViews.compactMap { $0 as? MacToolDetails }.first)
      details.picker.scrollToVisible(details.picker.bounds)
      screen.settle()
      try screen.click(segment: 1, of: details.picker)
      try await letOpeningEnd(screen)
      #expect(details.picker.selectedSegment == 1)
      #expect(table.rect(ofRow: index).height > open)
      shell.header.toggle.scrollToVisible(shell.header.toggle.bounds)
      screen.settle()
      try screen.click(shell.header.toggle)
      try await letOpeningEnd(screen)
      #expect(!shell.header.expanded)
      #expect(abs(table.rect(ofRow: index).height - closed) <= 1)
    }

  }
#endif
