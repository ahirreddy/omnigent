import Foundation
import Testing

@testable import OmnigentWorkspaceUI

@MainActor
@Suite("Editing Markdown tables")
struct WorkspaceMarkdownTableTests {
  @Test("a cell edit changes only that cell, including with Unicode and escaped pipes")
  func editSource() throws {
    let source = "\n| One  | Two |\n|:-----|----:|\n| 🐈  | `a\\|b` |\n\n"
    var table = try #require(MarkdownTableSource(source))
    #expect(table.source == source)
    let cell = MarkdownTableSource.Cell(row: 1, column: 1)
    #expect(String(source[try #require(Range(table.range(of: cell), in: source))]) == "`a\\|b`")
    table.set("**ok** | 値", at: cell)
    #expect(table.source == source.replacingOccurrences(of: "`a\\|b`", with: "**ok** \\| 値"))
    #expect(MarkdownTableSource(table.source)?.text(at: cell) == "**ok** \\| 値")
  }

  @Test(
    "a chosen table size creates one Markdown table, preserving adjacent paragraphs and delimiter padding"
  )
  func insertAndAlign() throws {
    let text = "前\n\nreplace me\n後"
    let range = NSRange(try #require(text.range(of: "replace me")), in: text)
    let change = try #require(
      MarkdownTableSource.insertion(rows: 3, columns: 2, into: text, at: range))
    let full = text.replacingCharacters(
      in: try #require(Range(change.range, in: text)), with: change.text)
    let document = MarkdownEditingDocument(full)
    #expect(document.blocks.count == 3 && document.blocks[1].isTable)
    let table = try #require(MarkdownTableSource(document.blocks[1].source))
    #expect(table.width == 2 && table.rows.count == 3)
    let selected = document.rangeInDocument(
      .init(location: 1, length: 0), block: document.blocks[1])
    let inserted = try #require(
      document.insertTable(
        rows: 2, columns: 3, editing: nil, selection: nil, selectedSource: selected))
    #expect(document.blocks.count == 4 && document.blocks[2] === inserted && inserted.isTable)
    #expect(MarkdownTableSource(inserted.source)?.width == 3)
    var padded = try #require(MarkdownTableSource("| A | B |\n| --- |   -----  |"))
    padded.align(column: 1, to: .center)
    #expect(padded.source.hasSuffix("| --- |   :-----:  |"))
    padded.align(column: 1, to: .right)
    #expect(padded.alignment(of: 1) == .right && padded.source.hasSuffix("| --- |   -----:  |"))
    padded.align(column: 1, to: .left)
    #expect(padded.alignment(of: 1) == .left && padded.source.hasSuffix("| --- |   :-----  |"))
    padded.align(column: 1, to: nil)
    #expect(padded.alignment(of: 1) == nil && padded.source.hasSuffix("| --- |   -----  |"))
    let one = try #require(
      MarkdownTableSource.insertion(
        rows: 1, columns: 1, into: "", at: .init(location: 0, length: 0)))
    #expect(MarkdownTableSource(one.text)?.width == 1)
    #expect(MarkdownTableSource.insertion(rows: 0, columns: 1, into: "", at: range) == nil)
  }

  @Test("rows, columns and their alignment move together and a one-column table stays Markdown")
  func structure() throws {
    var table = try #require(MarkdownTableSource("A | B\n:--- | ---:\nα | β\none"))
    table.move(.column, from: 0, to: 1)
    #expect(table.rows.map { $0.text(0) } == ["B", "β", ""])
    #expect(table.delimiter.text(0) == "---:")
    table.insert(.row, at: 1)
    table.set("two", at: .init(row: 1, column: 0))
    table.move(.row, from: 1, to: 3)
    #expect(table.rows[3].text(0) == "two")
    table.remove(.column, at: 1)
    #expect(MarkdownTableSource(table.source)?.width == 1)
    table.insert(.column, at: 0)
    table.set("new", at: .init(row: 0, column: 0))
    #expect(MarkdownTableSource(table.source)?.rows[0].text(0) == "new")
    table.remove(.row, at: 0)
    #expect(table.rows.count == 3)
  }

  @Test("table edits use the file's undo, redo, save and original line endings")
  func history() async throws {
    let text = "| A | B |\n|---|---|\n| 1 | 2 |"
    let doc = MarkdownEditingDocument(text)
    let block = try #require(doc.blocks.first)
    #expect(block.isTable)
    var table = try #require(MarkdownTableSource(block.source))
    var writes: [String] = []
    let editor = FileEditor(
      path: "table.md", text: text.replacingOccurrences(of: "\n", with: "\r\n"), lineEnding: .crlf
    ) { new, _ in
      writes.append(new)
      return .saved
    }
    editor.autosaveDelay = nil
    let undo = UndoManager()
    undo.groupsByEvent = false
    undo.beginUndoGrouping()
    table.set("3", at: .init(row: 1, column: 1))
    block.source = table.source
    editor.textEdited { doc.source }
    doc.rememberTableChange(from: text, editor: editor, undo: undo)
    undo.endUndoGrouping()
    #expect(editor.isDirty && editor.text.hasSuffix("3 |"))
    undo.undo()
    #expect(doc.source == text && editor.text == text && !editor.isDirty)
    undo.redo()
    #expect(doc.source == table.source && editor.text == table.source)
    await editor.save()
    #expect(writes == [table.source.replacingOccurrences(of: "\n", with: "\r\n")])
  }
}

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI

  extension WorkspaceMarkdownTableTests {
    @Test(
      "the native grid scrolls across wide columns, edits a cell, and inserts a row through its handle"
    )
    func tableControls() throws {
      let text = "| Name | Status | Team |\n|---|---|---|\n| A | open | blue |"
      let doc = MarkdownEditingDocument(text)
      let block = try #require(doc.blocks.first)
      let editor = FileEditor(path: "table.md", text: text, lineEnding: .lf) { _, _ in .saved }
      editor.autosaveDelay = nil
      let screen = OffscreenWindow(
        WorkspaceMarkdownTable(
          document: doc, block: block, editor: editor,
          renderer: .init(id: "test") { AnyView(Text($0)) }, onSelection: { _ in }, onRemove: {}),
        width: 320, height: 170)
      defer { screen.close() }
      screen.settle()
      let scroll = try #require(
        screen.allViews.compactMap { $0 as? NSScrollView }.first {
          ($0.documentView?.frame.width ?? 0) > $0.contentSize.width + 90
        })
      scroll.contentView.scroll(to: .init(x: 80, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      #expect(scroll.contentView.bounds.minX > 0)
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
      screen.settle()
      let first = try #require(
        screen.controlFrames.first { $0.width >= 130 && $0.width < 180 && $0.height >= 25 })
      try screen.click(.init(x: first.midX, y: first.midY))
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
      try screen.click(field)
      field.selectText(nil)
      try screen.type("Updated")
      try screen.press(keyCode: 48, characters: "\t")
      screen.settle()
      let second = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
      #expect(second.stringValue == "Status")
      second.selectText(nil)
      try screen.type("Ready")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(editor.text.contains("| Updated | Ready | Team |"))
      let rowHandle = try #require(
        screen.popUps.first { control in
          let frame = control.convert(control.bounds, to: screen.host)
          return screen.host.bounds.contains(.init(x: frame.midX, y: frame.midY)) && frame.midX < 24
        })
      let frame = rowHandle.convert(rowHandle.bounds, to: screen.host)
      let menu = try screen.openMenu(.init(x: frame.midX, y: frame.midY))
      try screen.choose("Insert Row Below", in: menu)
      #expect(MarkdownTableSource(editor.text)?.rows.count == 3)
    }
  }
#endif
