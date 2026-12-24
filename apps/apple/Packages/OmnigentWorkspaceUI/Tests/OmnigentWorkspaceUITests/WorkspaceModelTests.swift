import Foundation
import OmnigentCoreFFI
@testable import OmnigentWorkspaceUI
import Testing

#if os(macOS)
  import OmnigentViewTesting
#endif

@Suite("File tree")
struct FileTreeModelTests {
  @Test("loads the root once and expands directories lazily")
  func lazyLoading() async {
    let source = SampleWorkspaceDataSource()
    let tree = FileTreeModel(source: source)
    tree.showsHidden = true
    #expect(tree.rows.map(\.id) == ["#loading"])
    await tree.loadRoot()
    await tree.loadRoot()
    #expect(source.requests == ["list "] && tree.rows.compactMap(\.entry).count == 7)
    await tree.expand("src")
    #expect(source.requests == ["list ", "list src"])
    let srcRows = tree.rows.filter { $0.directory == "src" }
    #expect(srcRows.allSatisfy { $0.depth == 1 })
    tree.collapse("src")
    await tree.expand("src")
    #expect(source.requests.count == 2)
  }

  @Test("pages long directories with a load-more row")
  func pagination() async {
    let source = SampleWorkspaceDataSource(pageSize: 3)
    let tree = FileTreeModel(source: source)
    tree.showsHidden = true
    await tree.loadRoot()
    #expect(tree.rows.compactMap(\.entry).map(\.name) == [".git", "assets", "docs"])
    #expect(tree.rows.last?.content == .loadMore)
    await tree.loadMore("")
    await tree.loadMore("")
    #expect(tree.rows.compactMap(\.entry).count == 7 && tree.rows.last?.content != .loadMore)
  }

  @Test("shows failed or empty directories in place and retries failures")
  func failuresAndEmpty() async {
    let failure = WorkspaceFailure(.forbidden, message: "No access to src")
    let source = SampleWorkspaceDataSource(failures: ["src": failure])
    let tree = FileTreeModel(source: source)
    tree.showsHidden = true
    await tree.loadRoot()
    await tree.expand("src")
    #expect(tree.rows.contains { $0.content == .failure(failure) })
    source.failures = [:]
    await tree.retry("src")
    #expect(tree.rows.contains { $0.id == "src/main.rs" })
    await tree.expand(".git")
    #expect(tree.rows.contains { $0.id == ".git#empty" })

    let rootTree = FileTreeModel(source: SampleWorkspaceDataSource(failures: ["": failure]))
    await rootTree.loadRoot()
    #expect(rootTree.rootFailure == failure)
  }

  @Test("keyboard navigation moves, expands, steps out, and opens files")
  func keyboard() async {
    let tree = FileTreeModel(source: SampleWorkspaceDataSource())
    tree.showsHidden = true
    var opened: [String] = []
    tree.onOpen = { opened.append($0.path) }
    await tree.loadRoot()
    tree.moveSelection(by: 1)
    #expect(tree.selection == ".git")
    tree.moveSelection(by: 3)
    #expect(tree.selection == "src")
    await tree.stepIn()
    await tree.stepIn()
    #expect(tree.selection == "src/util")
    tree.moveSelection(by: 3)
    await tree.activateSelection()
    #expect(opened == ["src/main.rs"])
    tree.stepOut()
    #expect(tree.selection == "src")
    tree.stepOut()
    #expect(!tree.expanded.contains("src"))
  }

  @Test("reveal expands ancestors and refresh re-reads expanded directories only")
  func revealAndRefresh() async {
    let source = SampleWorkspaceDataSource()
    let tree = FileTreeModel(source: source)
    await tree.loadRoot()
    await tree.reveal("src/util/mod.rs")
    #expect(tree.expanded == ["src", "src/util"] && tree.selection == "src/util/mod.rs")
    await tree.expand("docs")
    tree.collapse("docs")
    let before = source.requests.count
    await tree.refresh()
    #expect(Array(source.requests.dropFirst(before)) == ["list ", "list src", "list src/util"])
  }

  @Test("hidden entries stay hidden until enabled and path filter searches unexpanded folders")
  func hiddenAndFilter() async {
    let source = SampleWorkspaceDataSource()
    let tree = FileTreeModel(source: source)
    await tree.loadRoot()
    #expect(!tree.rows.contains { $0.id == ".git" || $0.id == ".gitignore" })
    tree.showsHidden = true
    #expect(tree.rows.contains { $0.id == ".gitignore" })
    tree.filter = "mod"
    await tree.searchNow()
    #expect(tree.rows.map(\.id) == ["src/util/mod.rs"])
    tree.filter = "nothing-matches"
    await tree.searchNow()
    #expect(tree.rows.map(\.id) == ["#search-none"])
    tree.filter = ""
    await tree.searchNow()
    #expect(tree.rows.contains { $0.id == "README.md" } && !tree.expanded.contains("src"))
  }
}

