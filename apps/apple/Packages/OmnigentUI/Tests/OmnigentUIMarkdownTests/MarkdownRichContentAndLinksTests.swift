import enum OmnigentCoreFFI.RowRole
import struct OmnigentCoreFFI.SessionHeader
import CoreGraphics
import Foundation
import OmnigentPlatform
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting

  @testable import OmnigentUITestSupport
#elseif os(iOS)
  import UIKit
#endif

@Suite("Code block highlighting")
@MainActor
struct CodeHighlightingTests {
  private func tokens(_ code: String, _ language: String?) -> [(CodeToken, String)] {
    let units = Array(code.utf16)
    return CodeHighlighting.spans(code, language: language).map {
      ($0.token, String(decoding: units[$0.range], as: UTF16.self))
    }
  }

  @Test("fence names pick the shared highlighter's language")
  func languages() {
    #expect(
      tokens("let x = 1 // hi", "swift").map(\.0) == [
        .syntax(.keyword), .syntax(.number), .syntax(.comment),
      ])
    #expect(tokens("const a = 'b'", "ts title=app.ts").map(\.1) == ["const", "'b'"])
    #expect(tokens("anything goes", "brainfuck").isEmpty)
    #expect(tokens("let x = 1", nil).isEmpty)
    #expect(CodeHighlighting.supports("PY") && !CodeHighlighting.supports("mermaid"))
  }

  @Test("diffs color added, removed and header lines")
  func diff() {
    let found = tokens("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same", "diff")
    #expect(found.map(\.0) == [.header, .header, .header, .deleted, .inserted])
    #expect(found.map(\.1) == ["--- a/x", "+++ b/x", "@@ -1 +1 @@", "-old", "+new"])
  }

  @Test("the CLI style colors fences with the terminal palette")
  func cliColors() throws {
    let palette = CLIPalette.fallback
    let colored = CLICodeHighlightCache(limit: 4).attributed(
      "let x = 1 // hi", language: "swift", palette: palette)
    let colors = colored.runs.map { run in
      (String(colored[run.range].characters), run.foregroundColor)
    }
    #expect(colors.first { $0.0 == "let" }?.1 == palette.italic.color)
    #expect(colors.first { $0.0 == "// hi" }?.1 == palette.dim.color)
    #expect(colors.first { $0.0 == " x = " }?.1 == palette.body.color)
    #expect(CLICodeHighlightCache.color(.inserted, palette) == palette.added)
  }

  @Test("the cache colors known languages and leaves others plain")
  func cache() throws {
    let cache = CodeHighlightCache(limit: 4)
    #expect(cache.attributed("x", language: "text", scheme: .dark) == nil)
    let colored = try #require(cache.attributed("let x", language: "swift", scheme: .light))
    #expect(colored.runs.contains { $0.foregroundColor != nil })
    #expect(String(colored.characters) == "let x")
  }
}

@Suite("Workspace paths in messages")
@MainActor
struct WorkspacePathTests {
  @Test("citations split their position off the path")
  func citations() {
    #expect(WorkspacePaths.citation("src/a.ts:12:5").path == "src/a.ts")
    #expect(WorkspacePaths.citation("src/a.ts:12:5").line == 12)
    #expect(WorkspacePaths.citation("src/a.ts:12:5").column == 5)
    #expect(WorkspacePaths.citation("notes.md:12-18").line == 12)
    #expect(WorkspacePaths.citation("lib.rs#L40C2").path == "lib.rs")
    #expect(WorkspacePaths.citation("lib.rs#L40C2").column == 2)
    #expect(WorkspacePaths.citation("README.md").line == nil)
  }

  @Test("inline code links only when it reads as a path")
  func pathShape() {
    #expect(WorkspacePaths.looksLikeRelativePath("src/components/App.tsx"))
    #expect(WorkspacePaths.looksLikeRelativePath("docs/Design Notes.md"))
    #expect(!WorkspacePaths.looksLikeRelativePath("git diff src/app"))
    #expect(!WorkspacePaths.looksLikeRelativePath("useState"))
    #expect(!WorkspacePaths.looksLikeRelativePath("../etc/passwd"))
    #expect(!WorkspacePaths.looksLikeRelativePath("a//b"))
    #expect(!WorkspacePaths.looksLikeRelativePath("https://x.test/a"))
    #expect(WorkspacePaths.mayCite("/ws/src/a.ts:3"))
    #expect(!WorkspacePaths.mayCite("/usr/bin/env python"))
  }

