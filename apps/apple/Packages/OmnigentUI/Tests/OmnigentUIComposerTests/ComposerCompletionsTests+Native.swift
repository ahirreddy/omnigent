import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents

extension ComposerCompletionsTests {
  @Test func completionCacheUsesTheCurrentDraftAndCatalog() {
    let cache = ComposerCompletionCache()
    let commands = [SlashCommand(name: "first")]
    func titles(_ draft: String, _ options: [SlashCommand], _ mentions: [String]) -> [String] {
      cache.result(draft: draft, commands: options, mentions: mentions).items.map(\.title)
    }
    #expect(titles("/", commands, []) == ["/first"])
    #expect(titles("/", commands, []) == ["/first"])
    #expect(titles("/", [], []).isEmpty)
    #expect(titles("@", commands, ["first.swift"]) == ["first.swift"])
    #expect(titles("@", commands, ["next.swift"]) == ["next.swift"])
    #expect(titles("/", commands, []) == ["/first"])
  }

  @Test func nativeRowHeightsAndActions() {
    let items = ComposerCompletions(draft: "@", commands: [], mentions: ["folder/", "file"]).items
    var picked: [String] = []
    var attached: [String] = []
    let source = ComposerCompletionRows(
      items: items, highlighted: 0, titleSize: 13, detailSize: 10,
      attachFolder: { attached.append($0.id) }, pick: { picked.append($0.id) })
    #expect(source.height(upTo: 500) == 2 * source.buttonHeight)
    #expect(source.height(upTo: 17) == 17)
    source.activate(0, attach: true)
    source.activate(1, attach: true)
    source.activate(1, attach: false)
    source.activate(-1, attach: false)
    #expect(attached == [items[0].id])
    #expect(picked == [items[1].id])
    let commands = ComposerCompletions(
      draft: "/",
      commands: [SlashCommand(name: "compact"), SlashCommand(name: "triage", isSkill: true)],
      mentions: [])
    let section = ComposerCompletionRows(
      items: commands.items, highlighted: nil, titleSize: 13, detailSize: 10, attachFolder: nil,
      pick: { _ in })
    #expect(section.sectionHeight(at: 0) > 0)
    #expect(section.sectionHeight(at: 1) == section.sectionHeight(at: 0) + 8)
    #expect(
      section.height(upTo: 500) == section.buttonHeight * 2 + section.sectionHeight(at: 0)
        + section.sectionHeight(at: 1))
  }
}

#if os(macOS)
  import AppKit

  extension ComposerCompletionsTests {
    @Test func mountedNativePicker() async throws {
      let commands = (0..<1_000).map { SlashCommand(name: "action-\($0)") }
      let items = ComposerCompletions(draft: "/", commands: commands, mentions: []).items
      var events: [String] = []
      func picker(_ rows: [ComposerCompletions.Item], _ highlight: Int, prefix: String)
        -> CompletionList
      {
        CompletionList(
          items: rows, highlighted: highlight,
          attachFolder: { events.append("attach \($0.title)") },
          pick: { events.append("\(prefix) \($0.title)") })
      }
      let list = picker(items, 0, prefix: "initial").makeView(in: .init())
      let input = NSTextView(frame: .zero)
      input.string = "/"
      let column = NativeStack()
      column.append(list, share: 1)
      column.append(input, fixed: 50)
      let screen = OffscreenWindow(column, width: 500, height: 450)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let editor = try #require(screen.allViews.compactMap { $0 as? NSTextView }.first)
      #expect(screen.window.makeFirstResponder(editor))
      let first = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: false))
      #expect(table.numberOfRows == 1_000)
      let mounted = screen.allViews.filter { $0 is MacCompletionCell }.count
      #expect(mounted > 0 && mounted < 32)
      picker(items, 1, prefix: "next").update(list, in: .init())
      await screen.settleTasks()
      #expect(table.view(atColumn: 0, row: 0, makeIfNecessary: false) === first)
      picker(items, 999, prefix: "latest").update(list, in: .init())
      await screen.settleTasks()
      #expect(table.rows(in: table.visibleRect).contains(999))
      #expect(screen.window.firstResponder === editor)
      func button(_ id: String) throws -> NSButton {
        try #require(
          screen.allViews.compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor })
      }
      try button("composer-completion-\(items[999].id)").performClick(nil)
      let folders = ComposerCompletions(draft: "@", commands: [], mentions: ["folder/"]).items
      picker(folders, 0, prefix: "open").update(list, in: .init())
      await screen.settleTasks()
      try button("composer-completion-attach-\(folders[0].id)").performClick(nil)
      try button("composer-completion-\(folders[0].id)").performClick(nil)
      #expect(events == ["latest \(items[999].title)", "attach folder/", "open folder/"])
    }
  }
#endif

#if os(iOS)
  import UIKit

  extension ComposerCompletionsTests {
    @Test func mountedTouchPicker() throws {
      let commands = (0..<1_000).map { SlashCommand(name: "action-\($0)") }
      let items = ComposerCompletions(draft: "/", commands: commands, mentions: []).items
      let list = MobileCompletionTable()
      let screen = try InProcessWindow(view: list.table, height: 320)
      defer { screen.close() }
      var events: [String] = []
      func show(_ items: [ComposerCompletions.Item], _ highlight: Int) {
        list.update(
          .init(
            items: items, highlighted: highlight, titleSize: 16, detailSize: 12,
            attachFolder: { events.append("attach \($0.title)") },
            pick: { events.append("pick \($0.title)") }))
        list.table.layoutIfNeeded()
      }
      show(items, 0)
      #expect(list.table.numberOfRows(inSection: 0) == items.count)
      #expect((1..<32).contains(list.table.visibleCells.count))
      let first = try #require(list.table.cellForRow(at: IndexPath(row: 0, section: 0)))
      show(items, 1)
      #expect(list.table.cellForRow(at: IndexPath(row: 0, section: 0)) === first)
      show(items, 999)
      #expect(
        list.table.indexPathsForVisibleRows?.contains(IndexPath(row: 999, section: 0)) == true)
      func tap(_ id: String) throws {
        let button = try #require(
          screen.views(UIButton.self).first { $0.accessibilityIdentifier == id })
        button.sendActions(for: .touchUpInside)
      }
      try tap("composer-completion-\(items[999].id)")
      let folders = ComposerCompletions(draft: "@", commands: [], mentions: ["folder/"]).items
      show(folders, 0)
      try tap("composer-completion-attach-\(folders[0].id)")
      try tap("composer-completion-\(folders[0].id)")
      #expect(events == ["pick \(items[999].title)", "attach folder/", "pick folder/"])
    }
  }
#endif