@Suite("File previews")
struct FilePreviewTests {
  @Test("extension classification chooses markdown, html, notebook, or source")
  func kinds() {
    #expect(FilePreviewKind.of(path: "docs/README.md") == .markdown)
    #expect(FilePreviewKind.of(path: "site/Index.HTML") == .html)
    #expect(FilePreviewKind.of(path: "logo.svg") == .html)
    #expect(FilePreviewKind.of(path: "analysis.ipynb") == .notebook)
    #expect(FilePreviewKind.of(path: "src/main.rs") == nil)
    #expect(FilePreviewKind.of(path: "Makefile") == nil)
  }

  @Test("notebook parser extracts cell sources, outputs, and errors")
  func notebook() throws {
    let json = """
      {"cells": [
        {"cell_type": "markdown", "source": ["# Title\\n", "Intro"]},
        {"cell_type": "code", "source": "print(1)", "outputs": [
          {"output_type": "stream", "text": ["1\\n"]},
          {"output_type": "execute_result", "data": {"text/plain": "2"}},
          {"output_type": "error", "ename": "ValueError", "evalue": "bad"}]}
      ]}
      """
    let cells = try NotebookCells.parse(json).get()
    #expect(cells.map(\.kind) == [.markdown, .code])
    #expect(cells[0].source == "# Title\nIntro")
    #expect(cells[1].outputs == ["1\n", "2", "ValueError: bad"])
    #expect(
      NotebookCells.parse("{\"cells\": [")
        == .failure(NotebookCells.Failure(message: "The notebook is not valid JSON.")))
    #expect(NotebookCells.parse("{}") == .failure(.init(message: "The notebook has no cells.")))
  }
}

@Suite("Search, changes and documents")
struct WorkspaceModelTests {
  @Test("content search keeps searched query, selects first match, and reports failures")
  func search() async {
    let source = SampleWorkspaceDataSource()
    let model = ContentSearchModel(source: source)
    await model.search()
    #expect(model.state == .idle)
    model.query.query = "Fixture Needle"
    await model.search()
    #expect(model.state.value?.matchCount == 7 && model.selection == "README.md:3:1")
    model.moveSelection(by: 1)
    #expect(model.selection == "README.md:5:7")

    source.searchFailure = WorkspaceFailure(.searchFailed, message: "regex parse error")
    model.query = ContentSearchQuery(query: "(unclosed", regex: true)
    await model.search()
    #expect(model.state.failure?.message == "regex parse error")
  }

  @Test("changes reload keeps valid selections and clears removed ones")
  func changes() async {
    let model = ChangesModel(source: SampleWorkspaceDataSource())
    await model.reload()
    #expect(model.state.value?.totals.files == 4)
    model.moveSelection(by: 1)
    #expect(model.selection == "src/new_file.rs")
    await model.reload()
    #expect(model.selection == "src/new_file.rs")
    model.selection = "gone.txt"
    await model.reload()
    #expect(model.selection == nil)
  }

  @Test("documents open as tabs, update line citations, and activate neighbours on close")
  func documentTabsAndReveal() async {
    let browser = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await browser.open(.file(path: "README.md", line: nil))
    await browser.open(.diff(path: "src/lib.rs"))
    await browser.open(.file(path: "src/main.rs", line: nil))
    await browser.open(.file(path: "README.md", line: 4))
    #expect(
      browser.openDocuments.map(\.tabID) == ["file:README.md", "diff:src/lib.rs", "file:src/main.rs"])
    let read = browser.file.value
    browser.reveal(line: 3)
    #expect(browser.document == .file(path: "README.md", line: 3) && browser.file.value == read)

    await browser.close(.file(path: "README.md", line: nil))
    #expect(browser.document == .diff(path: "src/lib.rs"))
    await browser.close(.file(path: "src/main.rs", line: nil))
    #expect(browser.document == .diff(path: "src/lib.rs"))
    browser.hideDocument()
    #expect(browser.document == nil && browser.openDocuments.count == 1)
    await browser.open(.diff(path: "README.md"))
    #expect(browser.diff.failure?.kind == .notChanged)
  }

  @Test("UTF-16 and UTF-8 ranges reject split scalar boundaries and sample diffs pair rows")
  func rangesAndSplitRows() throws {
    let text = "\u{1F600} fixture needle again."
    #expect(TextRange(start: 3, end: 17).utf16Range(in: text).map { String(text[$0]) } == "fixture needle")
    #expect(TextRange(start: 5, end: 19).utf8Range(in: text).map { String(text[$0]) } == "fixture needle")
    #expect(TextRange(start: 1, end: 2).utf16Range(in: text) == nil)
    #expect(TextRange(start: 1, end: 2).utf8Range(in: "é!") == nil)

    let rows = WorkspaceSamples.libDiff.splitRows
    guard case .line(let left?, let right?) = rows[1] else {
      Issue.record("expected a paired row, got \(rows[1])")
      return
    }
    #expect(left.kind == .removed && right.kind == .added)
    #expect(left.changed == TextRange(start: 19, end: 19))
    #expect(right.changed == TextRange(start: 19, end: 51))
  }

  @Test("complete previews provide file contents while clipped or binary files refuse")
  func fileContents() async throws {
    let source = SampleWorkspaceDataSource()
    let text = try await source.fileContents(WorkspaceSamples.mainFile.path)
    guard case .text(let preview) = WorkspaceSamples.mainFile.preview else {
      Issue.record("expected text sample")
      return
    }
    #expect(text.data == Data(preview.text.utf8) && !text.truncated)
    let image = try await source.fileContents(WorkspaceSamples.logoFile.path)
    #expect(image.data == Data(base64Encoded: WorkspaceSamples.logoBase64))
    for path in [WorkspaceSamples.generatedFile.path, WorkspaceSamples.binaryFile.path] {
      await #expect(throws: WorkspaceFailure.self) { try await source.fileContents(path) }
    }
  }
}

