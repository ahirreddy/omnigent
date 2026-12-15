import Foundation
import OmnigentPlatform
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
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

  @Test("link destinations: file paths and file URLs, not web URLs or anchors")
  func destinations() {
    #expect(WorkspacePaths.linkedPath("src/My%20File.md") == "src/My File.md")
    #expect(WorkspacePaths.linkedPath("notes.md:12") == "notes.md:12")
    #expect(WorkspacePaths.linkedPath("file:///ws/a.ts#L3") == "/ws/a.ts#L3")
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
    let action = links.openURLAction(
      fallback: { external.append($0) })
    action(url)
    action(try #require(URL(string: "https://x.test")))
    #expect(probe.opened == [WorkspaceFileTarget(path: "src/a.ts", line: 9)])
    #expect(external.map(\.absoluteString) == ["https://x.test"])
  }
}

@Suite("Markdown images and math")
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

  @Test("Only actual recording links get previews after the complete linked message")
  func videos() throws {
    let signed = "https://cdn.example.com/clip.MP4?sig=abc#t=3"
    let remote = try #require(URL(string: signed))
    let source = """
      See [the **before** clip](demo.webm) and [after](\(signed)) for details.

      > Repeat [the same file](demo.webm).

      `[code](other.mp4)` and ![picture](https://example.com/image.mov)
      """
    let blocks = MarkdownParser.parse(source)
    guard case .paragraph(let sentence) = blocks.first else {
      Issue.record("Expected unbroken prose before the previews")
      return
    }
    #expect(String(sentence.characters) == "See the before clip and after for details.")
    #expect(sentence.runs.contains { $0[WorkspacePathAttribute.self] == "demo.webm" })
    #expect(sentence.runs.contains { $0.link == remote })
    let row = MarkdownBlock.videos([
      MarkdownVideoLink(.workspace("demo.webm"), title: "the before clip"),
      MarkdownVideoLink(.remote(remote), title: "after"),
    ])
    #expect(blocks.count == 4 && blocks.last == row)
    let split = MessageTextSplit(blocks, ramp: TypeRamp(body: 14))
    #expect(split.pieces.count == 2)
    if case .block(let last) = split.pieces.last?.content {
      #expect(last == row)
    } else {
      Issue.record("The transcript text cell must host the player row after the prose")
    }
    #expect(MarkdownVideoSource("file:///work/out/run.mov") == .workspace("/work/out/run.mov"))
  }

  @Test("Streamed recording references and bare links keep one ordered row at the end")
  func videosInProse() throws {
    let bare = "https://example.com/b.webm"
    let first = "- [Clip](a.mov)\n"
    let memo = MarkdownRenderMemo()
    for text in [first, first + "\nLater: " + bare, first + "\nLater: " + bare + "\n\nEnd"] {
      let streamed = memo.blocks(for: text, isStreaming: true)
      #expect(streamed == MarkdownParser.parse(text))
      #expect(streamed.lastSourceIndex == streamed.count - 2)
    }
    let end = first + "\nLater: " + bare + "\n\nEnd"
    let remote = try #require(URL(string: bare))
    #expect(
      MarkdownParser.parse(end).last
        == .videos([
          MarkdownVideoLink(.workspace("a.mov"), title: "Clip"),
          MarkdownVideoLink(.remote(remote), title: bare),
        ]))
    for source in [
      "[notes](docs/notes.md)", "[page](https://example.com/directory.mov/)",
      "[https://example.com/a.mp4](https://example.com/docs)",
      "[link](javascript:video.mp4)", "[dot](.mp4)", "`[code](a.mov)`",
      first + String(repeating: "x", count: 5_001),
      first + String(repeating: "x ", count: 25_000),
    ] {
      #expect(
        !MarkdownParser.parse(source).contains { if case .videos = $0 { true } else { false } })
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

  @Test("A resize retains the video players and scroll view without invalidating layout")
  func videoResize() async throws {
    let paths = ["intro.mov", "review.webm"]
    let links = WorkspaceFileLinks(
      root: { "/work" }, home: { nil },
      listFolder: { _ in WorkspaceFolderListing(files: Set(paths), folders: []) },
      videoSource: SampleWorkspaceDataSource(), open: { _ in })
    await links.check(paths.map { CitedPath(text: $0, explicit: true) })
    let videos = paths.map { MarkdownVideoLink(.workspace($0), title: $0) }
    let view = MarkdownVideoRow(videos: videos).makeView(
      in: .init().setting(\.workspaceFileLinks, links))
    let strip = try #require(view as? NativeSlot)
    let pane = try #require(strip.content as? NativeScrollPane)
    let players = pane.content.subviews
    try #require(players.count == 2)
    var invalidations = 0
    strip.sizeDidChange = { invalidations += 1 }
    for width: CGFloat in [520, 240, 480] {
      strip.frame = CGRect(x: 0, y: 0, width: width, height: 240)
      strip.arrange(in: strip.bounds)
      pane.arrange(in: pane.bounds)
      let row = try #require(pane.content as? NativeLayoutView)
      row.arrange(in: row.bounds)
      #expect(strip.content === pane)
      #expect(row.subviews == players)
      #expect(players.first?.frame.width == min(320, width))
      #expect(players.last?.frame.minX == min(320, width) + Theme.Spacing.medium)
    }
    #expect(invalidations == 0)
  }

  @Test("display and inline math, as the web delimits them")
  func math() {
    #expect(MarkdownParser.parse("$$\nx^2 + 1\n$$") == [.math("x^2 + 1")])
    #expect(MarkdownParser.parse("Before\n\\[\n\\alpha\n\\]\nafter").count == 3)
    #expect(MarkdownParser.parse("$$E = mc^2$$") == [.math("E = mc^2")])
    guard
      case .paragraph(let text)? = MarkdownParser.parse("Area \\(\\pi r^2\\) costs $5 or $6.").first
    else {
      Issue.record("expected a paragraph")
      return
    }
    #expect(String(text.characters) == "Area π r² costs $5 or $6.")
    #expect(text.runs.contains { $0[MathSpanAttribute.self] == "\\pi r^2" })
  }

  @Test("code keeps its math delimiters verbatim")
  func codeUntouched() {
    #expect(MarkdownParser.parse("```\n$$x$$\n```") == [.code(language: nil, code: "$$x$$")])
    guard case .paragraph(let text)? = MarkdownParser.parse("Run `echo \\(x\\)` now").first else {
      Issue.record("expected a paragraph")
      return
    }
    #expect(String(text.characters) == "Run echo \\(x\\) now")
    #expect(MarkdownMath.delimited("costs $5 and $6") == "costs $5 and $6")
  }

  @Test("TeX draws as Unicode")
  func unicode() {
    #expect(MathText.unicode("\\alpha + \\beta \\leq \\infty") == "α + β ≤ ∞")
    #expect(MathText.unicode("x^{2} + y_1") == "x² + y₁")
    #expect(MathText.unicode("\\frac{a+b}{2}") == "(a+b)/2")
    #expect(MathText.unicode("\\sqrt{x}") == "√x")
    #expect(MathText.unicode("e^{i\\pi}") == "e^(iπ)")
    #expect(MathText.unicode("\\mathbb{R}^n") == "ℝⁿ")
    #expect(MathText.unicode("\\unknown{x}") == "\\unknownx")
  }

  @Test("a streamed reply with math matches a whole parse")
  func streaming() {
    let reply = "Intro\n\n$$\na^2\n$$\n\nThen \\(b\\) and\n\n```swift\nlet x = 1\n```\n"
    let memo = MarkdownRenderMemo()
    var streamed: [MarkdownBlock] = []
    for end in reply.indices.dropFirst() {
      streamed = memo.blocks(for: String(reply[..<end]), isStreaming: true)
    }
    streamed = memo.blocks(for: reply, isStreaming: true)
    #expect(streamed == MarkdownParser.parse(reply))
  }
}
