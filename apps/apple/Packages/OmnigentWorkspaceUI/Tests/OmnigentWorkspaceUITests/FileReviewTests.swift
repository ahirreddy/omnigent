import Foundation
import OmnigentCoreFFI
@testable import OmnigentWorkspaceUI
import Testing

@Suite("File editing and review")
struct FileReviewTests {
  private func editor(
    _ source: SampleWorkspaceDataSource, path: String = "notes.md", text: String,
    lineEnding: LineEnding = .lf
  ) -> FileEditor {
    typealias Save = (String, String?) async throws(WorkspaceFailure) -> FileSaveResult
    let save: Save = { content, base in try await source.save(path, text: content, base: base) }
    let editor = FileEditor(path: path, text: text, lineEnding: lineEnding, write: save)
    editor.autosaveDelay = nil
    return editor
  }

  @Test("edits save, track dirty status, and report save failures")
  func saves() async {
    let source = SampleWorkspaceDataSource()
    source.savedTexts["notes.md"] = "one\n"
    let editor = editor(source, text: "one\n")
    #expect(editor.status == .clean)
    editor.text = "two\n"
    #expect(editor.status == .unsaved && editor.isDirty)
    await editor.save()
    #expect(source.savedTexts["notes.md"] == "two\n" && editor.status == .saved && !editor.isDirty)

    source.failures["#save"] = WorkspaceFailure(.forbidden, message: "Read-only share")
    editor.text = "three\n"
    await editor.save()
    #expect(editor.status == .failed("Read-only share") && editor.isDirty)
  }

  @Test("external changes trigger conflict resolution: force save or load latest")
  func conflicts() async {
    let source = SampleWorkspaceDataSource()
    source.savedTexts["notes.md"] = "base\n"
    let editor = editor(source, text: "base\n")
    editor.text = "mine\n"
    source.savedTexts["notes.md"] = "theirs\n"
    await editor.save()
    #expect(editor.conflict == FileEditor.Conflict(latest: "theirs\n"))
    #expect(source.savedTexts["notes.md"] == "theirs\n")
    await editor.save(force: true)
    #expect(source.savedTexts["notes.md"] == "mine\n" && editor.conflict == nil)

    editor.text = "mine again\n"
    editor.serverChanged("agent wrote this\n")
    #expect(editor.conflict?.latest == "agent wrote this\n")
    editor.loadLatest()
    #expect(editor.text == "agent wrote this\n" && !editor.isDirty)
    editor.serverChanged("agent again\n")
    #expect(editor.text == "agent again\n" && editor.conflict == nil)
  }

  @Test("CRLF files edit as LF and save as CRLF")
  func lineEndings() async {
    let source = SampleWorkspaceDataSource()
    source.savedTexts["win.txt"] = "a\r\nb\r\n"
    let editor = editor(source, path: "win.txt", text: "a\r\nb\r\n", lineEnding: .crlf)
    #expect(editor.text == "a\nb\n")
    editor.text = "a\nc\n"
    await editor.save()
    #expect(source.savedTexts["win.txt"] == "a\r\nc\r\n" && editor.conflict == nil)
  }

  @Test("closing a dirty tab prompts first and discarding releases the editor")
  func closeAsks() async throws {
    let browser = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await browser.open(.file(path: "src/main.rs", line: nil))
    let editor = try #require(browser.editors["src/main.rs"])
    editor.autosaveDelay = nil
    editor.text = "changed"
    await browser.close(.file(path: "src/main.rs", line: nil))
    #expect(browser.pendingClose == .file(path: "src/main.rs", line: nil))
    #expect(browser.unsavedPaths == ["src/main.rs"])
    await browser.finishPendingClose(saving: false)
    #expect(browser.openDocuments.isEmpty && browser.editors["src/main.rs"] == nil)
    await browser.open(.file(path: "assets/logo.png", line: nil))
    #expect(browser.editors["assets/logo.png"] == nil)
  }

  @Test("selections and lines compute Unicode scalar offsets, CRLF anchors, and line ranges")
  func spans() throws {
    let text = "é one\ntwo three\nfour\n"
    let start = try #require(text.range(of: "one"))
    let end = try #require(text.range(of: "three"))
    let span = try #require(
      FileTextSpan.selection(start.lowerBound..<end.upperBound, in: text, path: "a.txt"))
    #expect(span.start == 2 && span.end == 15 && span.firstLine == 1 && span.lastLine == 2)
    #expect(span.reference == "a.txt:1-2")
    let lineBreak = try #require(text.range(of: "\n"))
    #expect(FileTextSpan.selection(lineBreak, in: text, path: "a.txt") == nil)

    let line = try #require(FileTextSpan.line(2, in: "a\r\nbc\r\n", path: "w.txt"))
    #expect(line.start == 3 && line.end == 5 && line.text == "bc")

