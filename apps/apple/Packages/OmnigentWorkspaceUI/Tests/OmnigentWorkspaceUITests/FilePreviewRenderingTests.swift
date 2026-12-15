#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing
  import WebKit

  @testable import OmnigentWorkspaceUI

  /// What a previewable file renders as.
  @MainActor
  @Suite("File preview", .serialized)
  struct FilePreviewRenderingTests {
    private func hosted(
      _ kind: FilePreviewKind, _ text: String, renderer: WorkspaceMarkdownRenderer? = nil
    ) -> OffscreenWindow<NSView> {
      var context = NativeViewContext()
      context.workspaceMarkdownRenderer = renderer
      return OffscreenWindow(
        FilePreviewView(kind: kind, text: text).makeView(in: context), width: 600, height: 400)
    }

    @Test("a file's extension chooses its preview, in any case")
    func kinds() {
      #expect(FilePreviewKind.of(path: "a/READ.MD") == .markdown)
      #expect(FilePreviewKind.of(path: "a.markdown") == .markdown)
      #expect(FilePreviewKind.of(path: "a.mdx") == .markdown)
      #expect(FilePreviewKind.of(path: "a.html") == .html)
      #expect(FilePreviewKind.of(path: "a.htm") == .html)
      #expect(FilePreviewKind.of(path: "a.svg") == .html)
      #expect(FilePreviewKind.of(path: "a.ipynb") == .notebook)
      #expect(FilePreviewKind.of(path: "a.rs") == nil)
      #expect(FilePreviewKind.of(path: "Makefile") == nil)
    }

    @Test("view modes have titles")
    func modes() {
      #expect(FileViewMode.allCases.map(\.title) == ["Preview", "Source", "Edit"])
      #expect(FileViewMode.edit.id == .edit)
    }

    @Test("Markdown falls back to the system's when the host has no renderer")
    func markdownFallback() throws {
      let screen = hosted(.markdown, "**Bold** words")
      defer { screen.close() }
      #expect(try screen.shows("Bold words"))
    }

    @Test("the host's renderer draws Markdown")
    func markdownRenderer() throws {
      let renderer = WorkspaceMarkdownRenderer(id: "host") { text, _ in
        WorkspaceLabel("Rendered: \(text)")
      }
      #expect(renderer == WorkspaceMarkdownRenderer(id: "host") { _, _ in NSView() })
      #expect(renderer != WorkspaceMarkdownRenderer(id: "other") { _, _ in NSView() })
      let screen = hosted(.markdown, "words", renderer: renderer)
      defer { screen.close() }
      #expect(try screen.shows("Rendered: words"))
    }

    @Test("A large preview mounts visible groups and its contents jumps to an offscreen heading")
    func largePreviewJump() async throws {
      let preference = "workspace.markdownContents"
      let saved = UserDefaults.standard.object(forKey: preference)
      UserDefaults.standard.set(true, forKey: preference)
      defer { UserDefaults.standard.set(saved, forKey: preference) }
      let groups = (0..<80).map { id in
        WorkspaceMarkdownPreview.Group(id: id, title: id == 79 ? "Last heading" : nil, level: 1)
      }
      var drawn: Set<Int> = []
      let preview = WorkspaceMarkdownPreview(groups: groups) { group, _ in
        drawn.insert(group.id)
        let row = NativeStack(.vertical)
        row.append(WorkspaceLabel("Body group \(group.id)"), fixed: 105)
        return row
      }
      let renderer = WorkspaceMarkdownRenderer(
        id: "grouped", preparePreview: { _ in preview },
        render: { _, _ in WorkspaceLabel("Fallback") })
      var context = NativeViewContext()
      context.workspaceMarkdownRenderer = renderer
      let screen = OffscreenWindow(
        FilePreviewView(kind: .markdown, text: String(repeating: "a", count: 65_536))
          .makeView(in: context), width: 900, height: 500)
      defer { screen.close() }
      for _ in 0..<80 where !drawn.contains(0) {
        try await Task.sleep(for: .milliseconds(10))
        screen.settle()
      }
      #expect(drawn.contains(0) && !drawn.contains(79))
      #expect(try screen.shows("Last heading"))
      let heading = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.title == "Last heading"
        })
      try screen.click(heading)
      for _ in 0..<80 where !drawn.contains(79) {
        try await Task.sleep(for: .milliseconds(10))
        screen.settle()
      }
      #expect(drawn.contains(79))
      #expect(try screen.shows("Body group 79"))
    }

    private static let notebook = #"""
      {"cells": [
        {"cell_type": "markdown", "source": ["# Title\n", "more"]},
        {"cell_type": "code", "source": "print(1)", "outputs": [
          {"text": ["1\n"]},
          {"data": {"text/plain": "plain output"}},
          {"ename": "ValueError", "evalue": "bad"},
          {"other": true}
        ]},
        {"cell_type": "raw", "source": "raw text"},
        {"cell_type": "odd", "source": 3}
      ]}
      """#

    @Test("a notebook parses its cells and outputs")
    func notebookParsing() throws {
      let cells = try NotebookCells.parse(Self.notebook).get()
      #expect(cells.map(\.kind) == [.markdown, .code, .raw, .raw])
      #expect(cells[0].source == "# Title\nmore")
      #expect(cells[1].outputs == ["1\n", "plain output", "ValueError: bad"])
      #expect(cells[3].source.isEmpty)
    }

    @Test("a notebook that isn't one says why")
    func notebookFailures() {
      #expect(
        NotebookCells.parse("nope") == .failure(.init(message: "The notebook is not valid JSON.")))
      #expect(NotebookCells.parse("{}") == .failure(.init(message: "The notebook has no cells.")))
    }

    @Test("a notebook draws each kind of cell")
    func notebookDraws() throws {
      let screen = hosted(.notebook, Self.notebook)
      defer { screen.close() }
      for text in ["print(1)", "plain output", "ValueError: bad", "raw text"] {
        #expect(try screen.shows(text), "\(text)")
      }
    }

    @Test("a broken notebook offers the source instead")
    func notebookBroken() throws {
      let screen = hosted(.notebook, "nope")
      defer { screen.close() }
      #expect(try screen.shows("Cannot Preview Notebook"))
      #expect(try screen.shows("Show the source instead"))
    }

    @Test("HTML renders in a web view")
    func html() throws {
      let screen = hosted(.html, "<p>Hello</p>")
      defer { screen.close() }
      #expect(screen.allViews.contains { $0 is WKWebView })
    }
  }
#endif
