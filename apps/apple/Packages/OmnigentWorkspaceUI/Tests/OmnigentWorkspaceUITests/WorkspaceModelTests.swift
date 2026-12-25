import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentWorkspaceUI

#if os(macOS)
  import OmnigentPlatform
  import OmnigentViewTesting
#endif

@Suite("File tree model")
struct FileTreeModelTests {
  private static let entries: [String: [WorkspaceEntry]] = [
    "": [
      .init(path: "src", kind: .directory), .init(path: "dots", kind: .directory),
      .init(path: "z.txt", kind: .file, size: 3),
    ],
    "src": [
      .init(path: "src/.hidden", kind: .file, size: 1),
      .init(path: "src/zeta.rs", kind: .file, size: 1),
      .init(path: "src/alpha.rs", kind: .file, size: 9),
    ], "dots": [.init(path: "dots/.a", kind: .file)],
  ]
  private func find(_ tree: FileTreeModel, _ qry: String) async {
    tree.filter = qry
    await tree.searchNow()
  }
  @Test func loadingPaginationFailuresKeyboardAndRefresh() async {
    let src = SampleSrc()
    let tree = FileTreeModel(source: src)
    let ids = { tree.rows.map(\.id) }
    var opened: [String] = []
    tree.onOpen = { opened.append($0.path) }
    #expect(ids() == ["#loading"])
    for _ in 0..<2 { await tree.loadRoot() }
    #expect(src.requests == ["list "] && !ids().contains(".git") && !ids().contains(".gitignore"))
    tree.showsHidden = true
    #expect(tree.rows.compactMap(\.entry).count == 7 && ids().contains(".gitignore"))
    for (qry, exp) in [("mod", ["src/util/mod.rs"]), ("nothing-matches", ["#search-none"])] {
      await find(tree, qry)
      #expect(ids() == exp)
    }
    await find(tree, "")
    #expect(ids().contains("README.md") && !tree.expanded.contains("src"))
    await tree.expand("src")
    let lists = src.requests.filter { $0.hasPrefix("list") }
    #expect(
      lists == ["list ", "list src"]
        && tree.rows.filter { $0.directory == "src" }.allSatisfy { $0.depth == 1 })
    tree.collapse("src")
    await tree.expand("src")
    #expect(src.requests.filter { $0.hasPrefix("list") }.count == lists.count)
    tree.collapse("src")
    tree.moveSelection(by: 1)
    #expect(tree.selection == ".git")
    tree.moveSelection(by: 3)
    for _ in 0..<2 { await tree.stepIn() }
    #expect(tree.selection == "src/util")
    tree.moveSelection(by: 3)
    await tree.activateSelection()
    tree.stepOut()
    #expect(opened == ["src/main.rs"] && tree.selection == "src")
    tree.stepOut()
    #expect(!tree.expanded.contains("src"))
    await tree.reveal("src/util/mod.rs")
    #expect(tree.expanded == ["src", "src/util"] && tree.selection == "src/util/mod.rs")
    await tree.expand("docs")
    tree.collapse("docs")
    let before = src.requests.count
    await tree.refresh()
    #expect(Array(src.requests.dropFirst(before)) == ["list ", "list src", "list src/util"])
    let paged = FileTreeModel(source: SampleSrc(pageSize: 3))
    paged.showsHidden = true
    await paged.loadRoot()
    #expect(
      paged.rows.compactMap(\.entry).map(\.name) == [".git", "assets", "docs"]
        && paged.rows.last?.content == .loadMore)
    for _ in 0..<2 { await paged.loadMore("") }
    #expect(paged.rows.compactMap(\.entry).count == 7 && paged.rows.last?.content != .loadMore)
    let err = WSFail(.forbidden, message: "No access")
    let failSrc = SampleSrc(failures: ["src": err])
    let failTree = FileTreeModel(source: failSrc)
    failTree.showsHidden = true
    await failTree.loadRoot()
    await failTree.expand("src")
    #expect(failTree.rows.contains { $0.content == .failure(err) })
    failSrc.failures = [:]
    await failTree.retry("src")
    await failTree.expand(".git")
    let rootTree = FileTreeModel(source: SampleSrc(failures: ["": err]))
    await rootTree.loadRoot()
    #expect(
      failTree.has("src/main.rs") && failTree.has(".git#empty") && rootTree.rootFailure == err)
  }
  @Test func activationScopeSearchStatesAndDebounce() async throws {
    let src = ListedSource(Self.entries)
    let tree = FileTreeModel(source: src)
    var opened: [String] = []
    tree.onOpen = { opened.append($0.path) }
    await tree.loadRoot()
    tree.selection = "z.txt"
    await tree.activateSelection()
    tree.selection = "src"
    await tree.activateSelection()
    #expect(opened == ["z.txt"] && tree.expanded == ["src"])
    await tree.activateSelection()
    #expect(tree.expanded.isEmpty)
    for _ in 0..<2 { await tree.stepIn() }
    #expect(tree.selection == "src/alpha.rs")
    await tree.toggle("src")
    #expect(tree.selection == "src")
    tree.selection = "dots"
    for _ in 0..<2 { await tree.stepIn() }
    #expect(tree.selection == "dots")
    await tree.showFolder("src")
    #expect(tree.rows.compactMap(\.entry).map(\.path) == ["src/alpha.rs", "src/zeta.rs"])
    tree.selection = "src/alpha.rs"
    tree.stepOut()
    #expect(tree.selection == "src/alpha.rs")
    tree.searchDelay = .seconds(60)
    await find(tree, "alpha")
    #expect(src.searchedFolders == ["src"])
    await tree.reveal("src/.hidden")
    #expect(tree.root == "src" && tree.selection == "src/.hidden" && !tree.isSearching)
    await tree.reveal("z.txt")
    #expect(tree.root.isEmpty && tree.selection == "z.txt")
    src.matches = PathSearchResult(entries: [.init(path: "src", kind: .directory)])
    await find(tree, "sr")
    tree.selection = "src"
    await tree.activateSelection()
    #expect(tree.filter.isEmpty && tree.expanded == ["src"] && tree.has("src/alpha.rs"))
    src.matches = PathSearchResult(entries: [])
    src.failure = WSFail(.searchFailed, message: "Boom")
    await find(tree, "x")
    #expect(tree.rows.map(\.id) == ["#search-failure"])
    src.failure = nil
    await tree.searchNow()
    #expect(tree.rows.map(\.content) == [.note("No matching files")])
    await find(tree, "  ")
    #expect(tree.search == .idle)
    tree.searchDelay = .milliseconds(1)
    (tree.filter, tree.filter, tree.include, tree.exclude) = ("z", "zz", "*.txt", "b")
    for _ in 0..<500 where !src.requests.contains("search zz") {
      try await Task.sleep(for: .milliseconds(2))
    }
    #expect(src.requests.contains("search zz") && !src.requests.contains("search z"))
  }
}