    let crlfText = "ab\ncd\nef"
    let range = try #require(crlfText.range(of: "cd\ne"))
    let crlfSpan = try #require(
      FileTextSpan.selection(range, in: crlfText, path: "w.txt", crlf: true))
    #expect(crlfSpan.start == 4 && crlfSpan.end == 9 && crlfSpan.text == "cd\r\ne")
  }

  @Test("sorting keeps folders first and orders files by each sort key")
  func sorting() {
    let now = Date(timeIntervalSince1970: 1_000)
    let entries = [
      WorkspaceEntry(path: "c.rs", kind: .file, modifiedAt: now),
      WorkspaceEntry(path: "a.txt", kind: .file, size: 10, modifiedAt: now.addingTimeInterval(-5)),
      WorkspaceEntry(path: "z", kind: .directory),
      WorkspaceEntry(path: "b.md", kind: .file, size: 30),
    ]
    let order = { (sort: FileTreeSort) in sort.sorted(entries).map(\.path) }
    #expect(order(.name) == ["z", "a.txt", "b.md", "c.rs"])
    #expect(order(.size) == ["z", "b.md", "a.txt", "c.rs"])
    #expect(order(.lastEdited) == ["z", "c.rs", "a.txt", "b.md"])
    #expect(order(.type) == ["z", "b.md", "c.rs", "a.txt"])
  }
}

// MARK: - File Comments

@Suite("File comments")
struct FileCommentsTests {
  private func browserWithComment() async throws -> (
    SampleWorkspaceDataSource, WorkspaceBrowserModel
  ) {
    let source = SampleWorkspaceDataSource()
    let browser = WorkspaceBrowserModel(source: source)
    await browser.open(.file(path: "src/main.rs", line: nil))
    let span = try #require(
      FileTextSpan.line(2, in: WorkspaceSamples.mainText, path: "src/main.rs"))
    try await browser.addComment("Why here?", on: span)
    return (source, browser)
  }

  private func comments(_ browser: WorkspaceBrowserModel) -> [FileCommentLine] {
    browser.comments["src/main.rs"]?.value ?? []
  }

  @Test("linked comments open their line and ordinary navigation clears the link")
  func linkedComment() async throws {
    let (_, browser) = try await browserWithComment()
    let path = "src/main.rs"
    let span = try #require(FileTextSpan.line(3, in: WorkspaceSamples.mainText, path: path))
    try await browser.addComment("The linked comment", on: span)
    let id = try #require(comments(browser).first(where: { $0.body == "The linked comment" })?.id)
    try await browser.updateComment(id, on: path, open: false)
    await browser.open(.file(path: path, line: nil), commentID: id)
    #expect(browser.linkedCommentID == id && browser.document == .file(path: path, line: 3))
    await browser.open(.file(path: path, line: 1))
    #expect(browser.linkedCommentID == nil)
  }

  @Test("comments add, edit, resolve, reopen, delete, and send open comments")
  func lifecycleAndAddressAll() async throws {
    let (source, browser) = try await browserWithComment()
    let id = try #require(comments(browser).first?.id)
    try await browser.updateComment(id, on: "src/main.rs", body: "Why here, not in lib?")
    #expect(comments(browser).first?.body == "Why here, not in lib?")
    try await browser.updateComment(id, on: "src/main.rs", open: false)
    #expect(comments(browser).first?.isOpen == false)
    try await browser.updateComment(id, on: "src/main.rs", open: true)
    #expect(comments(browser).first?.isOpen == true)

    let span = try #require(
      FileTextSpan.line(3, in: WorkspaceSamples.mainText, path: "src/main.rs"))
    try await browser.addComment("And this?", on: span)
    let ids = comments(browser).map(\.id)
    try await browser.updateComment(ids[1], on: "src/main.rs", open: false)

    source.failures["#send"] = WorkspaceFailure(.server, message: "The host is offline.")
    await #expect(throws: WorkspaceFailure.self) {
      try await browser.sendOpenComments(on: "src/main.rs")
    }
    #expect(comments(browser).filter(\.isOpen).map(\.id) == [ids[0]])

    source.failures["#send"] = nil
    try await browser.sendOpenComments(on: "src/main.rs")
    #expect(source.requests.last { $0.hasPrefix("send-comments") } == "send-comments \(ids[0])")
    #expect(comments(browser).allSatisfy { !$0.isOpen })

    try await browser.deleteComment(id, on: "src/main.rs")
    #expect(source.requests.contains("delete-comment \(id)"))
  }

  @Test("source comment marks clip to Unicode scalars and validate comment URLs")
  func sourceRanges() throws {
    let lines = ["🙂one\r"[...], "two three"[...]]
    var first = FileCommentLine(id: "first", line: 1, body: "Across the break")
    first.sourceRange = 1..<9
    var second = FileCommentLine(id: "second", line: 2, body: "Separate")
    second.sourceRange = 10..<15
    var sent = FileCommentLine(id: "sent", line: 2, body: "Earlier", isOpen: false)
    sent.sourceRange = 6..<9
    let marks = SourceCommentMark.lines(lines, comments: [first, second, sent], selected: nil)
    #expect(marks[0] == [SourceCommentMark(id: "first", columns: 1..<4)])
    let row = try #require(marks[1])
    #expect(row == [.init(id: "first", columns: 0..<3), .init(id: "second", columns: 4..<9)])
    var text = AttributedString("two three")
    SourceCommentMark.apply(row, to: &text, selected: second.id)
    let links = text.runs.compactMap { $0.link }.compactMap {
      SourceCommentMark.comment(for: $0, in: row)
    }
    #expect(links == ["first", "second"])
    for invalid in ["other:0", "workspace-comment://0", "workspace-comment:2", "workspace-comment:0?line=2"] {
      #expect(SourceCommentMark.comment(for: try #require(URL(string: invalid)), in: row) == nil)
    }
    let addressed = SourceCommentMark.lines(lines, comments: [sent], selected: sent.id)
    #expect(addressed[1] == [.init(id: "sent", columns: 0..<3)])
  }

  @Test("saveAll and discardAll manage dirty editors across a browser")
  func saveAndDiscardAll() async throws {
    let source = SampleWorkspaceDataSource()
    let browser = WorkspaceBrowserModel(source: source)
    await browser.open(.file(path: "src/main.rs", line: nil))
    let editor = try #require(browser.editors["src/main.rs"])
    editor.autosaveDelay = nil
    editor.text = "fn main() {}\n"
    #expect(UnsavedFileEdits.paths.contains("src/main.rs"))
    #expect(await browser.saveAll().isEmpty)
    #expect(source.savedTexts["src/main.rs"] == "fn main() {}\n")

    editor.text = "changed again\n"
    let revision = editor.textRevision
    browser.discardAll()
    #expect(editor.text == "fn main() {}\n" && editor.textRevision == revision + 1)

    editor.text = "failing\n"
    source.failures["#save"] = WorkspaceFailure(.forbidden, message: "Read-only")
    #expect(await browser.saveAll() == ["src/main.rs"])
  }
}