  @Test("absolute and home paths resolve only inside the workspace root")
  func resolution() {
    let root = "/home/u/ws/"
    #expect(WorkspacePaths.resolve("src/a.ts", root: nil, home: nil) == "src/a.ts")
    #expect(WorkspacePaths.resolve("/home/u/ws/src/a.ts", root: root, home: nil) == "src/a.ts")
    #expect(WorkspacePaths.resolve("~/ws/a.md", root: root, home: "/home/u") == "a.md")
    #expect(WorkspacePaths.resolve("/etc/hosts", root: root, home: nil) == nil)
    #expect(WorkspacePaths.resolve("/home/u/ws", root: root, home: nil) == nil)
    #expect(WorkspacePaths.resolve("/home/u/ws/../x", root: root, home: nil) == nil)
    #expect(WorkspacePaths.resolve("/home/u/ws/a.ts", root: nil, home: nil) == nil)
    #expect(WorkspacePaths.resolve("C:\\x", root: root, home: nil) == nil)
  }

  @Test("link destinations: file paths and file URLs, not web URLs, anchors or remote hosts")
  func destinations() {
    #expect(WorkspacePaths.linkedPath("src/My%20File.md") == "src/My File.md")
    #expect(WorkspacePaths.linkedPath("notes.md:12") == "notes.md:12")
    #expect(WorkspacePaths.linkedPath("file:///ws/a.ts#L3") == "/ws/a.ts#L3")
    #expect(WorkspacePaths.linkedPath("file://other.example/etc/hosts") == nil)
    #expect(WorkspacePaths.linkedPath("file://localhost/etc/hosts") == nil)
    #expect(WorkspacePaths.linkedPath("mailto:x@y.z") == nil)
    #expect(WorkspacePaths.linkedPath("#section") == nil)
    #expect(WorkspacePaths.linkedPath("//cdn.test/x") == nil)
  }

  @Test("an in-app file link round-trips through its URL")
  func targetURL() throws {
    let target = WorkspaceFileTarget(path: "src/a b.ts", line: 4, column: 2)
    let url = try #require(target.url)
    #expect(WorkspaceFileTarget(url: url) == target)
    #expect(WorkspaceFileTarget(url: try #require(URL(string: "https://x.test"))) == nil)
  }

  @Test("the parser tags path-shaped inline code and file links, never web links")
  func parsing() {
    guard
      case .paragraph(let text)? = MarkdownParser.parse(
        "See `src/a.ts:3`, `npm test`, [the doc](docs/x.md) and [`/recheck`](https://example.com)."
      ).first
    else {
      Issue.record("expected a paragraph")
      return
    }
    let tagged = text.runs.compactMap { run in
      run[WorkspacePathAttribute.self].map { ($0, run[WorkspacePathIsExplicitAttribute.self]) }
    }
    #expect(tagged.map(\.0) == ["src/a.ts:3", "docs/x.md"])
    #expect(tagged.map(\.1) == [nil, true])
    let webLinks = text.runs.filter { $0.link != nil }
    #expect(webLinks.map { $0.link?.absoluteString } == ["https://example.com"])
    #expect(webLinks.first?.inlinePresentationIntent?.contains(.code) == true)
  }
}

@Suite("Workspace file links")
@MainActor
struct WorkspaceFileLinksTests {
  final class Probe {
    var listed: [String] = []
    var opened: [WorkspaceFileTarget] = []
    var ownsSession = true
    var workingFolder: String?
    var shouldCancel = true
    var calls = 0
  }

  private func links(
    _ probe: Probe, files: [String: Set<String>], folders: [String: Set<String>] = [:]
  ) -> WorkspaceFileLinks {
    WorkspaceFileLinks(
      root: { "/home/u/ws" }, home: { "/home/u" },
      listFolder: { folder in
        probe.listed.append(folder)
        guard let names = files[folder] else { throw URLError(.fileDoesNotExist) }
        return WorkspaceFolderListing(files: names, folders: folders[folder] ?? [])
      },
      open: { probe.opened.append($0) })
  }