@Suite("Workspace models, previews, and syntax")
struct WorkspaceModelTests {
  @Test func previewsNotebooksRangesFileContentsAndSyntax() async throws {
    for (path, exp) in [
      ("docs/README.md", FilePreviewKind.markdown), ("site/Index.HTML", .html), ("logo.svg", .html),
      ("analysis.ipynb", .notebook), ("out/r.CSV", .dataTable), ("a.tsv", .dataTable),
      (".csv", nil), ("a.csv.md", .markdown), ("src/main.rs", nil), ("Makefile", nil),
    ] { #expect(FilePreviewKind.of(path: path) == exp) }
    let nbJson =
      "{\"cells\":[{\"cell_type\":\"markdown\",\"source\":[\"# Title\\n\",\"Intro\"]},{\"cell_type\":\"code\",\"source\":\"print(1)\",\"outputs\":[{\"output_type\":\"stream\",\"text\":[\"1\\n\"]},{\"output_type\":\"execute_result\",\"data\":{\"text/plain\":\"2\"}},{\"output_type\":\"error\",\"ename\":\"ValueError\",\"evalue\":\"bad\"}]}]}"
    let cells = try NotebookCells.parse(nbJson).get()
    #expect(
      cells.map(\.kind) == [.markdown, .code] && cells[0].source == "# Title\nIntro"
        && cells[1].outputs == ["1\n", "2", "ValueError: bad"])
    #expect(NotebookCells.parse("{") == .failure(.init(message: "The notebook is not valid JSON.")))
    #expect(NotebookCells.parse("{}") == .failure(.init(message: "The notebook has no cells.")))
    let txt = "\u{1F600} fixture needle again."
    if case .line(let lhs?, let rhs?) = Samples.libDiff.splitRows[1] {
      #expect(
        lhs.kind == .removed && rhs.kind == .added && lhs.changed == .init(start: 19, end: 19)
          && rhs.changed == .init(start: 19, end: 51))
    } else {
      Issue.record("expected paired row")
    }
    let src = SampleSrc()
    let (main, img) = (
      try await src.fileContents(Samples.mainFile.path),
      try await src.fileContents(Samples.logoFile.path)
    )
    if case .text(let preview) = Samples.mainFile.preview {
      #expect(!main.truncated && main.data == Data(preview.text.utf8))
    } else {
      Issue.record("expected text sample")
    }
    #expect(
      TextRange(start: 3, end: 17).utf16Range(in: txt).map { String(txt[$0]) } == "fixture needle")
    #expect(
      TextRange(start: 5, end: 19).utf8Range(in: txt).map { String(txt[$0]) } == "fixture needle")
    #expect(
      TextRange(start: 1, end: 2).utf16Range(in: txt) == nil
        && TextRange(start: 1, end: 2).utf8Range(in: "é!") == nil)
    #expect(img.data == Data(base64Encoded: Samples.logoBase64))
    for path in [Samples.generatedFile.path, Samples.binaryFile.path] {
      await #expect(throws: WSFail.self) { try await src.fileContents(path) }
    }
    func tok(_ inp: String, _ lang: SyntaxLanguage, multi: Bool = false) -> [(SyntaxToken, String)]
    {
      let (units, hltr) = (Array(inp.utf16), SyntaxHighlighter(language: lang))
      return (multi ? hltr.spans(inText: inp) : hltr.spans(in: inp)).map {
        ($0.token, String(decoding: units[$0.range], as: UTF16.self))
      }
    }
    for (inp, lang, multi, exp) in [
      (
        "pub fn greet(n: u32) -> String { \"hi \\\"x\\\"\" } // 42", SyntaxLanguage.rust, false,
        [SyntaxToken.keyword, .keyword, .type, .string, .comment]
      ),
      ("let x = 1_000.5;", .swift, false, [.keyword, .number]), ("total2 = x", .python, false, []),
      ("func main() // x", .go, false, [.keyword, .comment]),
      ("SELECT x -- note", .sql, false, [.keyword, .comment]),
      ("echo 1 # done", .php, false, [.keyword, .number, .comment]),
      ("true 'x'", .json, false, [.keyword]),
      ("```swift", .markdown, false, [.string]), ("> a quote", .markdown, false, [.comment]),
      ("/* one\ntwo */ let x = \"\"\"\nhi\n\"\"\"", .swift, true, [.comment, .keyword, .string]),
      ("'''doc\nstring'''\nx = 'a' # c\ny", .python, true, [.string, .string, .comment]),
      ("<!-- a\nb --><p>", .html, true, [.comment]),
    ] { #expect(tok(inp, lang, multi: multi).map(\.0) == exp) }
    #expect(tok("const s = `a\nb`", .typescript, multi: true).map(\.1) == ["const", "`a\nb`"])
    #expect(tok("x = \"open\ny = 1", .python, multi: true).map(\.1) == ["\"open", "1"])
    for (fence, exp) in [
      ("ts", SyntaxLanguage.typescript), ("Python", .python), ("brainfuck", nil),
    ] {
      #expect(SyntaxLanguage(fenceName: fence) == exp)
    }
  }
  @Test func searchChangesDocumentTabsVisitsAndSaveGate() async throws {
    let src = SampleSrc()
    let search = ContentSearchModel(source: src)
    await search.search()
    #expect(search.state == .idle)
    search.query.query = "Fixture Needle"
    await search.search()
    #expect(search.state.value?.matchCount == 7 && search.selection == "README.md:3:1")
    search.moveSelection(by: 1)
    #expect(search.selection == "README.md:5:7")
    (src.searchFailure, search.query) = (
      WSFail(.searchFailed, message: "regex parse error"), .init(query: "(unclosed", regex: true)
    )
    await search.search()
    #expect(search.state.failure?.message == "regex parse error")
    let changes = ChangesModel(source: SampleSrc())
    await changes.reload()
    #expect(changes.state.value?.totals.files == 4)
    changes.moveSelection(by: 1)
    await changes.reload()
    #expect(changes.selection == "src/new_file.rs")
    changes.selection = "gone.txt"
    await changes.reload()
    #expect(
      changes.selection == nil
        && WorkspaceFileBreadcrumbs.segments("src/util/mod.rs") == [
          "src", "src/util", "src/util/mod.rs",
        ])
    let browser = Browser(source: SampleSrc())
    let doc: (String, UInt64?) -> WorkspaceDocument = { .file(path: $0, line: $1) }
    let (first, other) = (doc("README.md", 4), doc("src/main.rs", nil))
    await browser.open(first)
    let edit = try #require(browser.editors[first.path])
    (edit.autosaveDelay, edit.text) = (nil, edit.text + " changed")
    await browser.chooseFile(other.path)
    #expect(browser.document == first && browser.openDocuments == [first])
    await browser.finishVisit(try #require(browser.pendingFileVisit), save: false)
    #expect(!edit.isDirty && browser.openDocuments == [other])
    for (fwd, exp) in [(false, [first]), (true, [other])] {
      await browser.moveFileHistory(forward: fwd)
      #expect(browser.openDocuments == exp)
    }
    for target in [doc("README.md", nil), .diff(path: "src/lib.rs"), first] {
      await browser.open(target)
    }
    #expect(
      browser.openDocuments.map(\.tabID) == [
        "file:src/main.rs", "file:README.md", "diff:src/lib.rs",
      ])
    let read = browser.file.value
    browser.reveal(line: 3)
    #expect(browser.document == doc("README.md", 3) && browser.file.value == read)
    for target in [doc("README.md", nil), other] {
      await browser.close(target)
      #expect(browser.document == .diff(path: "src/lib.rs"))
    }
    browser.hideDocument()
    #expect(browser.document == nil && browser.openDocuments.count == 1)
    await browser.open(.diff(path: "README.md"))
    #expect(browser.diff.failure?.kind == .notChanged)
    #if os(macOS)
      final class SaveGate {
        var written: [String] = []
        var release: CheckedContinuation<Void, Never>?
      }
      let gate = SaveGate()
      let gated = FileEditor(path: "a.txt", text: "one", lineEnding: .lf) { content, _ in
        gate.written.append(content)
        if gate.written.count == 1 { await withCheckedContinuation { gate.release = $0 } }
        return .saved
      }
      (gated.autosaveDelay, gated.text, gated.autosaveDelay) = (nil, "two", .milliseconds(1))
      let firstSave = Task { await gated.save() }
      #expect(await MainLoop.waitUntil(timeout: .seconds(5)) { gate.release != nil })
      gated.text = "three"
      #expect(gated.status == .saving)
      gate.release?.resume()
      await firstSave.value
      #expect(
        await MainLoop.waitUntil(timeout: .seconds(5)) {
          gate.written == ["two", "three"] && gated.status == .saved
        })
    #endif
  }
}

