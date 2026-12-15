#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Transcript tool steps", .serialized)
  @MainActor
  struct TranscriptToolStepTests {
    private typealias Fixture = TranscriptFixture

    private func headers(_ screen: OffscreenWindow<NSView>) -> [TranscriptTableShellHeader] {
      screen.allViews.compactMap { $0 as? TranscriptTableShellHeader }.filter {
        !$0.isHiddenOrHasHiddenAncestor
      }
    }

    private func commands(_ screen: OffscreenWindow<NSView>) -> [String] {
      headers(screen).map(\.command.stringValue)
    }

    @Test("A tool step opens to its input and output, and closes again")
    func stepOpensAndCloses() async throws {
      let entry = ToolEntry(
        call: Fixture.toolCall(
          "call",
          details: [DetailSection(id: "arguments", title: "Input", text: "ls", isCode: true)]),
        result: Fixture.toolResult("result", callID: "call", output: "file.txt"))
      let screen = transcriptScreen({ context in ToolRowView(entry: entry).makeView(in: context) })
      defer { screen.close() }
      let closedControls = screen.controlFrames.count
      let header = try #require(headers(screen).first)
      #expect(header.command.stringValue == "Bash")
      let height = header.idealHeight
      #expect(try !screen.shows("file.txt"))

      try screen.clickControl(at: 0)
      #expect(try screen.shows("file.txt"))
      #expect(header.expanded && header.idealHeight > height)
      let inputs = screen.allViews.compactMap { ($0 as? MacCodeBlock.Panel)?.textView.string }
      #expect(inputs.contains("ls"))
      #expect(screen.controlFrames.count > closedControls)

      try screen.clickControl(at: 0)
      // The output's scroller leaves with the closing step's transition, after the click's pass.
      #expect(try await screen.waitUntil { try !screen.shows("file.txt") })
      #expect(screen.controlFrames.count == closedControls)
    }

    @Test("A finished call with no result says so; a running one doesn't")
    func noOutput() throws {
      let finished = transcriptScreen(
        { context in
          ToolRowView(entry: ToolEntry(call: Fixture.toolCall("call"), result: nil)).makeView(
            in: context)
        })
      defer { finished.close() }
      try finished.clickControl(at: 0)
      #expect(try finished.shows("No output recorded."))

      let running = transcriptScreen(
        { context in
          ToolRowView(
            entry: ToolEntry(call: Fixture.toolCall("call", status: "running"), result: nil)
          ).makeView(in: context)
        })
      defer { running.close() }
      try running.clickControl(at: 0)
      #expect(try !running.shows("No output recorded."))
    }

    @Test("Several calls fold under one summary once settled, open while one runs")
    func groupFolds() throws {
      let settled = [
        ToolEntry(call: Fixture.toolCall("a", title: "Read"), result: nil),
        ToolEntry(call: Fixture.toolCall("b", title: "Bash"), result: nil),
      ]
      let screen = transcriptScreen({ context in
        ToolGroupView(entries: settled).makeView(in: context)
      })
      defer { screen.close() }
      #expect(commands(screen) == ["Ran 1 shell command, read 1 file"])
      #expect(!commands(screen).contains("Read"))
      try screen.clickControl(at: 0)
      #expect(commands(screen).contains("Read"))
      #expect(commands(screen).contains("Bash"))
      try screen.clickControl(at: 0)
      #expect(!commands(screen).contains("Bash"))

      let running = transcriptScreen(
        { context in
          ToolGroupView(entries: [
            settled[0], ToolEntry(call: Fixture.toolCall("c", status: "running"), result: nil),
          ]).makeView(in: context)
        })
      defer { running.close() }
      #expect(commands(running).contains("Working with 2 tools"))
      #expect(commands(running).contains("Bash"))
    }

    @Test("A settled group with failures counts them")
    func groupFailures() throws {
      let screen = transcriptScreen(
        { context in
          ToolGroupView(entries: [
            ToolEntry(call: Fixture.toolCall("a", isFailure: true), result: nil),
            ToolEntry(call: Fixture.toolCall("b"), result: nil),
          ]).makeView(in: context)
        })
      defer { screen.close() }
      let summary = try #require(headers(screen).first)
      #expect(summary.toggle.accessibilityHelp()?.contains("1 failed") == true)
    }
  }
#endif
