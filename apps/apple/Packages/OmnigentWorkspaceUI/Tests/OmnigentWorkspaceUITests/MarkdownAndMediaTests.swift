import CoreGraphics
import Foundation
import OmnigentCoreFFI
import SceneKit
import Testing

@testable import OmnigentWorkspaceUI

// swiftlint:disable legacy_objc_type
@MainActor
@Suite("Markdown editing, outline, tables, and media")
struct MarkdownAndMediaTests {
  private func apply(_ fmt: MarkdownFormat, _ marked: String) -> String {
    let start = (marked as NSString).range(of: "«").location
    let end = (marked as NSString).range(of: "»").location
    let txt = marked.replacingOccurrences(of: "«", with: "").replacingOccurrences(of: "»", with: "")
    let edit = MarkdownFormatting.apply(
      fmt, to: txt, selection: NSRange(location: start, length: end - start - 1))
    let res = (txt as NSString).replacingCharacters(in: edit.range, with: edit.text) as NSString
    let after = res.replacingCharacters(
      in: NSRange(location: NSMaxRange(edit.selection), length: 0), with: "»")
    return (after as NSString).replacingCharacters(
      in: NSRange(location: edit.selection.location, length: 0), with: "«")
  }

  @Test func markdownBlocksFindFormattingOutlineAndClipboard() throws {
    let orig =
      "\n# Note 🐚\n\n| Field | Value |\n|---|---|\n| A | B |\n\n~~~mermaid\nflowchart LR\nA --> B\n~~~\n\nEnd.\n"
    let doc = MarkdownEditingDocument(orig)
    let diag = try #require(doc.blocks.first { $0.isDiagram })
    #expect(doc.source == orig && doc.blocks.count == 4 && diag.isCode && !diag.startsInSource)
    #expect(MarkdownEditingDocument("~~~mermaid\n~~~").blocks.first?.startsInSource == true)
    diag.source = diag.source.replacingOccurrences(of: "A --> B", with: "B --> C")
    let match = try #require(doc.matches("B -->").ordered.first)
    let sel = doc.rangeInDocument(match.range, block: diag)
    let cmt = FileCommentLine(id: "c", line: 10, body: "Check", anchor: "B -->")
    #expect(doc.source == orig.replacingOccurrences(of: "A --> B", with: "B --> C"))
    #expect((doc.source as NSString).substring(with: sel) == "B -->")
    #expect(doc.selection(for: cmt) == match)
    let uni = MarkdownEditingDocument("🐚Beta BETa\n\n~~~mermaid\nbeTa\n~~~")
    let rnd =
      "🐚 See **Café** [guide](https://example.org/target) and `code`\nnext &amp; final.\n\nSeparate."
    let rndDoc = MarkdownEditingDocument(rnd)
    let hits = { (qry: String) in
      rndDoc.matches(qry).ordered.map { (rnd as NSString).substring(with: $0.range) }
    }
    let tblDoc = MarkdownEditingDocument("| **First** cell | Next |\n| --- | --- |")
    #expect(uni.matches(" beta ").ordered.map(\.range.location) == [2, 7, 11])
    #expect(uni.matches("  \n").ordered.isEmpty && hits("&") == ["&amp;"])
    #expect(hits("see café guide") == ["See **Café** [guide"] && hits("final. separate").isEmpty)
    let spanHit = "guide](https://example.org/target) and `code`\nnext &amp; final"
    #expect(hits("GUIDE AND CODE NEXT & FINAL") == [spanHit])
    #expect(rndDoc.matches("target").sourceBlocks == [0])
    #expect(tblDoc.matches("first cell").ordered.count == 1)
    #expect(tblDoc.matches("cell next").ordered.isEmpty)
    let prose = "«# Heading\n\n🐚 one\n\n- two»"
    let boldProse = "«# **Heading**\n\n**🐚 one**\n\n- **two**»"
    let formats: [(MarkdownFormat, String, String)] = [
      (.bold, "a «word» b", "a **«word»** b"), (.bold, "a **«word»** b", "a «word» b"),
      (.italic, "«x»", "*«x»*"), (.code, "run «ls»", "run `«ls»`"),
      (.strikethrough, "«»", "~~«»~~"),
      (.link, "see «docs» now", "see [docs](«https://») now"), (.bold, prose, boldProse),
      (.bold, boldProse, prose), (.heading2, "«Title»", "«## Title»"),
      (.heading2, "«## Title»", "«Title»"), (.bulletList, "«one\ntwo»", "«- one\n- two»"),
      (.numberedList, "«one\n\ntwo»", "«1. one\n\n2. two»"), (.taskList, "«- one»", "«- [ ] one»"),
      (.quote, "«one\n»two", "«> one»\ntwo"), (.paragraph, "«# a\n- b»", "«a\nb»"),
      (.heading1, "x\nab«»c\ny", "x\n# ab«»c\ny"),
    ]
    for (fmt, before, after) in formats { #expect(apply(fmt, before) == after) }
    let out = MarkdownOutline(
      "Intro [ref][docs].\n\n# Setup ##\nInstall.\n\n```sh\n# not a heading\n```\n\n## Use **the** `cli`\n####### seven\n### [Links](https://example.com)\n\n[docs]: https://example.com/docs"
    )
    let clip = "🥝 **bold** and [docs](https://example.org)"
    let oldRng = NSRange(try #require(clip.range(of: "old")), in: clip)
    let docRng = NSRange(try #require(clip.range(of: "docs")), in: clip)
    let mdSrc = "# Heading\n\n**bold**\n\n| a | b |\n|---|---|\n|1|2|\n\n<script>x()</script>"
    let html = try #require(MarkdownClipboard.renderedHTML(mdSrc))
    #expect(out.headings.map(\.title) == ["Setup", "Use the cli", "Links"])
    #expect(out.headings.map(\.level) == [1, 2, 3])
    #expect(MarkdownOutline("Just text.").headings.isEmpty)
    #expect(out.sections[1].text.contains("# not a heading"))
    #expect(out.sections[1].text.hasSuffix("[docs]: https://example.com/docs"))
    #expect(MarkdownClipboard.selectedSource(clip, range: oldRng) == "**old**")
    #expect(
      MarkdownClipboard.selectedSource(clip, range: docRng) == "[docs](<https://example.org>)")
    #expect(html.contains("<h1>Heading</h1>") && html.contains("<table>"))
    #expect(!html.contains("<script>"))
  }

  @Test func markdownTablesEditInsertAlignMoveAndUndo() async throws {
    let src = "\n| One  | Two |\n|:-----|----:|\n| 🐈  | `a\\|b` |\n\n"
    var edited = try #require(MarkdownTableSource(src))
    let cell = MarkdownTableSource.Cell(row: 1, column: 1)
    let cellRng = try #require(Range(edited.range(of: cell), in: src))
    #expect(String(src[cellRng]) == "`a\\|b`")
    edited.set("**ok** | 値", at: cell)
    #expect(edited.source == src.replacingOccurrences(of: "`a\\|b`", with: "**ok** \\| 値"))
    #expect(MarkdownTableSource(edited.source)?.text(at: cell) == "**ok** \\| 値")
    let txt = "前\n\nreplace me\n後"
    let repRng = NSRange(try #require(txt.range(of: "replace me")), in: txt)
    let change = try #require(
      MarkdownTableSource.insertion(rows: 3, columns: 2, into: txt, at: repRng))
    let insRng = try #require(Range(change.range, in: txt))
    let insDoc = MarkdownEditingDocument(txt.replacingCharacters(in: insRng, with: change.text))
    #expect(insDoc.blocks.count == 3 && insDoc.blocks[1].isTable)
    #expect(MarkdownTableSource.insertion(rows: 0, columns: 1, into: "", at: repRng) == nil)
    var pad = try #require(MarkdownTableSource("| A | B |\n| --- |   -----  |"))
    for (align, suffix) in [
      (MarkdownTableSource.ColumnAlignment?.some(.center), "| --- |   :-----:  |"),
      (.right, "| --- |   -----:  |"), (nil, "| --- |   -----  |"),
    ] {
      pad.align(column: 1, to: align)
      #expect(pad.alignment(of: 1) == align && pad.source.hasSuffix(suffix))
    }
    var moved = try #require(MarkdownTableSource("A | B\n:--- | ---:\nα | β\none"))
    moved.move(.column, from: 0, to: 1)
    #expect(moved.rows.map { $0.text(0) } == ["B", "β", ""] && moved.delimiter.text(0) == "---:")
    moved.insert(.row, at: 1)
    moved.set("two", at: .init(row: 1, column: 0))
    moved.move(.row, from: 1, to: 3)
    moved.remove(.column, at: 1)
    #expect(moved.rows[3].text(0) == "two" && MarkdownTableSource(moved.source)?.width == 1)
    let tblTxt = "| A | B |\n|---|---|\n| 1 | 2 |"
    let doc = MarkdownEditingDocument(tblTxt)
    let block = try #require(doc.blocks.first)
    var tbl = try #require(MarkdownTableSource(block.source))
    var writes: [String] = []
    let crlfTxt = tblTxt.replacingOccurrences(of: "\n", with: "\r\n")
    let edit = FileEditor(path: "table.md", text: crlfTxt, lineEnding: .crlf) { content, _ in
      writes.append(content)
      return .saved
    }
    edit.autosaveDelay = nil
    let undo = UndoManager()
    undo.groupsByEvent = false
    undo.beginUndoGrouping()
    tbl.set("3", at: .init(row: 1, column: 1))
    block.source = tbl.source
    edit.textEdited { doc.source }
    doc.rememberTableChange(from: tblTxt, editor: edit, undo: undo)
    undo.endUndoGrouping()
    #expect(edit.isDirty && edit.text.hasSuffix("3 |"))
    undo.undo()
    #expect(doc.source == tblTxt && !edit.isDirty)
    undo.redo()
    await edit.save()
    let expWrite = tbl.source.replacingOccurrences(of: "\n", with: "\r\n")
    #expect(doc.source == tbl.source && writes == [expWrite])
  }

  @Test func mediaModelsPdfGeometryAndVideoStreaming() async throws {
    let obj = Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8)
    let bytes = { (word: UInt32) in
      [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: word >> UInt32($0)) }
    }
    var stl = Data(count: 80)
    stl.append(contentsOf: bytes(1))
    for val: Float32 in [0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0] {
      stl.append(contentsOf: bytes(val.bitPattern))
    }
    stl.append(contentsOf: [0, 0])
    let scene = try #require(ModelPreviewView.scene(stl, format: .stl))
    let meshes = ModelPreviewView.meshes(in: scene)
    #expect(ModelPreviewView.canRead(.stl) && ModelPreviewView.canRead(.obj))
    #expect(ModelPreviewView.scene(obj, format: .obj) != nil)
    #expect(ModelPreviewView.scene(Data("bad".utf8), format: .obj) == nil && !meshes.isEmpty)
    #expect(meshes.first?.geometry?.materials.first?.lightingModel == .physicallyBased)
    let box = CGRect(x: 0, y: 0, width: 600, height: 800)
    let line = CGRect(x: 60, y: 600, width: 300, height: 20)
    let frac = try #require(PDFCommentCoordinator.fraction(line, in: box))
    let pdfSpan = FileTextSpan.pdf("Total", mark: PdfMark(page: 3, rects: [frac]), path: "a.pdf")
    #expect(frac == CGRect(x: 0.1, y: 0.225, width: 0.5, height: 0.025))
    #expect(pdfSpan.linesTitle == "page 3" && PDFCommentCoordinator.pageRect(frac, in: box) == line)
    #expect(PDFCommentCoordinator.fraction(.zero, in: box) == nil)
    let chunk = WorkspaceVideoLoader.chunkLength
    let plan = WorkspaceVideoLoader.Plan(start: 10, end: 20)
    #expect(plan.length(from: 10) == 10 && plan.length(from: 20) == 0)
    #expect(WorkspaceVideoLoader.Plan(start: 0, end: nil).length(from: 5_000_000) == chunk)
    #expect(WorkspaceVideoLoader.Plan(start: 0, end: 5 * chunk).length(from: 0) == chunk)
    let part = WorkspaceVideoChunk(
      data: Data("cdef".utf8), offset: 2, totalLength: 10, videoType: "video/mp4")
    let whole = WorkspaceVideoChunk(
      data: Data("0123456789".utf8), offset: 0, totalLength: 10, videoType: "video/mp4")
    let partSlice = try WorkspaceVideoLoader.slice(part, from: 2, length: 3)
    let wholeSlice = try WorkspaceVideoLoader.slice(whole, from: 7, length: 5)
    let facts = try WorkspaceVideoLoader.facts(of: part)
    #expect(partSlice == Data("cde".utf8) && wholeSlice == Data("789".utf8))
    #expect(facts.type == "public.mpeg-4" && facts.length == 10)
    #expect(throws: WorkspaceVideoLoader.Failure.misplacedBytes) {
      try WorkspaceVideoLoader.slice(part, from: 1, length: 1)
    }
    #expect(throws: WorkspaceVideoLoader.Failure.unsupportedType) {
      try WorkspaceVideoLoader.facts(
        of: .init(data: Data(), offset: 0, totalLength: 10, videoType: nil))
    }
    #expect(throws: WorkspaceVideoLoader.Failure.unknownLength) {
      try WorkspaceVideoLoader.facts(
        of: .init(data: Data(), offset: 0, totalLength: nil, videoType: "video/quicktime"))
    }
    let play = WorkspaceVideoPlayback()
    let reads = ReadLog()
    play.play { offset, length throws(WorkspaceFailure) in
      reads.ranges.append((offset, length))
      throw WorkspaceFailure(.runnerOffline, message: "asleep")
    }
    #expect(play.phase == .loading)
    let deadline = ContinuousClock.now + .seconds(20)
    while play.phase == .loading, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(play.phase == .failed && !reads.ranges.isEmpty)
    play.stop()
    #expect(play.phase == .idle && play.player == nil)
  }
}
// swiftlint:enable legacy_objc_type

@MainActor
private final class ReadLog {
  var ranges: [(UInt64, UInt64)] = []
}
