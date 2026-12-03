#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  private func mount(_ view: NSView, width: CGFloat) -> OffscreenWindow<Color> {
    let screen = OffscreenWindow(Color.clear, width: width, height: 320)
    view.frame = screen.host.bounds
    screen.host.addSubview(view)
    return screen
  }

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

    private func row(_ fragment: ToolRunFragment) -> TranscriptTableRow {
      TranscriptTableRow(
        .segment(
          SegmentEntry(segment: .item(.toolFragment(fragment)), decorations: [:], duration: nil)))
    }

    @Test("Ordinary tool executions and their summaries select distinct native controls")
    func nativeShellEligibility() {
      let entry = ToolEntry(call: call("Bash", arguments: "{}"), result: nil)
      let live = row(.execution(entry))
      #expect(TranscriptTableCellStyle.native.drawsNatively(live))
      #expect(!TranscriptTableCellStyle.hosted.drawsNatively(live))
      let summary = row(.summary([entry]))
      #expect(TranscriptTableCellStyle.native.drawsNatively(summary))
      #expect(summary.toolExecution == nil && summary.toolGroup?.entries == [entry])
      #expect(!TranscriptTableCellStyle.hosted.drawsNatively(summary))
      #expect(
        TranscriptTableCellStyle.native.drawsNatively(
          row(.execution(ToolEntry(call: call("Read", arguments: "{}"), result: nil)))))
    }

    @Test("Older calls use a distinct native disclosure, timing and saved choice")
    func nativeOlderCalls() throws {
      var command = call("Bash", arguments: #"{"command":"pwd"}"#)
      let start = Date(timeIntervalSince1970: 1_700_000_000)
      command.createdAt = start
      var result = Row(id: "result", role: .tool, text: "Output")
      result.createdAt = start.addingTimeInterval(5)
      let item = ToolEntry(call: command, result: result)
      let saved = TranscriptDisclosures()
      let cell = TranscriptToolSummaryCell(
        style: TranscriptTableTextStyle(environment: .init()), disclosures: saved)
      let window = mount(cell, width: 320)
      defer { window.close() }
      let summary = row(.summary([item]))
      cell.show(summary, version: 0, width: 320)
      let closed = cell.idealHeight
      let button = cell.header.toggle
      #expect(cell.kind == .toolSummary && cell.subviews.count == 1)
      #expect(button.accessibilityIdentifier() == "tool-group-toggle-call")
      #expect(cell.header.elapsed.stringValue == "5.0s")
      button.performClick(nil)
      #expect(saved.madeChoice("tools-call") == true)
      #expect(cell.idealHeight > closed)
      command.id = "other"
      let other = ToolEntry(call: command, result: result)
      cell.show(row(.summary([other])), version: 0, width: 320)
      #expect(!cell.header.expanded && cell.subviews.count == 1)
      cell.show(summary, version: 0, width: 320)
      #expect(cell.header.expanded && cell.idealHeight > closed)
      button.performClick(nil)
      #expect(cell.subviews.count == 1 && cell.idealHeight == closed)
    }

    @Test(
      "Native shell executions keep their command, time and disclosure across completion and reuse")
    func nativeShellExecution() throws {
      var shell = call("Bash", arguments: #"{"command":"printf hello\npwd"}"#)
      shell.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
      shell.activity?.status = "in_progress"
      let entry = ToolEntry(call: shell, result: nil)
      let live = row(.execution(entry))
      let folds = TranscriptTableFolds()
      let cell = TranscriptTableShellCell(
        style: TranscriptTableTextStyle(environment: TranscriptTableEnvironment()), folds: folds)
      let window = mount(cell, width: 240)
      defer { window.close() }
      cell.show(live, version: 0, width: 240)
      let height = cell.idealHeight
      let button = cell.header.toggle
      #expect(cell.subviews.count == 1)
      #expect(!cell.header.expanded && cell.kind == .native(.tools))
      #expect(cell.header.command.stringValue == "$ printf hello")
      #expect(button.accessibilityLabel() == "$ printf hello +1 line")
      #expect(button.accessibilityHelp()?.contains("Running") == true)
      #expect(button.menu?.items.last?.isEnabled == false)

      var done = entry
      done.result = Row(
        id: "result", role: .tool, text: "hello",
        activity: Activity(kind: .toolResult, title: "Output"),
        createdAt: shell.createdAt?.addingTimeInterval(13))
      cell.show(row(.execution(done)), version: 1, width: 240)
      cell.header.layoutSubtreeIfNeeded()
      #expect(cell.header.elapsed.stringValue == "13s")
      #expect(
        cell.header.elapsed.frame.width > 0
          && cell.header.command.frame.maxX <= cell.header.elapsed.frame.minX)
      #expect(cell.idealHeight == height)
      #expect(button.accessibilityIdentifier() == "tool-toggle-call")
      #expect(button.accessibilityHelp()?.contains("Completed") == true)
      #expect(button.menu?.items.last?.isEnabled == true)
      button.performClick(nil)
      #expect(folds.isExpanded("tool-call", isLive: false))
      #expect(cell.header.expanded && cell.subviews.count == 2 && cell.idealHeight > height)
      #expect(button.accessibilityValue() as? String == "Expanded")

      shell.id = "second"
      let second = row(.execution(ToolEntry(call: shell, result: nil)))
      cell.show(second, version: 0, width: 240)
      #expect(!cell.header.expanded && cell.subviews.count == 1 && cell.idealHeight == height)
      #expect(button.accessibilityIdentifier() == "tool-toggle-second")
      cell.show(row(.execution(done)), version: 1, width: 240)
      #expect(cell.header.expanded)
      button.performClick(nil)
      #expect(!folds.isExpanded("tool-call", isLive: false))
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

    @Test("A compact tool row opens the workspace file independently of its disclosure")
    func openToolFile() throws {
      let relative = "Sources/Documentation/Release Notes.md"
      var opened: [WorkspaceFileTarget] = []
      let links = WorkspaceFileLinks(
        root: { "/work/sample" }, home: { nil },
        listFolder: { _ in
          Issue.record("A tool already supplies its exact file path")
          return WorkspaceFolderListing(files: [])
        }, open: { opened.append($0) })
      let entry = ToolEntry(
        call: call(
          "Read", arguments: #"{"file_path":"/work/sample/Sources/Documentation/Release Notes.md"}"#
        ),
        result: nil)
      let environment = TranscriptTableEnvironment()
      var values = EnvironmentValues()
      values.workspaceFileLinks = links
      environment.values = values
      let nativeFolds = TranscriptTableFolds()
      let native = TranscriptTableShellCell(
        style: .init(environment: environment), folds: nativeFolds)
      let window = mount(native, width: 240)
      defer { window.close() }
      native.show(self.row(.execution(entry)), version: 0, width: 240)
      let file = native.header.fileButton
      #expect(!file.isHidden && native.header.command.stringValue == "Read")
      #expect(file.accessibilityLabel() == "Open file \(relative)")
      file.performClick(nil)
      #expect(opened == [WorkspaceFileTarget(path: relative)])
      #expect(!nativeFolds.isExpanded(entry.disclosureKey, isLive: false))
      let other = ToolEntry(call: call("Grep", arguments: "{}"), result: nil)
      native.show(self.row(.execution(other)), version: 1, width: 240)
      #expect(file.isHidden)
      file.performClick(nil)
      #expect(opened.count == 1)
      opened.removeAll()
      let folds = TranscriptDisclosures()
      let row = ToolRowView(entry: entry).environment(\.workspaceFileLinks, links)
        .environment(\.transcriptDisclosures, folds)
      let rendered = try RenderSupport.render(row, width: 240, scheme: .light, layout: .regular)
      try RenderSupport.write(rendered, name: "tool-file-split")
      let screen = OffscreenWindow(row, width: 240, height: 180)
      defer { screen.close() }
      try #require(screen.controlFrames.count == 2)
      #expect(try screen.shows(relative))
      try screen.clickControl(at: 0)
      #expect(opened == [WorkspaceFileTarget(path: relative)])
      #expect(folds.madeChoice("tool-call") == nil)
      try screen.clickControl(at: 1)
      #expect(folds.madeChoice("tool-call") == true)
      #expect(opened.count == 1)
    }

    @Test("File tool links use current host access even on an already displayed row")
    func toolFileScope() throws {
      let allowed = EditedValue(true)
      var opened: [WorkspaceFileTarget] = []
      let links = WorkspaceFileLinks(
        root: { "/work/sample" }, home: { "/home/example" },
        canBrowseHost: { allowed.value }, listFolder: { _ in .init(files: []) },
        open: { opened.append($0) })
      let entry = ToolEntry(call: call("Read", arguments: "file_path: ~/notes.txt"), result: nil)
      let screen = OffscreenWindow(
        ToolRowView(entry: entry).environment(\.workspaceFileLinks, links))
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(opened == [WorkspaceFileTarget(path: "/home/example/notes.txt")])
      allowed.value = false
      screen.settle()
      #expect(screen.controlFrames.count == 1)
      try screen.clickControl(at: 0)
      #expect(opened.count == 1)
      #expect(links.toolFileTarget("~/notes.txt") == nil)
      #expect(links.toolFileTarget("../private/file.txt") == nil)
      #expect(links.toolFileTarget("partial-name\n[Truncated]") == nil)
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
  extension ToolRowTitleTests {
    @Test("Opening a shell result mounts a selectable code panel only for its expanded row")
    func expandedShellResult() throws {
      let output = (1...60).map { "line \($0)" }.joined(separator: "\n")
      let entry = ToolEntry(
        call: call("Bash", arguments: #"{"command":"pwd"}"#),
        result: Row(id: "result", role: .tool, text: output))
      let cell = TranscriptTableShellCell(style: .init(environment: .init()), folds: .init())
      let screen = mount(cell, width: 320)
      defer { screen.close() }
      cell.show(row(.execution(entry)), version: 0, width: 320)
      #expect(!screen.allViews.contains { $0 is MacBoundedCodeBlock.Panel })
      cell.layoutSubtreeIfNeeded()
      screen.settle()
      try screen.click(cell.header.toggle)
      try #require(cell.header.expanded)
      let panel = try #require(
        screen.allViews.compactMap { $0 as? MacBoundedCodeBlock.Panel }.first)
      #expect(panel.textView.string == output)
      #expect(
        panel.scroll.contentSize.height > 0
          && panel.textView.frame.height > panel.scroll.contentSize.height)
      try screen.click(cell.header.toggle)
      #expect(
        !cell.header.expanded && !screen.allViews.contains { $0 is MacBoundedCodeBlock.Panel })
    }

    @Test("Fields and Raw reuse the same picker, preserve output selection and restore the choice")
    func nativeDetailModes() throws {
      let arguments = #"{"command":"pwd","options":{"depth":2,"empty":null}}"#
      let output = "before\nafter"
      let command = call("Bash", arguments: arguments)
      var entry = ToolEntry(
        call: command,
        result: TranscriptFixture.toolResult("result", callID: "call", output: output))
      let environment = TranscriptTableEnvironment()
      let choices = TranscriptTableFolds()
      let cell = TranscriptTableShellCell(style: .init(environment: environment), folds: choices)
      let screen = mount(cell, width: 450)
      defer { screen.close() }
      cell.show(row(.execution(entry)), version: 0, width: 450)
      cell.layoutSubtreeIfNeeded()
      screen.settle()
      try screen.click(cell.header.toggle)
      let details = try #require(screen.allViews.compactMap { $0 as? MacToolDetails }.first)
      #expect(details.picker.selectedSegment == 0)
      #expect(
        screen.allViews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "null" })
      let document = try #require(
        screen.allViews.compactMap { $0 as? MacBoundedCodeBlock.Panel }.first)
      document.textView.setSelectedRange(NSRange(location: 1, length: 4))
      entry.result?.activity?.details[0].text += "\nnext"
      cell.show(row(.execution(entry)), version: 1, width: 280)
      screen.settle()
      #expect(document.textView.string == output + "\nnext")
      #expect(document.textView.selectedRange() == NSRange(location: 1, length: 4))
      #expect(!screen.allViews.contains { $0 is TranscriptTablePieceView<TranscriptShellDetails> })
      try screen.click(segment: 1, of: details.picker)
      #expect(choices.disclosures.madeChoice("tool-raw-call") == true)
      let raw = screen.allViews.compactMap { ($0 as? MacBoundedCodeBlock.Panel)?.textView.string }
      #expect(raw.contains(arguments) && raw.contains(output + "\nnext"))
      try screen.click(cell.header.toggle)
      try screen.click(cell.header.toggle)
      let reopened = try #require(screen.allViews.compactMap { $0 as? MacToolDetails }.first)
      #expect(reopened === details && reopened.picker.selectedSegment == 1)
      try screen.click(segment: 0, of: reopened.picker)
      #expect(choices.disclosures.madeChoice("tool-raw-call") == false)
      try checkDisabledRTL(reopened, entry: entry, environment: environment, screen: screen)
    }

    private func checkDisabledRTL(
      _ reopened: MacToolDetails, entry: ToolEntry, environment: TranscriptTableEnvironment,
      screen: OffscreenWindow<Color>
    ) throws {
      var values = EnvironmentValues()
      values.layoutDirection = .rightToLeft
      values.isEnabled = false
      environment.values = values
      reopened.show(entry, width: 450, styleSerial: 2)
      screen.settle()
      let labels = screen.allViews.compactMap { $0 as? NSTextField }
      let name = try #require(labels.first { $0.stringValue == "command" })
      let value = try #require(labels.first { $0.stringValue == "pwd" })
      #expect(name.convert(name.bounds, to: nil).minX >= value.convert(value.bounds, to: nil).maxX)
      let controls = try #require(screen.allViews.compactMap { $0 as? MessageCodeHeaderView }.first)
      #expect(!reopened.picker.isEnabled && !controls.wrapButton.isEnabled)
    }

    @Test("The native header paints the current command and timing alongside its disclosure")
    func headerMetadata() throws {
      let cell = TranscriptTableShellCell(
        style: .init(environment: .init()), folds: .init())
      let window = mount(cell, width: 240)
      defer { window.close() }
      func display(_ command: String, version: Int) throws -> Data {
        let entry = ToolEntry(
          call: call("Bash", arguments: "{\"command\":\"\(command)\"}"), result: nil)
        cell.show(row(.execution(entry)), version: version, width: 240)
        cell.layoutSubtreeIfNeeded()
        let header = cell.header
        #expect(header.subviews.count == 1 && header.subviews.contains(header.toggle))
        #expect(header.toggle.accessibilityLabel() == "$ \(command)")
        return try #require(RenderSupport.capture(header).image.tiffRepresentation)
      }
      let first = try display("pwd", version: 1)
      #expect(try display("who", version: 2) != first)
      let timed = try display("pwd", version: 3)
      cell.header.setDuration("13s")
      cell.header.layoutSubtreeIfNeeded()
      #expect(try RenderSupport.capture(cell.header).image.tiffRepresentation != timed)
    }
  }
#endif