  @Test("a path links once its folder listing shows the file, listing each folder once")
  func existence() async {
    let probe = Probe()
    let links = links(probe, files: ["src": ["a.ts", "b.ts"], "": ["README.md"]])
    let cited = [
      CitedPath(text: "src/a.ts:3", explicit: false), CitedPath(text: "src/b.ts", explicit: false),
      CitedPath(text: "src/missing.ts", explicit: false),
      CitedPath(text: "README.md", explicit: true), CitedPath(text: "lib/x.rs", explicit: false),
    ]
    #expect(links.target(for: "src/a.ts:3", explicit: false) == nil, "unchecked paths stay text")
    await links.check(cited)
    await links.check(cited)
    #expect(probe.listed == ["", "lib", "src"])
    #expect(links.target(for: "src/a.ts:3", explicit: false) == .init(path: "src/a.ts", line: 3))
    #expect(links.target(for: "/home/u/ws/src/b.ts", explicit: false)?.path == "src/b.ts")
    #expect(links.target(for: "~/ws/src/b.ts", explicit: false)?.path == "src/b.ts")
    #expect(links.target(for: "~/other/b.ts", explicit: false) == nil, "outside the workspace")
    #expect(links.target(for: "src/missing.ts", explicit: false) == nil)
    #expect(links.target(for: "README.md", explicit: true)?.path == "README.md")
    #expect(links.target(for: "README.md", explicit: false) == nil, "bare names need a link")
    #expect(links.target(for: "lib/x.rs", explicit: false) == nil)
    #expect(links.failures["lib"] != nil, "a failed listing is kept, not dropped")
  }

  @Test("an explicit link to a folder shows it; inline code naming a folder stays text")
  func folders() async throws {
    let probe = Probe()
    let links = links(probe, files: ["": ["README.md"]], folders: ["": ["src"]])
    await links.check([CitedPath(text: "src/", explicit: true)])
    let folder = try #require(links.target(for: "src/", explicit: true))
    #expect(folder == WorkspaceFileTarget(path: "src", isFolder: true))
    #expect(try WorkspaceFileTarget(url: #require(folder.url)) == folder)
    #expect(links.target(for: "src", explicit: false) == nil)
  }