@Suite("Syntax highlighting")
struct SyntaxHighlighterTests {
  private func tokens(_ line: String, _ language: SyntaxLanguage) -> [(SyntaxToken, String)] {
    let units = Array(line.utf16)
    return SyntaxHighlighter(language: language).spans(in: line).map {
      ($0.token, String(decoding: units[$0.range], as: UTF16.self))
    }
  }

  private func textTokens(_ text: String, _ language: SyntaxLanguage) -> [(SyntaxToken, String)] {
    let units = Array(text.utf16)
    return SyntaxHighlighter(language: language).spans(inText: text).map {
      ($0.token, String(decoding: units[$0.range], as: UTF16.self))
    }
  }

  @Test("keywords, strings, numbers, types and comments across language families")
  func singleLineLanguages() {
    let found = tokens("pub fn greet(n: u32) -> String { \"hi \\\"x\\\"\" } // 42", .rust)
    #expect(found.map(\.0) == [.keyword, .keyword, .type, .string, .comment])
    #expect(tokens("let x = 1_000.5;", .swift).map(\.0) == [.keyword, .number])
    #expect(tokens("total2 = x", .python).isEmpty)
    #expect(tokens("func main() // x", .go).map(\.0) == [.keyword, .comment])
    #expect(tokens("SELECT x -- note", .sql).map(\.0) == [.keyword, .comment])
    #expect(tokens("echo 1 # done", .php).map(\.0) == [.keyword, .number, .comment])
    #expect(tokens("true 'x'", .json).map(\.0) == [.keyword])
    #expect(tokens("```swift", .markdown).map(\.0) == [.string])
    #expect(tokens("> a quote", .markdown).map(\.0) == [.comment])
  }

  @Test("whole texts carry block comments and multi-line strings across lines")
  func multiline() {
    let swift = textTokens("/* one\ntwo */ let x = \"\"\"\nhi\n\"\"\"", .swift)
    #expect(swift.map(\.0) == [.comment, .keyword, .string])
    let python = textTokens("'''doc\nstring'''\nx = 'a' # c\ny", .python)
    #expect(python.map(\.0) == [.string, .string, .comment])
    #expect(textTokens("const s = `a\nb`", .typescript).map(\.1) == ["const", "`a\nb`"])
    #expect(textTokens("x = \"open\ny = 1", .python).map(\.1) == ["\"open", "1"])
    #expect(textTokens("<!-- a\nb --><p>", .html).map(\.0) == [.comment])
    #expect(SyntaxLanguage(fenceName: "ts") == .typescript)
    #expect(SyntaxLanguage(fenceName: "Python") == .python)
    #expect(SyntaxLanguage(fenceName: "brainfuck") == nil)
  }
}

#if os(macOS)
  @MainActor
  @Suite("Workspace model edge cases")
  struct WorkspaceModelGapsTests {
    private final class SaveGate {
      var written: [String] = []
      var release: CheckedContinuation<Void, Never>?
      var isWaiting: Bool { release != nil }
    }

    @Test("typing during an in-flight save marks dirty and schedules a follow-up save")
    func editDuringSave() async throws {
      let gate = SaveGate()
      let write: (String, String?) async throws(WorkspaceFailure) -> FileSaveResult = { text, _ in
        gate.written.append(text)
        if gate.written.count == 1 {
          await withCheckedContinuation { gate.release = $0 }
        }
        return .saved
      }
      let editor = FileEditor(path: "a.txt", text: "one", lineEnding: .lf, write: write)
      editor.autosaveDelay = nil
      editor.text = "two"
      editor.autosaveDelay = .milliseconds(1)
      let firstSave = Task { await editor.save() }
      #expect(await MainLoop.waitUntil(timeout: .seconds(5)) { gate.isWaiting })
      editor.text = "three"
      #expect(editor.status == .saving)
      gate.release?.resume()
      await firstSave.value
      #expect(await MainLoop.waitUntil(timeout: .seconds(5)) { gate.written.count == 2 })
      #expect(gate.written == ["two", "three"])
      #expect(await MainLoop.waitUntil(timeout: .seconds(5)) { editor.status == .saved })
    }
  }
#endif
