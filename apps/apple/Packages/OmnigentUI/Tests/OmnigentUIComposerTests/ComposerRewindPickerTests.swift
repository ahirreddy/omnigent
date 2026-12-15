#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The `/rewind` picker: its states, search, choosing a prompt and loading older ones.
  @Suite("Composer: rewind picker", .serialized)
  @MainActor
  struct ComposerRewindPickerTests {
    private final class Log {
      var events: [String] = []
    }
    private let log = Log()

    private let prompts = [
      RewindPickerState.Prompt(id: "msg_3", text: "Add a test for the parser"),
      RewindPickerState.Prompt(id: "msg_2", text: ""),
      RewindPickerState.Prompt(id: "msg_1", text: "Fix the parser"),
    ]

    private func open(_ state: RewindPickerState) -> OffscreenWindow<NSView> {
      OffscreenWindow(sheet(state).makeView(in: .init()))
    }

    private func sheet(_ state: RewindPickerState) -> RewindPickerSheet {
      let log = log
      return RewindPickerSheet(
        state: state,
        actions: RewindPickerActions(
          choose: { log.events.append("choose:\($0)") },
          loadOlder: { log.events.append("older") },
          dismiss: { log.events.append("dismiss") }))
    }

    @Test("prompts list newest first under the web's heading, an attachment-only one by name")
    func lists() throws {
      let screen = open(RewindPickerState(phase: .loaded, prompts: prompts, older: .available))
      defer { screen.close() }
      #expect(try screen.shows("Continue from just before"))
      #expect(try screen.shows("Add a test for the parser"))
      #expect(try screen.shows("(attachment)"))
      #expect(try screen.shows("Load older prompts"))
    }

    @Test("loading, failure and an empty session each say so")
    func states() throws {
      let loading = open(RewindPickerState(phase: .loading))
      defer { loading.close() }
      #expect(try loading.shows("Loading prompts\u{2026}"))
      let failed = open(RewindPickerState(phase: .failed("Could not load prompts")))
      defer { failed.close() }
      #expect(try failed.shows("Could not load prompts"))
      let empty = open(RewindPickerState(phase: .loaded))
      defer { empty.close() }
      #expect(try empty.shows("No prompts to rewind to"))
      let olderFailed = open(
        RewindPickerState(phase: .loaded, prompts: prompts, older: .failed("Offline")))
      defer { olderFailed.close() }
      #expect(try olderFailed.shows("Offline \u{2014} try again"))
    }

    @Test("Return chooses the first prompt the search matches, and Esc cancels")
    func searchAndKeys() throws {
      let screen = open(RewindPickerState(phase: .loaded, prompts: prompts))
      defer { screen.close() }
      try screen.type("fi", intoField: 0)
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let row = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: false))
      try screen.type("x")
      #expect(table.view(atColumn: 0, row: 1, makeIfNecessary: false) === row)
      try screen.pressReturn()
      #expect(log.events == ["choose:msg_1"])
      #expect(try screen.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: []))
      #expect(log.events.last == "dismiss")
    }

    @Test("Paging keeps the reading position and buttons use the current prompt or retry action")
    func pagingAndSelection() async throws {
      var state = RewindPickerState(
        phase: .loaded, prompts: (0..<120).map { .init(id: "prompt-\($0)", text: "Prompt \($0)") },
        older: .available)
      let screen = open(state)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let clip = try #require(table.enclosingScrollView?.contentView)
      let row = 65
      table.scrollRowToVisible(row)
      screen.settle()
      func cell(_ index: Int) throws -> NSView {
        try #require(table.view(atColumn: 0, row: index, makeIfNecessary: false))
      }
      let visible = try cell(row)
      let origin = clip.bounds.origin
      state.prompts.append(.init(id: "last", text: "Last prompt"))
      sheet(state).update(try #require(screen.host.subviews.first), in: .init())
      screen.settle()
      #expect(table.numberOfRows == 123 && clip.bounds.origin == origin)
      #expect(try cell(row) === visible)
      state.prompts.append(.init(id: "oldest", text: "Oldest prompt"))
      state.older = .none
      sheet(state).update(try #require(screen.host.subviews.first), in: .init())
      screen.settle()
      #expect(table.numberOfRows == 123 && clip.bounds.origin == origin)
      #expect(try cell(row) === visible)
      #expect(visible.accessibilityLabel() == "Prompt 64")
      #expect(visible.accessibilityPerformPress())
      try screen.click(visible)
      #expect(screen.window.makeFirstResponder(table))
      table.selectRowIndexes([row], byExtendingSelection: false)
      try screen.pressReturn()
      #expect(log.events == Array(repeating: "choose:prompt-64", count: 3))
      let parked = clip.bounds.origin
      try screen.type("prom", intoField: 0)
      #expect(clip.bounds.origin == parked)
      #expect(try cell(row) === visible)
      try screen.type("missing")
      await screen.settleTasks()
      #expect(table.numberOfRows == 1)
      state.older = .loading
      sheet(state).update(try #require(screen.host.subviews.first), in: .init())
      screen.settle()
      #expect(try !cell(1).accessibilityPerformPress())
      state.older = .failed("Offline")
      sheet(state).update(try #require(screen.host.subviews.first), in: .init())
      screen.settle()
      #expect(try cell(1).accessibilityLabel() == "Offline — try again")
      #expect(try cell(1).accessibilityPerformPress())
      #expect(log.events.last == "older")
    }

    @Test("The search editor keeps its marked text when the picker changes phase")
    func searchComposition() throws {
      var state = RewindPickerState(phase: .loaded, prompts: prompts)
      let screen = open(state)
      defer { screen.close() }
      let field = try #require(screen.allViews.compactMap { $0 as? NSSearchField }.first)
      _ = screen.window.makeFirstResponder(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.setMarkedText(
        "parser", selectedRange: NSRange(location: 6, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      let marked = editor.markedRange()
      #expect(editor.hasMarkedText())
      state.phase = .failed("Offline")
      sheet(state).update(try #require(screen.host.subviews.first), in: .init())
      screen.settle()
      #expect(field.currentEditor() === editor && editor.markedRange() == marked)
      #expect(editor.string == "parser")
      let submit = #selector(NSResponder.insertNewline(_:))
      #expect(field.delegate?.control?(field, textView: editor, doCommandBy: submit) != true)
      #expect(log.events.isEmpty)
      editor.unmarkText()
    }

    @Test("search matches every word in any case; a blank search keeps them all")
    func matching() {
      #expect(RewindPickerState.matching(prompts, query: "").count == 3)
      #expect(RewindPickerState.matching(prompts, query: "PARSER test").map(\.id) == ["msg_3"])
      #expect(RewindPickerState.matching(prompts, query: "nothing").isEmpty)
      #expect(RewindPickerSheet.label(prompts[1]) == "(attachment)")
    }
  }
#endif