  @Test("linking sets in-app URLs, and the open action routes them to the host")
  func opening() async throws {
    let probe = Probe()
    let links = links(probe, files: ["src": ["a.ts"]])
    var text = AttributedString("src/a.ts")
    text[WorkspacePathAttribute.self] = "src/a.ts:9"
    await links.check(MarkdownBlock.citedPaths(in: [.paragraph(text)]))
    let url = try #require(links.linking(text).runs.first?.link)
    var external: [URL] = []
    let action = links.openURLAction(fallback: { external.append($0) })
    action(url)
    action(try #require(URL(string: "https://x.test")))
    #expect(probe.opened == [WorkspaceFileTarget(path: "src/a.ts", line: 9)])
    #expect(external.map(\.absoluteString) == ["https://x.test"])
  }

  @Test("Copy Path resolves display locations without fetching or opening unverified files")
  func copyPath() {
    let probe = Probe()
    let links = WorkspaceFileLinks(
      root: { probe.workingFolder }, home: { "/home/example" }, canBrowseHost: { false },
      listFolder: { _ in
        Issue.record("copy requested a listing")
        return .init(files: [])
      },
      open: { _ in Issue.record("copy opened a file") })
    #expect(links.copyPath(for: "docs/missing.md:12:3") == "docs/missing.md")
    probe.workingFolder = "/work/repo"
    #expect(links.copyPath(for: "docs/missing.md#L12") == "/work/repo/docs/missing.md")
    #expect(links.copyPath(for: "~/notes.md:1") == "/home/example/notes.md")
    #expect(links.copyPath(for: "/outside/file:20") == "/outside/file")
    #expect(links.link(for: .init(text: "docs/missing.md:12:3", explicit: true)) == nil)
  }

  @Test("owner citations check the actual host parent; demotion prevents cached links from opening")
  func hostCitations() async throws {
    let probe = Probe()
    let links = WorkspaceFileLinks(
      root: { probe.workingFolder }, home: { "/home/example" },
      canBrowseHost: { probe.ownsSession },
      listFolder: { folder in
        probe.listed.append(folder)
        return WorkspaceFolderListing(files: ["notes.md"], folders: ["docs"])
      }, open: { probe.opened.append($0) })
    let cited = [
      CitedPath(text: "~/other/notes.md:7", explicit: false),
      CitedPath(text: "/docs", explicit: true),
    ]
    await links.check(cited)
    #expect(probe.listed.isEmpty)
    probe.workingFolder = "/work/repo"
    await links.check(cited)
    #expect(probe.listed == ["/", "/home/example/other"])
    let target = try #require(links.target(for: cited[0].text, explicit: false))
    #expect(target == WorkspaceFileTarget(path: "/home/example/other/notes.md", line: 7))
    links.open(target)
    probe.ownsSession = false
    links.open(target)
    #expect(links.link(for: cited[0]) == nil && probe.opened == [target])
  }

  @Test(
    "missing explicit links explain on activation while partial, failed and pending lookups stay quiet"
  )
  func unavailableLinks() async throws {
    var reports = [String]()
    let links = WorkspaceFileLinks(
      root: { "/work/repo" }, home: { nil }, canBrowseHost: { true },
      report: { reports.append($0) },
      listFolder: { folder in
        if folder == "/offline" { throw URLError(.notConnectedToInternet) }
        return WorkspaceFolderListing(files: [], isComplete: folder != "/partial")
      }, open: { _ in Issue.record("an unavailable path was opened") })
    let missing = CitedPath(text: "/outside/lost.txt", explicit: true)
    let partial = CitedPath(text: "/partial/unknown.txt", explicit: true)
    let offline = CitedPath(text: "/offline/unknown.txt", explicit: true)
    let invalid = CitedPath(text: "/work/repo/../elsewhere.txt", explicit: true)
    await links.check([missing, partial, offline, invalid])
    #expect(links.link(for: partial) == nil && links.link(for: offline) == nil && reports.isEmpty)
    let open = links.openURLAction(fallback: { _ in Issue.record("workspace link escaped") })
    open(try #require(links.link(for: missing)))
    open(try #require(links.link(for: invalid)))
    #expect(
      reports.count == 2 && reports[0].contains("/outside/lost.txt")
        && reports[1].contains("does not resolve"))
  }

  @Test("A listing cancelled by scrolling away is forgotten, so the next view lists it again")
  func cancelledListing() async {
    let probe = Probe()
    let links = WorkspaceFileLinks(
      root: { "/repo" }, home: { "/home" },
      listFolder: { _ in
        probe.calls += 1
        if probe.shouldCancel { throw CancellationError() }
        return WorkspaceFolderListing(files: ["a.txt"], folders: [])
      }, open: { _ in })
    let cited = [CitedPath(text: "src/a.txt", explicit: false)]
    await links.check(cited)
    #expect(links.failures.isEmpty && links.target(for: "src/a.txt", explicit: false) == nil)
    probe.shouldCancel = false
    await links.check(cited)
    #expect(probe.calls == 2 && links.target(for: "src/a.txt", explicit: false)?.path == "src/a.txt")
  }
}

@Suite("Markdown images, math, autolinks and PR references")
@MainActor
struct MarkdownImagesAndMathTests {
  @Test("an image alone in its paragraph from the workspace or a data URL is an image block")
  func images() {
    #expect(
      MarkdownParser.parse("![arch](docs/arch.png)") == [
        .image(source: "docs/arch.png", alt: "arch")
      ])
    let data = "data:image/png;base64,iVBORw0KGgo="
    #expect(MarkdownParser.parse("![dot](\(data))") == [.image(source: data, alt: "dot")])
    if case .paragraph? = MarkdownParser.parse("![svg](data:image/svg+xml;base64,PHN2Zz4=)").first {
    } else {
      Issue.record("an SVG data URL is never decoded")
    }
    if case .paragraph? = MarkdownParser.parse("Text ![a](docs/a.png)").first {
    } else {
      Issue.record("an image inside prose stays inline text")
    }
  }

  @Test("Only existing reachable workspace files can show a video preview")
  func verifiedVideoFiles() async {
    let links = WorkspaceFileLinks(
      root: { "/work" }, home: { nil },
      listFolder: { _ in WorkspaceFolderListing(files: ["demo.webm"], folders: ["folder.mov"]) },
      videoSource: SampleWorkspaceDataSource(), open: { _ in })
    let paths = ["demo.webm", "/work/demo.webm", "folder.mov", "absent.webm", "/elsewhere/a.mov"]
    let videos = paths.map { MarkdownVideoLink(.workspace($0), title: $0) }
    #expect(MarkdownVideoRow.playable(videos, with: links).isEmpty)
    await links.check(paths.map { CitedPath(text: $0, explicit: true) })
    #expect(MarkdownVideoRow.playable(videos, with: links) == [videos[0]])
  }

  @Test("display and inline math parse, code stays verbatim, and TeX falls back to Unicode")
  func mathAndUnicode() {
    #expect(MarkdownParser.parse("$$\nx^2 + 1\n$$") == [.math("x^2 + 1")])
    #expect(MarkdownParser.parse("$$E = mc^2$$") == [.math("E = mc^2")])
    #expect(MarkdownParser.parse("```\n$$x$$\n```") == [.code(language: nil, code: "$$x$$")])
    guard
      case .paragraph(let text)? = MarkdownParser.parse("Area \\(\\pi r^2\\) costs $5 or $6.").first
    else {
      Issue.record("expected a paragraph")
      return
    }
    #expect(String(text.characters) == "Area π r² costs $5 or $6.")
    #expect(text.runs.contains { $0[MathSpanAttribute.self] == "\\pi r^2" })
    #expect(MarkdownMath.delimited("`` a ` $x$ `` and `b").contains("$x$"))
    #expect(MathText.unicode("\\alpha + \\beta \\leq \\infty") == "α + β ≤ ∞")
    #expect(MathText.unicode("\\frac{a+b}{2}") == "(a+b)/2")
    #expect(MathText.unicode("\\sqrt{x}") == "√x")
    #expect(MathText.unicode("\\mathbb{R}^n") == "ℝⁿ")

    let reply = "Intro\n\n$$\na^2\n$$\n\nThen \\(b\\) and\n\n```swift\nlet x = 1\n```\n"
    let memo = MarkdownRenderMemo()
    var streamed: [MarkdownBlock] = []
    for end in reply.indices.dropFirst() {
      streamed = memo.blocks(for: String(reply[..<end]), isStreaming: true)
    }
    #expect(memo.blocks(for: reply, isStreaming: true) == MarkdownParser.parse(reply))
    #expect(!streamed.isEmpty)
  }

  private func links(_ text: AttributedString) -> [String] {
    text.runs.compactMap(\.link).map(\.absoluteString)
  }

  @Test("written-out addresses link without surrounding punctuation and stay out of code")
  func autolinks() {
    let prose = "See https://example.com/a?b=1, then (http://x.test/y). Done"
    let text = MarkdownAutolink.linking(prose)
    #expect(links(text) == ["https://example.com/a?b=1", "http://x.test/y"])
    #expect(String(text.characters) == prose)
    #expect(
      links(MarkdownAutolink.linking("https://en.wikipedia.org/wiki/Swift_(language)"))
        == ["https://en.wikipedia.org/wiki/Swift_(language)"])
    #expect(links(MarkdownAutolink.linking("[https://x.test/a]")) == ["https://x.test/a"])
    #expect(links(MarkdownAutolink.linking("https:// and http://.")).isEmpty)
    let blocks = MarkdownParser.parse(
      "Open https://a.test/x or [the site](https://b.test). Not `https://c.test` though.")
    guard case .paragraph(let parsed)? = blocks.first else {
      Issue.record("expected a paragraph")
      return
    }
    #expect(links(parsed) == ["https://a.test/x", "https://b.test"])
  }