@Suite("File editing, comments, and review models")
struct FileReviewModelTests {
  private func editor(
    _ src: SampleSrc, path: String = "notes.md", text: String, ending: LineEnding = .lf
  ) -> FileEditor {
    let edit = FileEditor(path: path, text: text, lineEnding: ending) { text, base throws(WSFail) in
      try await src.save(path, text: text, base: base)
    }
    edit.autosaveDelay = nil
    return edit
  }
  @Test func editorSavesConflictsLineEndingsSpansAndSort() async throws {
    let src = SampleSrc()
    src.savedTexts["notes.md"] = "one\n"
    let edit = editor(src, text: "one\n")
    #expect(edit.status == .clean)
    edit.text = "two\n"
    #expect(edit.status == .unsaved && edit.isDirty)
    await edit.save()
    #expect(src.savedTexts["notes.md"] == "two\n" && edit.status == .saved && !edit.isDirty)
    (src.failures["#save"], edit.text) = (WSFail(.forbidden, message: "Read-only"), "three\n")
    await edit.save()
    #expect(edit.status == .failed("Read-only") && edit.isDirty)
    (src.failures, src.savedTexts["notes.md"]) = ([:], "theirs\n")
    await edit.save()
    #expect(edit.conflict == .init(latest: "theirs\n") && src.savedTexts["notes.md"] == "theirs\n")
    await edit.save(force: true)
    #expect(src.savedTexts["notes.md"] == "three\n" && edit.conflict == nil)
    edit.text = "mine\n"
    edit.serverChanged("agent\n")
    #expect(edit.conflict?.latest == "agent\n")
    edit.loadLatest()
    #expect(edit.text == "agent\n" && !edit.isDirty)
    edit.serverChanged("again\n")
    #expect(edit.text == "again\n" && edit.conflict == nil)
    let delEdit = FileEditor(path: "del.txt", text: "old\n", lineEnding: .lf) { _, _ in
      .conflict(latest: nil)
    }
    (delEdit.autosaveDelay, delEdit.text) = (nil, "mine\n")
    await delEdit.save()
    #expect(delEdit.conflict == .init(latest: nil))
    delEdit.loadLatest()
    #expect(delEdit.conflict == nil && delEdit.text == "old\n")
    src.savedTexts["win.txt"] = "a\r\nb\r\n"
    let crlf = editor(src, path: "win.txt", text: "a\r\nb\r\n", ending: .crlf)
    #expect(crlf.text == "a\nb\n")
    crlf.text = "a\nc\n"
    await crlf.save()
    #expect(src.savedTexts["win.txt"] == "a\r\nc\r\n" && crlf.conflict == nil)
    #if os(macOS)
      var autoWrites: [String] = []
      let autoEd = FileEditor(path: "a.txt", text: "a", lineEnding: .lf) { content, _ in
        await Task.yield()
        autoWrites.append(content)
        return .saved
      }
      (autoEd.autosaveDelay, autoEd.text, autoEd.text) = (.milliseconds(1), "b", "c")
      _ = await MainLoop.waitUntil(timeout: .seconds(5)) { !autoWrites.isEmpty }
      #expect(autoWrites == ["c"])
    #endif
    let txt = "é one\ntwo three\nfour\n"
    let oneRange = try #require(txt.range(of: "one"))
    let threeRange = try #require(txt.range(of: "three"))
    let span = try #require(
      FileTextSpan.selection(oneRange.lowerBound..<threeRange.upperBound, in: txt, path: "a.txt"))
    let line = try #require(FileTextSpan.line(2, in: "a\r\nbc\r\n", path: "w.txt"))
    let crlfTxt = "ab\ncd\nef"
    let crlfRange = try #require(crlfTxt.range(of: "cd\ne"))
    let crlfSpan = try #require(
      FileTextSpan.selection(crlfRange, in: crlfTxt, path: "w.txt", crlf: true))
    #expect(span.start == 2 && span.end == 15 && span.reference == "a.txt:1-2")
    let nlRange = try #require(txt.range(of: "\n"))
    #expect(FileTextSpan.selection(nlRange, in: txt, path: "a.txt") == nil)
    #expect(line.start == 3 && line.end == 5 && line.text == "bc")
    #expect(crlfSpan.start == 4 && crlfSpan.end == 9 && crlfSpan.text == "cd\r\ne")
    let now = Date(timeIntervalSince1970: 1_000)
    let entries = [
      WorkspaceEntry(path: "c.rs", kind: .file, modifiedAt: now),
      .init(path: "a.txt", kind: .file, size: 10, modifiedAt: now.addingTimeInterval(-5)),
      .init(path: "z", kind: .directory), .init(path: "b.md", kind: .file, size: 30),
    ]
    for (sort, exp) in [
      (FileTreeSort.name, ["z", "a.txt", "b.md", "c.rs"]), (.size, ["z", "b.md", "a.txt", "c.rs"]),
      (.lastEdited, ["z", "c.rs", "a.txt", "b.md"]), (.type, ["z", "b.md", "c.rs", "a.txt"]),
    ] { #expect(sort.sorted(entries).map(\.path) == exp) }
  }
  @Test func commentsLifecycleMarksSaveDiscardAndClose() async throws {
    let (src, path) = (SampleSrc(), "src/main.rs")
    let browser = Browser(source: src)
    let list = { browser.comments[path]?.value ?? [] }
    await browser.open(.file(path: path, line: nil))
    try await browser.addComment(
      "Why?", on: try #require(FileTextSpan.line(2, in: Samples.mainText, path: path)))
    let firstID = try #require(list().first?.id)
    try await browser.updateComment(firstID, on: path, body: "Why not lib?")
    try await browser.updateComment(firstID, on: path, open: false)
    #expect(list().first?.body == "Why not lib?" && list().first?.isOpen == false)
    try await browser.updateComment(firstID, on: path, open: true)
    #expect(list().first?.isOpen == true)
    try await browser.addComment(
      "Linked", on: try #require(FileTextSpan.line(3, in: Samples.mainText, path: path)))
    let linkID = try #require(list().first { $0.body == "Linked" }?.id)
    try await browser.updateComment(linkID, on: path, open: false)
    await browser.open(.file(path: path, line: nil), commentID: linkID)
    #expect(browser.linkedCommentID == linkID && browser.document == .file(path: path, line: 3))
    await browser.open(.file(path: path, line: 1))
    #expect(browser.linkedCommentID == nil)
    src.failures["#send"] = WSFail(.server, message: "Offline")
    await #expect(throws: WSFail.self) { try await browser.sendOpenComments(on: path) }
    #expect(list().filter(\.isOpen).map(\.id) == [firstID])
    src.failures["#send"] = nil
    try await browser.sendOpenComments(on: path)
    #expect(
      src.requests.last { $0.hasPrefix("send-comments") } == "send-comments \(firstID)"
        && list().allSatisfy { !$0.isOpen })
    try await browser.deleteComment(firstID, on: path)
    #expect(src.requests.contains("delete-comment \(firstID)"))
    func mkCmt(_ id: String, _ line: UInt64, _ rng: Range<UInt64>, open: Bool = true)
      -> FileCommentLine
    {
      var cmt = FileCommentLine(id: id, line: line, body: id, isOpen: open)
      cmt.sourceRange = rng
      return cmt
    }
    let lines = ["🙂one\r"[...], "two three"[...]]
    let (one, two, sent) = (
      mkCmt("first", 1, 1..<9), mkCmt("second", 2, 10..<15), mkCmt("sent", 2, 6..<9, open: false)
    )
    let marks = SourceCommentMark.lines(lines, comments: [one, two, sent], selected: nil)
    let row = try #require(marks[1])
    var attr = AttributedString("two three")
    SourceCommentMark.apply(row, to: &attr, selected: two.id)
    let links = attr.runs.compactMap(\.link).compactMap {
      SourceCommentMark.comment(for: $0, in: row)
    }
    #expect(marks[0] == [.init(id: "first", columns: 1..<4)] && links == ["first", "second"])
    #expect(row == [.init(id: "first", columns: 0..<3), .init(id: "second", columns: 4..<9)])
    #expect(
      SourceCommentMark.lines(lines, comments: [sent], selected: sent.id)[1] == [
        .init(id: "sent", columns: 0..<3)
      ])
    for bad in [
      "other:0", "workspace-comment://0", "workspace-comment:2", "workspace-comment:0?line=2",
    ] {
      #expect(SourceCommentMark.comment(for: try #require(URL(string: bad)), in: row) == nil)
    }
    let tabEd = try #require(browser.editors[path])
    (tabEd.autosaveDelay, tabEd.text) = (nil, "fn main() {}\n")
    let savedEmpty = await browser.saveAll().isEmpty
    #expect(
      UnsavedFileEdits.paths.contains(path) && savedEmpty
        && src.savedTexts[path] == "fn main() {}\n")
    tabEd.text = "changed\n"
    let rev = tabEd.textRevision
    browser.discardAll()
    #expect(tabEd.text == "fn main() {}\n" && tabEd.textRevision == rev + 1)
    (tabEd.text, src.failures["#save"]) = ("failing\n", WSFail(.forbidden, message: "Read-only"))
    #expect(await browser.saveAll() == [path])
    await browser.close(.file(path: path, line: nil))
    #expect(browser.pendingClose == .file(path: path, line: nil) && browser.unsavedPaths == [path])
    await browser.finishPendingClose(saving: false)
    #expect(browser.openDocuments.isEmpty && browser.editors[path] == nil)
    await browser.open(.file(path: "assets/logo.png", line: nil))
    #expect(browser.editors["assets/logo.png"] == nil)
  }
  #if os(macOS)
    @Test func htmlBridgeMessagesSpansAndExistingComments() {
      let sel = HTMLBridgeMessage.selection(.init(text: "Aurora Sync", occurrence: 1))
      for (body, exp) in [
        (["type": "ready"] as [String: Any], HTMLBridgeMessage.ready),
        (["type": "selection", "text": " \n "], nil),
        (["type": "selection", "text": "Aurora Sync", "occ": 1], sel),
        (["type": "commentClick", "id": "c1"], .commentClick("c1")),
        (["type": "commentClick", "id": ""], nil),
        (["type": "selectionCleared"], .selectionCleared),
        (["type": "zoom", "action": "in"], .zoom(.zoomIn)),
        (["type": "zoom", "action": "bad"], nil),
      ] { #expect(HTMLBridgeMessage.parse(body) == exp) }
      let html = "<h1>Title</h1>\n<p>Hello\n  world</p>\n"
      let span = FileTextSpan.html("Hello world", range: 18..<31, in: html, path: "site/a.html")
      let miss = FileTextSpan.html("gone", range: nil, in: html, path: "site/a.html")
      func occ(_ id: String, _ anchor: String, _ idx: Int, open: Bool = true) -> FileCommentLine {
        var cmt = RevFix.comment(id, anchor: anchor, isOpen: open)
        cmt.htmlOccurrence = idx
        return cmt
      }
      let cmts = [
        occ("c1", "Aurora  Sync", 0), occ("c2", "Aurora Sync", 1),
        occ("c3", "Sent text", 0, open: false),
      ]
      let rev = HTMLPreviewReview(
        path: "a.html", review: RevFix.context(comments: cmts), source: SampleSrc(), isDirty: false,
        selectedCommentID: .constant("c3"), comment: { _ in }, show: { _ in })
      #expect((span.start, span.end, span.firstLine, span.lastLine) == (18, 31, 2, 3))
      #expect(miss.start == 0 && miss.firstLine == 1 && rev.marks.map(\.id) == ["c1", "c2", "c3"])
      #expect(rev.existingComment(on: .init(text: "Aurora\nSync", occurrence: 1))?.id == "c2")
      #expect(rev.existingComment(on: .init(text: "Sent text", occurrence: 0)) == nil)
    }
  #endif
}
