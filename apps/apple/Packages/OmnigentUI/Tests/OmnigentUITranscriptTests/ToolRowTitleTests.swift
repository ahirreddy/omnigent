#if os(macOS)
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Tool rows show readable titles", .serialized)
  struct ToolRowTitleTests {
    private func call(_ tool: String, arguments: String) -> Row {
      Row(
        id: "call", role: .tool, text: "",
        activity: Activity(
          kind: .toolCall, title: tool, summary: arguments, status: "completed",
          details: [
            DetailSection(id: "arguments", title: "Arguments", text: arguments, isCode: true)
          ]
        ))
    }

    @Test("Three collapsed shell calls retain the script line count and elapsed time in a split")
    func narrowScriptSummary() throws {
      let command =
        "swift test --package-path packages/example-tools --filter LongRunningIntegrationTests --configuration release"
      func render(_ remaining: Int, _ duration: TimeInterval, width: CGFloat, firstLine: String)
        throws
        -> RenderSupport.Rendered
      {
        let script = ([firstLine] + Array(repeating: "pwd", count: remaining)).joined(
          separator: "\n")
        let arguments = try JSONEncoder().encode(["command": script])
        var execution = call(
          "Bash", arguments: try #require(String(data: arguments, encoding: .utf8)))
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        execution.createdAt = start
        let entries = ["first", "second", "third"].map { id in
          var row = execution
          row.id = id
          let result = Row(
            id: "\(id)-result", role: .tool, activity: Activity(kind: .toolResult, title: "Output"),
            createdAt: start.addingTimeInterval(duration))
          return ToolEntry(call: row, result: result)
        }
        let fragments = ToolRunPresentation.fragments(entries, showsTail: true)
        return try RenderSupport.render(
          VStack(spacing: 0) {
            ForEach(fragments, id: \.id) { fragment in ToolRunFragmentView(fragment: fragment) }
          }, width: width, scheme: .light, layout: .regular)
      }

      let short = try render(0, 13, width: 240, firstLine: "pwd")
      for width: CGFloat in [240, 880] {
        let base = try render(1, 13, width: width, firstLine: command)
        let more = try render(2, 13, width: width, firstLine: command)
        let later = try render(1, 48, width: width, firstLine: command)
        try RenderSupport.write(base, name: "tool-summaries-\(Int(width))")
        #expect([base, more, later].allSatisfy { $0.size.height == short.size.height })
        let original = try #require(base.image.tiffRepresentation)
        #expect(
          original != more.image.tiffRepresentation,
          "The line count must change the visible pixels at \(width) pt")
        #expect(
          original != later.image.tiffRepresentation,
          "The duration must change the visible pixels at \(width) pt")
      }
    }

    @Test("a row names the action, not the raw tool")
    func rowShowsTheTitle() throws {
      let cases = [
        ("turn_diff", "{}", "Turn diff", "turn_diff"),
        ("shell", #"{"command":"/bin/bash -lc ls"}"#, "$ ls", "shell"),
        ("apply_patch", #"{"changes":[{"path":"a.swift"}]}"#, "Edit a.swift", "apply_patch"),
      ]
      for (tool, arguments, title, raw) in cases {
        let entry = ToolEntry(call: call(tool, arguments: arguments), result: nil)
        let screen = OffscreenWindow(ToolRowView(entry: entry))
        defer { screen.close() }
        screen.settle()
        #expect(try screen.shows(title), "\(tool)")
        #expect(try !screen.shownText().contains(raw), "\(tool)")
      }
    }
  }
#endif