  @Test("session-scoped pull request references link only unambiguous prose mentions")
  func pullRequestReferences() throws {
    let url = "https://example.com/project/pull/42"
    let duplicates = ChatPullRequestReferences(links: [
      (42, url), (42, url.uppercased() + "/?q=1#top"), (7, "javascript:alert(1)"),
    ])
    let text = try #require(duplicates.resolve("See #42 and #7."))
    #expect(text.spans.map(\.link?.absoluteString) == [url])
    let ambiguous = ChatPullRequestReferences(links: [
      (42, url), (42, "https://example.com/another/pull/42"),
    ])
    #expect(ambiguous.resolve("#42") == nil)

    let scope = ChatPullRequestReferences(workspaceHost: "github.com", links: [(42, url)])
    let source = ##"""
      Fix **#42**, example/app#99, 変更#42です.
      `#42` [#42](https://example.com) docs/README#42 https://example.com/#42 \#42
      ```
      #42
      ```
      """##
    let linked = try #require(scope.resolve(source))
    #expect(
      linked.spans.map(\.link?.absoluteString) == [
        url, "https://github.com/example/app/pull/99", url,
      ])

    var state = ConversationViewState(
      header: SessionHeader(id: "s", title: "Example"),
      rows: [Row(id: "answer", role: .assistant, text: "See #42.")])
    let memo = TranscriptLayoutMemo()
    #expect(memo.entries(for: state).first?.decorations["answer"]?.linkedText == nil)
    state.chatPullRequestReferences = ChatPullRequestReferences(links: [(42, url)])
    let updated = try #require(memo.entries(for: state).first?.decorations["answer"]?.linkedText)
    #expect(updated.spans.count == 1 && state.rows.first?.text == "See #42.")
  }

  @Test("Large Markdown preview cache respects recency, exact source bytes and memory limits")
  func workspacePreviewCache() async {
    let parses = Mutex(0)
    let previews = WorkspaceMarkdownPreviews(entryLimit: 2, byteLimit: 6) { source in
      parses.withLock { $0 += 1 }
      return MarkdownParser.parse(source)
    }
    let cancelled = Task {
      try? await Task.sleep(for: .seconds(30))
      return await previews.prepare("abandoned")
    }
    cancelled.cancel()
    #expect(await cancelled.value == nil)
    for source in ["a", "bb", "a", "ccc", "a", "bb"] { _ = await previews.prepare(source) }
    #expect(parses.withLock { $0 } == 4)
    for source in ["12345", "bb", "1234567", "1234567"] { _ = await previews.prepare(source) }
    #expect(parses.withLock { $0 } == 8)
    for source in ["é", "e\u{301}", "é"] { _ = await previews.prepare(source) }
    #expect(parses.withLock { $0 } == 10)
  }
}

@Suite("Where a text's links are")
struct LinkGeometryTests {
  private func text(_ pieces: [(String, String?)]) -> AttributedString {
    var text = AttributedString()
    for (words, address) in pieces {
      var piece = AttributedString(words)
      if let address { piece.link = URL(string: address) }
      text.append(piece)
    }
    return text
  }

  private func span(_ paragraph: Int, _ range: Range<Int>) -> LinkSpan {
    LinkSpan(paragraph: paragraph, range: range)
  }

  @Test("UTF-16 link spans handle emoji, paragraphs, line breaks, and inline images")
  func spansAndParagraphs() {
    #expect(LinkGeometry.spans(in: text([("plain\nwords", nil)])).isEmpty)
    let accented = text([("Caf\u{00E9} \u{1F600} ", nil), ("link", "https://a.test")])
    #expect(LinkGeometry.spans(in: accented) == [span(0, 8..<12)])
    let across = text([("a ", nil), ("one\ntwo\n", "https://a.test"), ("three", nil)])
    #expect(LinkGeometry.spans(in: across) == [span(0, 2..<5), span(1, 0..<3)])
    let both = text([("one\r\ntwo\r", nil), ("\nthe site", "https://a.test")])
    #expect(LinkGeometry.spans(in: both) == [span(2, 0..<8)])

    var content = AttributedString("🌿\n")
    var math = AttributedString("span")
    math.inlinePresentationIntent = .code
    content.append(math)
    for path in ["one.md", "two.md"] {
      var label = AttributedString("🐚")
      label[WorkspacePathAttribute.self] = path
      content.append(label)
    }
    let citations = LinkGeometry.fileCitations(in: content) { $0.inlinePresentationIntent == .code }
    #expect(
      citations == [
        .init(span: span(1, 1..<3), path: "one.md"), .init(span: span(1, 3..<5), path: "two.md"),
      ])
    #expect(LinkGeometry.linkedPositions(in: [9, 8, 7, 6, 5, 4, 3], links: [4..<8]) == [2..<6])
  }
}

#if os(macOS)
  /// A view with linked text hosted off screen: where its links were found, and the addresses
  /// its links opened.
  @MainActor
  final class LinkedTextScreen {
    let screen: OffscreenWindow<NSView>
    private let log: HostLog
    var opened: [String] { log.entries }

    init(_ makeView: @MainActor (NativeViewContext) -> NSView, width: CGFloat = 700) {
      let log = HostLog()
      self.log = log
      screen = transcriptScreen(
        { context in
          makeView(context.setting(\.openURL, { log.add($0.absoluteString) }))
        }, width: width)
      screen.settle()
      screen.window.makeKey()
      NSCursor.arrow.set()
    }

    var linkedRuns: [MessageTextContentView] {
      MessageTextFixture.contentViews(in: screen).filter { !$0.linkRects.isEmpty }
    }

    var linkRects: [CGRect] {
      linkedRuns.flatMap { content in
        content.linkRects.map { content.textView.convert($0.rect, to: screen.host) }
      }
    }

    func openedByClicking(_ point: CGPoint) throws -> [String] {
      log.clear()
      screen.window.makeFirstResponder(nil)
      try screen.click(point)
      screen.settle()
      return opened
    }

    func expectEdges(
      of link: CGRect, open address: String, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
      for inside in [link.minX + 2, link.midX, link.maxX - 2] {
        let opened = try openedByClicking(CGPoint(x: inside, y: link.midY))
        #expect(opened == [address], "at \(inside) in \(link)", sourceLocation: sourceLocation)
      }
      for outside in [link.minX - 6, link.maxX + 6] {
        let opened = try openedByClicking(CGPoint(x: outside, y: link.midY))
        #expect(opened.isEmpty, "at \(outside) beside \(link)", sourceLocation: sourceLocation)
      }
    }

    func moved(to point: CGPoint) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: .mouseMoved, location: screen.host.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: screen.window.windowNumber, context: nil, eventNumber: 1, clickCount: 0,
          pressure: 0))
    }
  }

  extension OffscreenWindow {
    /// Presses at `start`, drags to `end` and lets go, for a text that tracks the mouse inside
    /// its mouse down: the rest of the drag is posted from inside that tracking.
    func dragSelection(from start: CGPoint, to end: CGPoint) throws {
      func event(_ type: NSEvent.EventType, _ point: CGPoint, after delay: TimeInterval) throws
        -> NSEvent
      {
        let made = NSEvent.mouseEvent(
          with: type, location: host.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime + delay,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1)
        guard let made else { throw OffscreenWindowError.eventUnavailable }
        return made
      }
      let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
      nonisolated(unsafe) let rest = [
        try event(.leftMouseDragged, middle, after: 0.03),
        try event(.leftMouseDragged, end, after: 0.04), try event(.leftMouseUp, end, after: 0.05),
      ]
      let post = Timer(timeInterval: 0.03, repeats: false) { _ in
        MainActor.assumeIsolated {
          for event in unsafe rest { NSApp.postEvent(event, atStart: false) }
        }
      }
      RunLoop.main.add(post, forMode: .common)
      window.makeKey()
      send(try event(.leftMouseDown, start, after: 0))
      post.invalidate()
      NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
      settle()
    }
  }

  @Suite("Link clicks, dragging and cited files", .serialized)
  @MainActor
  struct LinkInteractionTests {
    private static let first = "https://a.test/first"

    @Test("A wrapping link opens from each line, and dragging across a link selects without opening")
    func wrappingClickAndDragSelects() throws {
      let label = "a link with enough words in it to run on to a second line"
      let wrapped = LinkedTextScreen(
        { MarkdownView("Read [\(label)](\(Self.first)) first.").makeView(in: $0) }, width: 260)
      defer { wrapped.screen.close() }
      let rects = wrapped.linkRects
      try #require(rects.count >= 2)
      for rect in rects {
        #expect(try wrapped.openedByClicking(rect.center) == [Self.first])
      }

      let drag = LinkedTextScreen({
        MarkdownView("plain words [the site](\(Self.first)) more words").makeView(in: $0)
      })
      defer { drag.screen.close() }
      let link = try #require(drag.linkRects.first)
      try drag.screen.dragSelection(
        from: CGPoint(x: link.minX - 20, y: link.midY), to: CGPoint(x: link.maxX + 20, y: link.midY)
      )
      let editor = try #require(drag.screen.window.firstResponder as? NSTextView)
      let selected = Range(editor.selectedRange(), in: editor.string).map { editor.string[$0] }
      #expect(try #require(selected).contains("the site"))
      #expect(drag.opened.isEmpty)
    }

    @Test("A cited workspace file opens in the app, once its folder's listing shows it")
    func citedFileOpens() async throws {
      var listed: [String] = []
      var opened: [WorkspaceFileTarget] = []
      let links = WorkspaceFileLinks(
        root: { "/home/u/ws" }, home: { "/home/u" },
        listFolder: { folder in
          listed.append(folder)
          return WorkspaceFolderListing(files: ["a.ts"])
        },
        open: { opened.append($0) })
      let screen = transcriptScreen {
        MarkdownView("[src/a.ts](src/a.ts)").makeView(in: $0.setting(\.workspaceFileLinks, links))
      }
      defer { screen.close() }
      try await letTasksRun(screen)
      #expect(listed == ["src"])
      try screen.click(CGPoint(x: 12, y: 10))
      #expect(opened == [WorkspaceFileTarget(path: "src/a.ts")])
    }
  }

  @Suite("Markdown image loading and scoped cache", .serialized, .timeLimit(.minutes(1)))
  @MainActor
  struct MarkdownImageCacheTests {
    private static let pixelBase64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    private var pixel: Data { Data(base64Encoded: Self.pixelBase64) ?? Data() }

    private func control(_ id: String, on screen: OffscreenWindow<NSView>) -> CGPoint? {
      guard let content = screen.activeWindow.contentView,
        let button = screen.allViews.compactMap({ $0 as? NSButton }).first(where: {
          $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
        })
      else { return nil }
      let rect = button.convert(button.bounds, to: content)
      return CGPoint(x: rect.midX, y: rect.midY)
    }

    @Test("A worker image uses only the family reader; in-workspace images keep their relative paths")
    func workerImageScope() async throws {
      var reads: [String] = []
      @MainActor final class Access { var owner = false }
      let access = Access()
      var opened: [String] = []
      let links = WorkspaceFileLinks(
        root: { "/main" }, home: { "/home" }, canBrowseHost: { access.owner },
        listFolder: { _ in WorkspaceFolderListing(files: []) },
        readImage: {
          reads.append("workspace \($0)")
          return Data([1])
        },
        readFamilyImage: {
          reads.append("family \($0)")
          return Data([2])
        },
        open: { opened.append($0.path) })
      #expect(links.imageTarget("./chart.PNG") == WorkspaceFileTarget(path: "chart.PNG"))
      for path in ["../chart.png", "/worker/chart.png", "diagram.svg", "notes.md"] {
        #expect(links.imageTarget(path) == nil)
      }
      access.owner = true
      let target = try #require(links.imageTarget("/worker/chart.png"))
      links.open(target)
      access.owner = false
      links.open(target)
      #expect(opened == ["/worker/chart.png"])
      #expect(try await links.image(at: "/main/chart.png") == Data([1]))
      #expect(try await links.image(at: "/worker/chart.png") == Data([2]))
      await #expect(throws: WorkspaceImageError.self) {
        try await links.image(at: "/worker/../chart.png")
      }
      #expect(reads == ["workspace chart.png", "family /worker/chart.png"])
    }

    @Test("A reused preview clears the old photo and ignores a superseded image read")
    func reusedImage() async throws {
      let bytes = pixel
      var resume: CheckedContinuation<Data, Never>?
      defer { resume?.resume(returning: bytes) }
      func content(_ id: String) -> LoadedImageView {
        LoadedImageView(id: id, alt: id) {
          if id == "pending" { return await withCheckedContinuation { resume = $0 } }
          return bytes
        } unavailable: {
          contentLabel($0, font: .systemFont(ofSize: 14))
        }
      }
      let root = content("first").makeView(in: .init())
      let screen = OffscreenWindow(root, width: 320, height: 160)
      defer { screen.close() }
      #expect(await screen.waitUntil { control("chat-image-preview", on: screen) != nil })
      try screen.click(try #require(control("chat-image-preview", on: screen)))
      #expect(screen.window.attachedSheet?.title == "first")
      #expect(content("pending").makeView(in: .init(), reusing: root) === root)
      #expect(await screen.waitUntil { resume != nil && screen.window.attachedSheet == nil })
      #expect(content("latest").makeView(in: .init(), reusing: root) === root)
      #expect(await screen.waitUntil { control("chat-image-preview", on: screen) != nil })
      resume?.resume(returning: Data())
      resume = nil
      try await letTasksRun(screen)
      try screen.click(try #require(control("chat-image-preview", on: screen)))
      #expect(screen.window.attachedSheet?.title == "latest")
    }

    @Test("Scoped cache enforces LRU limits, deduplicates work, and rejects released scopes")
    func scopedCacheLimitsAndRelease() async throws {
      let cache = ScopedImageCache(maxImages: 2, maxBytes: 32)
      let page = cache.retain(["viewer"])
      var reads: [String] = []
      for name in ["first", "second", "first", "third", "first", "second"] {
        _ = try await cache.image(name, on: page) {
          reads.append(name)
          return Data(repeating: 1, count: 2)
        }
      }
      #expect(reads == ["first", "second", "third", "second"])
      cache.release(page)

      let scoped = ScopedImageCache()
      let oldPage = scoped.retain(["viewer"])
      let started = AsyncGate()
      let release = AsyncGate()
      let stale = Task {
        try await scoped.image("asset", on: oldPage) {
          started.open()
          await release.wait()
          return Data([1])
        }
      }
      await started.wait()
      scoped.release(oldPage)
      let nextPage = scoped.retain(["viewer"])
      release.open()
      await #expect(throws: CancellationError.self) { try await stale.value }
      #expect(try await scoped.image("asset", on: nextPage) { Data([2]) } == Data([2]))
      scoped.release(nextPage)
    }
  }
#endif