#if os(macOS)
  import OmnigentPlatform

  // MARK: - HTML Comments

  @MainActor
  @Suite("HTML preview comments")
  struct HTMLCommentTests {
    @Test("HTML bridge parses valid messages and rejects malformed payloads")
    func messages() {
      #expect(HTMLBridgeMessage.parse(["type": "ready"]) == .ready)
      #expect(
        HTMLBridgeMessage.parse(["type": "selection", "text": "Aurora Sync", "occ": 1])
          == .selection(HTMLSelection(text: "Aurora Sync", occurrence: 1)))
      #expect(HTMLBridgeMessage.parse(["type": "selection", "text": " \n "]) == nil)
      #expect(HTMLBridgeMessage.parse(["type": "commentClick", "id": "c1"]) == .commentClick("c1"))
      #expect(HTMLBridgeMessage.parse(["type": "commentClick", "id": ""]) == nil)
      #expect(HTMLBridgeMessage.parse(["type": "selectionCleared"]) == .selectionCleared)
      #expect(HTMLBridgeMessage.parse(["type": "zoom", "action": "in"]) == .zoom(.zoomIn))
      #expect(HTMLBridgeMessage.parse(["type": "zoom", "action": "sideways"]) == nil)
    }

    @Test("HTML spans map source lines and match existing comments by occurrence")
    func spanAndExisting() {
      let source = "<h1>Title</h1>\n<p>Hello\n  world</p>\n"
      let span = FileTextSpan.html("Hello world", range: 18..<31, in: source, path: "site/a.html")
      #expect(span.start == 18 && span.end == 31 && span.firstLine == 2 && span.lastLine == 3)
      let missing = FileTextSpan.html("gone", range: nil, in: source, path: "site/a.html")
      #expect(missing.start == 0 && missing.firstLine == 1)

      var first = ReviewFixtures.comment("c1", anchor: "Aurora  Sync")
      first.htmlOccurrence = 0
      var second = ReviewFixtures.comment("c2", anchor: "Aurora Sync")
      second.htmlOccurrence = 1
      var sent = ReviewFixtures.comment("c3", anchor: "Sent text", isOpen: false)
      sent.htmlOccurrence = 0
      let review = HTMLPreviewReview(
        path: "a.html", review: ReviewFixtures.context(comments: [first, second, sent]),
        source: SampleWorkspaceDataSource(), isDirty: false, selectedCommentID: .constant("c3"),
        comment: { _ in }, show: { _ in })
      #expect(
        review.existingComment(on: HTMLSelection(text: "Aurora\nSync", occurrence: 1))?.id == "c2")
      #expect(review.existingComment(on: HTMLSelection(text: "Sent text", occurrence: 0)) == nil)
      #expect(review.marks.map(\.id) == ["c1", "c2", "c3"])
    }
  }
#endif
