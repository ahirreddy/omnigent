import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias Row = OmnigentUIComponents.Row

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#elseif os(iOS)
  import Observation
  import OmnigentViewTesting
  import UIKit
#endif

@Suite("Markdown parsing, paths, links, math, exports & CLI models")
@MainActor
struct MarkdownParsingAndModelTests {
  private func para(_ src: String) throws -> AttributedString {
    try #require(
      MarkdownParser.parse(src).first.flatMap {
        if case .paragraph(let text) = $0 { text } else { nil }
      }, "expected paragraph")
  }

  @Test func highlightingCachesSafeURLsAndMarks() throws {
    func tokens(_ code: String, _ lang: String?) -> [(CodeToken, String)] {
      let units = Array(code.utf16)
      return CodeHighlighting.spans(code, language: lang).map {
        ($0.token, String(decoding: units[$0.range], as: UTF16.self))
      }
    }
    let diff = tokens("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same", "diff")
    let palette = CLIPalette.fallback
    let cli = CLICodeHighlightCache(limit: 4).attributed(
      "let x = 1 // hi", language: "swift", palette: palette)
    let cliRuns = cli.runs.map { (String(cli[$0.range].characters), $0.foregroundColor) }
    let (hiCache, spanCache, sample) = (
      CodeHighlightCache(limit: 4), CodeSpanCache(limit: 4), "let x = \"y\" // z"
    )
    let colored = try #require(hiCache.attributed("let x", language: "swift", scheme: .light))
    let (cached, unicode) = (spanCache.spans(sample, language: "swift"), "é let x = 1\n// 🙂 note\n")
    let uSpans = CodeHighlighting.spans(unicode, language: "swift")
    let uColored = CodeHighlighting.attributed(unicode, spans: uSpans) { _ in .red }
    let utf16 = Array(unicode.utf16)
    let red = uColored.runs.filter { $0.foregroundColor == .red }.map {
      String(uColored[$0.range].characters)
    }
    let safe = CodeHighlighting.attributed(
      "abcdef",
      spans: [
        .init(token: .inserted, range: 0..<2), .init(token: .deleted, range: 1..<3),
        .init(token: .header, range: 4..<6), .init(token: .header, range: 5..<40),
      ]
    ) { $0 == .inserted ? .green : .blue }
    let safePara = try para(
      "[click](javascript:alert(1)) ![pic](https://example.com/p.png) ![](https://example.com/q)")
    let (plain, links) = (
      String(safePara.characters), safePara.runs.compactMap(\.link).map(\.absoluteString)
    )
    let quote = try #require(
      MarkdownParser.parse("> 🐚 See **guide** [now](https://example.org). ").first)
    guard case .quote(let kids) = quote.highlighting("GUIDE NOW"),
      case .paragraph(let markedPara) = kids.first
    else {
      Issue.record("expected quoted paragraph")
      return
    }
    let marked = markedPara.runs.filter { $0.backgroundColor != nil }
    #expect(
      tokens("let x = 1 // hi", "swift").map(\.0) == [
        .syntax(.keyword), .syntax(.number), .syntax(.comment),
      ] && tokens("const a = 'b'", "ts title=app.ts").map(\.1) == ["const", "'b'"]
        && tokens("anything goes", "brainfuck").isEmpty && tokens("let x = 1", nil).isEmpty
        && CodeHighlighting.supports("PY") && !CodeHighlighting.supports("mermaid")
        && diff.map(\.0) == [.header, .header, .header, .deleted, .inserted]
        && diff.map(\.1) == ["--- a/x", "+++ b/x", "@@ -1 +1 @@", "-old", "+new"]
        && cliRuns.first { $0.0 == "let" }?.1 == palette.italic.color
        && cliRuns.first { $0.0 == "// hi" }?.1 == palette.dim.color
        && cliRuns.first { $0.0 == " x = " }?.1 == palette.body.color
        && CLICodeHighlightCache.color(.inserted, palette) == palette.added
        && hiCache.attributed("x", language: "text", scheme: .dark) == nil
        && colored.runs.contains { $0.foregroundColor != nil }
        && String(colored.characters) == "let x"
        && cached == CodeHighlighting.spans(sample, language: "swift")
        && spanCache.spans(sample, language: "Swift extra") == cached
        && spanCache.spans(sample, language: "text").isEmpty && !uSpans.isEmpty
        && String(uColored.characters) == unicode
        && red == uSpans.map { String(decoding: utf16[$0.range], as: UTF16.self) }
        && safe.runs.map { String(safe[$0.range].characters) } == ["ab", "cd", "ef"]
        && safe.runs.map(\.foregroundColor) == [.green, nil, .blue]
        && ["https://example.com", "HTTP://example.com/x", "mailto:a@example.com"].allSatisfy {
          MarkdownParser.safeURL($0) != nil
        }
        && [
          "javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "http:///no-host",
          "vbscript:x", "", "not a url", "omnigent-file:open?path=x",
        ].allSatisfy { MarkdownParser.safeURL($0) == nil }
        && plain.contains("click") && plain.contains("[Image: pic]") && plain.contains("[Image]")
        && links.count == 2 && links.allSatisfy { $0.hasPrefix("https://example.com") }
        && marked.map { String(markedPara[$0.range].characters) }.joined() == "guide now"
        && marked.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        && marked.last?.link?.absoluteString == "https://example.org"
        && NativeViewContext().markdownOutputRendering == .rich)
    let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    try #require(args[MessageTextSurface.key] == nil, "the run chose a text surface")
    try withScratchDefaults("message-text") { defaults in
      let def = MessageTextSurface(defaults: defaults)
      defaults.set("textkit", forKey: MessageTextSurface.key)
      #expect(def == .raster && MessageTextSurface(defaults: defaults) == .textKit)
    }
  }

  @Test func workspacePathsPreviewCacheAndLinkGeometry() async throws {
    let (citeA, citeB, root) = (
      WorkspacePaths.citation("src/a.ts:12:5"), WorkspacePaths.citation("lib.rs#L40C2"),
      "/home/u/ws/"
    )
    let target = WorkspaceFileTarget(path: "src/a b.ts", line: 4, column: 2)
    let (targetURL, webURL) = (try #require(target.url), try reqURL("https://x.test"))
    let parsed = try para(
      "See `src/a.ts:3`, `npm test`, [the doc](docs/x.md) and [`/recheck`](https://example.com).")
    let tagged = parsed.runs.compactMap { run in
      run[WorkspacePathAttribute.self].map { ($0, run[WorkspacePathIsExplicitAttribute.self]) }
    }
    let web = parsed.runs.filter { $0.link != nil }
    let parses = Mutex(0)
    let previews = WorkspaceMarkdownPreviews(entryLimit: 2, byteLimit: 6) { src in
      parses.withLock { $0 += 1 }
      return MarkdownParser.parse(src)
    }
    let cancelled = Task {
      try? await Task.sleep(for: .seconds(30))
      return await previews.prepare("abandoned")
    }
    cancelled.cancel()
    let cancelledResult = await cancelled.value
    for (batch, want) in [
      (["a", "bb", "a", "ccc", "a", "bb"], 4), (["12345", "bb", "1234567", "1234567"], 8),
      (["é", "e\u{301}", "é"], 10),
    ] {
      for src in batch { _ = await previews.prepare(src) }
      #expect(parses.withLock { $0 } == want)
    }
    func makeAttr(_ pieces: [(String, String?)]) -> AttributedString {
      var out = AttributedString()
      for (words, addr) in pieces {
        var piece = AttributedString(words)
        if let addr { piece.link = URL(string: addr) }
        out.append(piece)
      }
      return out
    }
    var (content, codeSpan) = (AttributedString("🌿\n"), AttributedString("span"))
    codeSpan.inlinePresentationIntent = .code
    content.append(codeSpan)
    for path in ["one.md", "two.md"] {
      var label = AttributedString("🐚")
      label[WorkspacePathAttribute.self] = path
      content.append(label)
    }
    #expect(
      citeA.path == "src/a.ts" && citeA.line == 12 && citeA.column == 5
        && WorkspacePaths.citation("notes.md:12-18").line == 12
        && WorkspacePaths.citation("README.md").line == nil
        && citeB.path == "lib.rs" && citeB.column == 2
        && WorkspacePaths.mayCite("/ws/src/a.ts:3")
        && !WorkspacePaths.mayCite("/usr/bin/env python")
        && [
          ("src/components/App.tsx", true), ("docs/Design Notes.md", true),
          ("git diff src/app", false), ("useState", false), ("../etc/passwd", false),
          ("a//b", false), ("https://x.test/a", false),
        ].allSatisfy { WorkspacePaths.looksLikeRelativePath($0.0) == $0.1 }
        && ([
          ("src/a.ts", nil, nil, "src/a.ts"), ("/home/u/ws/src/a.ts", root, nil, "src/a.ts"),
          ("~/ws/a.md", root, "/home/u", "a.md"), ("/etc/hosts", root, nil, nil),
          ("/home/u/ws", root, nil, nil), ("/home/u/ws/../x", root, nil, nil),
          ("/home/u/ws/a.ts", nil, nil, nil), ("C:\\x", root, nil, nil),
        ] as [(String, String?, String?, String?)]).allSatisfy {
          WorkspacePaths.resolve($0.0, root: $0.1, home: $0.2) == $0.3
        }
        && [
          ("src/My%20File.md", "src/My File.md"), ("notes.md:12", "notes.md:12"),
          ("file:///ws/a.ts#L3", "/ws/a.ts#L3"), ("file://other.example/etc/hosts", nil),
          ("file://localhost/etc/hosts", nil), ("mailto:x@y.z", nil), ("#section", nil),
          ("//cdn.test/x", nil),
        ].allSatisfy { WorkspacePaths.linkedPath($0.0) == $0.1 }
        && WorkspaceFileTarget(url: targetURL) == target && WorkspaceFileTarget(url: webURL) == nil
        && tagged.map(\.0) == ["src/a.ts:3", "docs/x.md"] && tagged.map(\.1) == [nil, true]
        && web.map { $0.link?.absoluteString } == ["https://example.com"]
        && web.first?.inlinePresentationIntent?.contains(.code) == true
        && cancelledResult == nil
        && ([
          ([("plain\nwords", nil)], []),
          (
            [("Caf\u{00E9} \u{1F600} ", nil), ("link", "https://a.test")],
            [LinkSpan(paragraph: 0, range: 8..<12)]
          ),
          (
            [("a ", nil), ("one\ntwo\n", "https://a.test"), ("three", nil)],
            [LinkSpan(paragraph: 0, range: 2..<5), LinkSpan(paragraph: 1, range: 0..<3)]
          ),
          (
            [("one\r\ntwo\r", nil), ("\nthe site", "https://a.test")],
            [LinkSpan(paragraph: 2, range: 0..<8)]
          ),
        ] as [([(String, String?)], [LinkSpan])]).allSatisfy {
          LinkGeometry.spans(in: makeAttr($0.0)) == $0.1
        }
        && LinkGeometry.fileCitations(in: content) { $0.inlinePresentationIntent == .code } == [
          .init(span: LinkSpan(paragraph: 1, range: 1..<3), path: "one.md"),
          .init(span: LinkSpan(paragraph: 1, range: 3..<5), path: "two.md"),
        ] && LinkGeometry.linkedPositions(in: [9, 8, 7, 6, 5, 4, 3], links: [4..<8]) == [2..<6])
  }

  @Test func workspaceFileLinksCheckOpenAndCancel() async throws {
    var (listed, opened): ([String], [WorkspaceFileTarget]) = ([], [])
    let links = WorkspaceFileLinks(
      root: { "/home/u/ws" }, home: { "/home/u" },
      listFolder: { folder in
        listed.append(folder)
        let files: [String: Set<String>] = ["src": ["a.ts", "b.ts"], "": ["README.md"]]
        guard let names = files[folder] else { throw URLError(.fileDoesNotExist) }
        return WorkspaceFolderListing(files: names, folders: folder.isEmpty ? ["src"] : [])
      }, open: { opened.append($0) })
    let cited = [
      ("src/a.ts:3", false), ("src/b.ts", false), ("src/missing.ts", false),
      ("README.md", true), ("lib/x.rs", false), ("src/", true),
    ].map { CitedPath(text: $0.0, explicit: $0.1) }
    let beforeCheck = links.target(for: "src/a.ts:3", explicit: false) == nil
    await links.check(cited)
    await links.check(cited)
    let folder = try #require(links.target(for: "src/", explicit: true))
    let folderURL = try #require(folder.url)
    var attr = AttributedString("src/a.ts")
    attr[WorkspacePathAttribute.self] = "src/a.ts:9"
    var external: [URL] = []
    let openAction = links.openURLAction { external.append($0) }
    openAction(try #require(links.linking(attr).runs.first?.link))
    openAction(try reqURL("https://x.test"))
    #expect(
      beforeCheck
        && ([
          ("src/a.ts:3", false, .init(path: "src/a.ts", line: 3)),
          ("/home/u/ws/src/b.ts", false, .init(path: "src/b.ts")),
          ("~/ws/src/b.ts", false, .init(path: "src/b.ts")), ("~/other/b.ts", false, nil),
          ("src/missing.ts", false, nil), ("README.md", true, .init(path: "README.md")),
          ("README.md", false, nil), ("src", false, nil),
        ] as [(String, Bool, WorkspaceFileTarget?)]).allSatisfy {
          links.target(for: $0.0, explicit: $0.1) == $0.2
        } && listed == ["", "lib", "src"] && links.failures["lib"] != nil
        && folder == WorkspaceFileTarget(path: "src", isFolder: true)
        && WorkspaceFileTarget(url: folderURL) == folder
        && opened == [.init(path: "src/a.ts", line: 9)]
        && external.map(\.absoluteString) == ["https://x.test"])
    let (workDir, owns) = (EditedValue<String?>(nil), EditedValue(true))
    var (hostListed, hostOpened): ([String], [WorkspaceFileTarget]) = ([], [])
    let hostLinks = WorkspaceFileLinks(
      root: { workDir.value }, home: { "/home/example" }, canBrowseHost: { owns.value },
      listFolder: {
        hostListed.append($0)
        return WorkspaceFolderListing(files: ["notes.md"], folders: ["docs"])
      }, open: { hostOpened.append($0) })
    let hostCited = [
      CitedPath(text: "~/other/notes.md:7", explicit: false),
      CitedPath(text: "/docs", explicit: true),
    ]
    await hostLinks.check(hostCited)
    let beforeDir =
      hostLinks.copyPath(for: "docs/missing.md:12:3") == "docs/missing.md" && hostListed.isEmpty
    workDir.value = "/work/repo"
    await hostLinks.check(hostCited)
    let noteTarget = try #require(hostLinks.target(for: "~/other/notes.md:7", explicit: false))
    hostLinks.open(noteTarget)
    owns.value = false
    hostLinks.open(noteTarget)
    var reports: [String] = []
    let reportLinks = WorkspaceFileLinks(
      root: { "/work/repo" }, home: { nil }, canBrowseHost: { true },
      report: { reports.append($0) },
      listFolder: {
        if $0 == "/offline" { throw URLError(.notConnectedToInternet) }
        return WorkspaceFolderListing(files: [], isComplete: $0 != "/partial")
      }, open: { _ in Issue.record("opened unavailable") })
    let badCited = [
      "/outside/lost.txt", "/partial/unknown.txt", "/offline/unknown.txt",
      "/work/repo/../elsewhere.txt",
    ].map { CitedPath(text: $0, explicit: true) }
    await reportLinks.check(badCited)
    let reportOpen = reportLinks.openURLAction { _ in Issue.record("escaped") }
    for idx in [0, 3] { reportOpen(try #require(reportLinks.link(for: badCited[idx]))) }
    let cancel = EditedValue(true)
    var calls = 0
    let cancelLinks = WorkspaceFileLinks(
      root: { "/repo" }, home: { "/home" },
      listFolder: { _ in
        calls += 1
        if cancel.value { throw CancellationError() }
        return WorkspaceFolderListing(files: ["a.txt"], folders: [])
      }, open: { _ in })
    await cancelLinks.check([CitedPath(text: "src/a.txt", explicit: false)])
    let beforeRetry =
      cancelLinks.failures.isEmpty && cancelLinks.target(for: "src/a.txt", explicit: false) == nil
    cancel.value = false
    await cancelLinks.check([CitedPath(text: "src/a.txt", explicit: false)])
    #expect(
      beforeDir && hostLinks.copyPath(for: "docs/missing.md#L12") == "/work/repo/docs/missing.md"
        && hostLinks.copyPath(for: "~/notes.md:1") == "/home/example/notes.md"
        && hostLinks.copyPath(for: "/outside/file:20") == "/outside/file"
        && hostListed == ["/", "/home/example/other"]
        && noteTarget == WorkspaceFileTarget(path: "/home/example/other/notes.md", line: 7)
        && hostLinks.link(for: hostCited[0]) == nil && hostOpened == [noteTarget]
        && reportLinks.link(for: badCited[1]) == nil && reportLinks.link(for: badCited[2]) == nil
        && reports.count == 2 && reports[0].contains("/outside/lost.txt")
        && reports[1].contains("does not resolve") && beforeRetry && calls == 2
        && cancelLinks.target(for: "src/a.txt", explicit: false)?.path == "src/a.txt")
  }

  @Test func mediaMathAutolinksAndPRRefs() async throws {
    let data = "data:image/png;base64,iVBORw0KGgo="
    for src in ["![svg](data:image/svg+xml;base64,PHN2Zz4=)", "Text ![a](docs/a.png)"] {
      _ = try para(src)
    }
    let vidLinks = WorkspaceFileLinks(
      root: { "/work" }, home: { nil },
      listFolder: { _ in WorkspaceFolderListing(files: ["demo.webm"], folders: ["folder.mov"]) },
      videoSource: SampleWorkspaceDataSource(), open: { _ in })
    let vPaths = ["demo.webm", "/work/demo.webm", "folder.mov", "absent.webm", "/elsewhere/a.mov"]
    let videos = vPaths.map { MarkdownVideoLink(.workspace($0), title: $0) }
    let emptyPlayable = MarkdownVideoRow.playable(videos, with: vidLinks).isEmpty
    await vidLinks.check(vPaths.map { CitedPath(text: $0, explicit: true) })
    let mathPara = try para("Area \\(\\pi r^2\\) costs $5 or $6.")
    func urlList(_ text: AttributedString) -> [String] {
      text.runs.compactMap(\.link).map(\.absoluteString)
    }
    let parsedLinks = try para(
      "Open https://a.test/x or [the site](https://b.test). Not `https://c.test` though.")
    let prURL = "https://example.com/project/pull/42"
    let dups = ChatPullRequestReferences(links: [
      (42, prURL), (42, prURL.uppercased() + "/?q=1#top"), (7, "javascript:alert(1)"),
    ])
    let resolvedDups = try #require(dups.resolve("See #42 and #7."))
    let scope = ChatPullRequestReferences(workspaceHost: "github.com", links: [(42, prURL)])
    let prSrc =
      "Fix **#42**, example/app#99, 変更#42です.\n`#42` [#42](https://example.com) docs/README#42 https://example.com/#42 \\#42\n```\n#42\n```"
    let resolved = try #require(scope.resolve(prSrc))
    var state = TranscriptFixture.conv([TranscriptFixture.answer("answer", "See #42.")])
    let layoutMemo = TranscriptLayoutMemo()
    let beforePR = layoutMemo.entries(for: state).first?.decorations["answer"]?.linkedText == nil
    state.chatPullRequestReferences = ChatPullRequestReferences(links: [(42, prURL)])
    #expect(
      MarkdownParser.parse("![arch](docs/arch.png)") == [
        .image(source: "docs/arch.png", alt: "arch")
      ] && MarkdownParser.parse("![dot](\(data))") == [.image(source: data, alt: "dot")]
        && emptyPlayable && MarkdownVideoRow.playable(videos, with: vidLinks) == [videos[0]]
        && MarkdownParser.parse("$$\nx^2 + 1\n$$") == [.math("x^2 + 1")]
        && MarkdownParser.parse("$$E = mc^2$$") == [.math("E = mc^2")]
        && MarkdownParser.parse("```\n$$x$$\n```") == [.code(language: nil, code: "$$x$$")]
        && String(mathPara.characters) == "Area π r² costs $5 or $6."
        && mathPara.runs.contains { $0[MathSpanAttribute.self] == "\\pi r^2" }
        && MarkdownMath.delimited("`` a ` $x$ `` and `b").contains("$x$")
        && [
          ("\\alpha + \\beta \\leq \\infty", "α + β ≤ ∞"), ("\\frac{a+b}{2}", "(a+b)/2"),
          ("\\sqrt{x}", "√x"), ("\\mathbb{R}^n", "ℝⁿ"),
        ].allSatisfy { MathText.unicode($0.0) == $0.1 }
        && [
          (
            "See https://example.com/a?b=1, then (http://x.test/y). Done",
            ["https://example.com/a?b=1", "http://x.test/y"]
          ),
          (
            "https://en.wikipedia.org/wiki/Swift_(language)",
            ["https://en.wikipedia.org/wiki/Swift_(language)"]
          ), ("[https://x.test/a]", ["https://x.test/a"]), ("https:// and http://.", []),
        ].allSatisfy { urlList(MarkdownAutolink.linking($0.0)) == $0.1 }
        && urlList(parsedLinks) == ["https://a.test/x", "https://b.test"]
        && resolvedDups.spans.map(\.link?.absoluteString) == [prURL]
        && ChatPullRequestReferences(links: [
          (42, prURL), (42, "https://example.com/another/pull/42"),
        ]).resolve("#42") == nil
        && resolved.spans.map(\.link?.absoluteString) == [
          prURL, "https://github.com/example/app/pull/99", prURL,
        ] && beforePR
        && layoutMemo.entries(for: state).first?.decorations["answer"]?.linkedText?.spans.count == 1
    )
  }

  @Test func streamingCachesWarmupAndExports() async {
    let reply =
      "# Plan\nThe path **coalesces** `OnceCell` and [link](https://example.com).\nLine two.\n\nSetext\n------\n\n1. First *em*\n\n2. Loose\n   cont\n\n- [x] done\n- [ ] open\n  - nest\n\n> Quote\nlazy\n\n> Two\n\n```swift\nfunc run() {\n\n    _ = 1\n}\n```\n\n    indented\n\n| Col | Val |\n| :-- | --: |\n| a   | 1   |\n\n<div>raw</div>\n\n***\n\n~~strike~~ ![alt](https://example.com/i.png)\nTitle\n====="
    func chunks(_ text: String, size: Int) -> [String] {
      var (out, end): ([String], String.Index) = ([], text.startIndex)
      while end < text.endIndex {
        end = text.index(end, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
        out.append(String(text[..<end]))
      }
      return out
    }
    for (src, sizes, expectClosed) in [
      (reply, [1, 7, 50], true),
      ("See [the docs][docs].\n\nMore.\n\n[docs]: https://example.com/docs\n", [5], false),
    ] {
      for size in sizes {
        var bStream = MarkdownStream(convert: MarkdownParser.blocks)
        var sStream = MarkdownStream(convert: SourceTinting.spans)
        for prefix in chunks(src, size: size) {
          #expect(
            bStream.elements(for: prefix) == MarkdownParser.parse(prefix)
              && sStream.elements(for: prefix) == SourceTinting.spans(in: prefix))
        }
        if expectClosed { #expect(bStream.closedCount > 10 && sStream.closedLength > 0) }
      }
    }
    var (stream, shrink, listStream) = (
      MarkdownStream(convert: MarkdownParser.blocks),
      MarkdownStream(convert: MarkdownParser.blocks),
      MarkdownStream(convert: MarkdownParser.blocks)
    )
    _ = stream.elements(for: "First.\n\nSecond.\n\nThird\n")
    let (replaced, listFull, memo) = (
      "Another.\n\n- item\n", "1. one\n2. two\n\n3. three", MarkdownRenderMemo()
    )
    let beforeReplace = stream.closedCount == 2
    _ = listStream.elements(for: "1. one\n2. two\n\n3")
    let streamed = memo.blocks(for: reply, isStreaming: true)
    #expect(
      beforeReplace && stream.elements(for: replaced) == MarkdownParser.parse(replaced)
        && stream.closedCount == 1
        && ["```math\nx\n```", "`x` is", "`x", "[a]: https://example.com", "[a] b"].allSatisfy {
          shrink.elements(for: $0) == MarkdownParser.parse($0)
        } && listStream.closedCount == 0
        && listStream.elements(for: listFull) == MarkdownParser.parse(listFull)
        && streamed == MarkdownParser.parse(reply)
        && memo.blocks(for: reply, isStreaming: false) == streamed)
    var (bounded, made) = (BoundedCache<Int, String>(limit: 3), [] as [Int])
    for key in 0..<10 {
      _ = bounded.value(for: key) {
        made.append(key)
        return "\(key)"
      }
    }
    _ = bounded.value(for: 9) { "again" }
    _ = bounded.value(for: 0) {
      made.append(0)
      return "0"
    }
    func uniqueReply(_ name: String) -> String {
      "# \(name) \(UUID().uuidString)\n\n```swift\nlet v = \"\(name)\"\n```\n"
    }
    let (cache, sharedText) = (MarkdownCache(limit: 2), uniqueReply("shared"))
    let parsed = await Task.detached { cache.blocks(for: sharedText) }.value
    let texts = (0..<3).map { "Paragraph \($0)." }
    for item in texts { _ = cache.blocks(for: item) }
    let (older, newer, live, warmup) = (
      uniqueReply("older"), uniqueReply("newer"), uniqueReply("streaming"), MarkdownWarmup()
    )
    var rows = [
      TranscriptFixture.user("u1", "Q"), TranscriptFixture.answer("a1", older),
      TranscriptFixture.answer("a2", newer),
      Row(id: "a3", role: .assistant, text: live, isStreaming: true),
    ]
    #expect(
      bounded.count == 3 && made == Array(0..<10) + [0]
        && parsed == MarkdownParser.parse(sharedText)
        && !cache.contains(texts[0]) && cache.contains(texts[2]) && warmup.warm(rows) != nil
        && warmup.handedCount == 2)
    await warmup.settle()
    #expect(
      MarkdownCache.shared.contains(older) && MarkdownCache.shared.contains(newer)
        && !MarkdownCache.shared.contains(live)
        && CodeSpanCache.shared.contains("let v = \"newer\"", language: "swift")
        && warmup.warm(rows) == nil)
    rows[3].isStreaming = false
    warmup.warm(rows)
    await warmup.settle()
    let page = (0..<6).map { TranscriptFixture.answer("p\($0)", uniqueReply("page \($0)")) }
    warmup.warm(page + rows)
    let table = MarkdownTable(
      header: ["Name", "Note"],
      rows: [["a|b", "says \"hi\", twice"], ["tab\there", "two\nlines"], ["short"]],
      alignments: [.leading, .trailing])
    #expect(
      MarkdownCache.shared.contains(live) && warmup.handedCount == 9
        && MarkdownTableText.markdown(table)
          == "| Name | Note |\n| --- | ---: |\n| a\\|b | says \"hi\", twice |\n| tab\there | two lines |\n| short |  |\n"
        && MarkdownTableText.csv(table)
          == "Name,Note\na|b,\"says \"\"hi\"\", twice\"\ntab\there,\"two\nlines\"\nshort,\n"
        && MarkdownTableText.tsv(table)
          == "Name\tNote\na|b\tsays \"hi\", twice\ntab here\ttwo lines\nshort\t\n"
        && [("Python", "py"), ("c++", "cpp"), ("swift title=a.swift", "swift"), (nil, "txt")]
          .allSatisfy { CodeFileExtension.for($0.0) == $0.1 }
    )
  }

  @Test func cliDiffsAndPreferences() throws {
    func diffRows(_ file: CLIDiffFile) -> [String] {
      file.rows.map { "\($0.number.map(String.init) ?? "_")\(CLIDiffRows.sign($0.kind))\($0.text)" }
    }
    let unified = try #require(
      DiffSummary.parse(
        "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -3,3 +3,3 @@\n keep\n-old\n+new\n\\ No newline at end of file\n@@ -20 +20,2 @@\n far\n+added"
      ))
    let file = try #require(CLIDiffFile.files(in: unified).first)
    let patch = try #require(
      DiffSummary.parse(
        "apply_patch <<'EOF'\n*** Begin Patch\n*** Add File: new.txt\n+one\n+two\n*** Delete File: old.txt\n*** Update File: kept.txt\n@@\n same\n+more\n\n*** End Patch\nEOF"
      ))
    let patchFiles = CLIDiffFile.files(in: patch)
    let row = CLIDiffFile.Row(kind: .added, number: nil, text: "x")
    #expect(
      file.path == "a.txt" && file.verb == "Edited" && file.added == 2 && file.removed == 1
        && diffRows(file) == ["3 keep", "4-old", "4+new", "_ \u{22EE}", "20 far", "21+added"]
        && patchFiles.map(\.path) == ["new.txt", "old.txt", "kept.txt"]
        && patchFiles.map(\.verb) == ["Added", "Deleted", "Edited"]
        && diffRows(patchFiles[0]) == ["1+one", "2+two"] && patchFiles[1].rows.isEmpty
        && diffRows(patchFiles[2]) == ["_ same", "_+more"]
        && CLIDiffFiles.rows(
          of: [
            CLIDiffFile(path: "a", change: .edited, rows: [row, row, row]),
            CLIDiffFile(path: "b", change: .edited, rows: [row, row]),
          ], limit: 4
        ).map(\.count) == [3, 1])
    try withScratchDefaults("cli-style") { defaults in
      let prefs = TranscriptPreferences(defaults: defaults)
      let chatLook = prefs.appearance(style: .chat, hasHinge: false)
      let cliLook = prefs.appearance(style: .cli, hasHinge: false)
      #expect(
        TranscriptStyle.chat.toggled == .cli && TranscriptStyle.cli.toggled == .chat
          && prefs.style == .chat && prefs.contentWidth(for: .chat) == .reading
          && prefs.contentWidth(for: .chat, hasHinge: true) == .edgeToEdge
          && prefs.contentWidth(for: .cli) == .edgeToEdge
          && prefs.outputRendering(for: .chat) == .rich
          && prefs.outputRendering(for: .cli) == .styled
          && chatLook.contentWidth == .reading && chatLook.outputRendering == .rich
          && cliLook.contentWidth == .edgeToEdge && cliLook.outputRendering == .styled)
      (prefs.style, prefs.outputRendering, prefs.contentWidth, prefs.fontSize) = (
        .cli, .styled, .wide, 15
      )
      prefs.setContentWidth(.reading, for: .chat)
      prefs.setOutputRendering(.plain, for: .chat)
      let (reloaded, bad) = (
        TranscriptPreferences(defaults: defaults), try makeScratchDefaults("cli-bad")
      )
      bad.set("terminal", forKey: TranscriptPreferences.styleKey)
      bad.set(99.0, forKey: TranscriptPreferences.fontSizeKey)
      let fallback = TranscriptPreferences(defaults: bad)
      let winStore = TranscriptWindowStyleStore()
      var stored = "unset"
      winStore.storage = NativeValue(get: { stored }, set: { stored = $0 })
      let ctrl = TranscriptWindowControls(style: .chat, preferences: prefs, window: winStore)
      ctrl.setStyle(.cli)
      let cliStored = stored
      ctrl.setStyle(.chat)
      let canvas = SRGB(hex: 0xFFFFFF)
      let adj = SRGB(hex: 0xFFE680).ensuringContrast(4.5, against: [canvas])
      #expect(
        reloaded.style == .cli && reloaded.contentWidth == .wide && reloaded.fontSize == 15
          && reloaded.outputRendering(for: .chat) == .plain
          && reloaded.contentWidth(for: .chat) == .reading
          && fallback.style == .chat && fallback.fontSize == TranscriptAppearance.defaultFontSize
          && fallback.readErrors.count == 2
          && ctrl == TranscriptWindowControls(style: .chat, preferences: prefs, window: winStore)
          && ctrl != TranscriptWindowControls(style: .cli, preferences: prefs, window: winStore)
          && cliStored == "cli" && stored.isEmpty && SRGB.contrast(adj, canvas) >= 4.5
          && adj.red >= adj.green && adj.green >= adj.blue)
    }
  }

  @Test func cliLayoutTintingAndDocs() {
    let finished = Date(timeIntervalSince1970: 1_000)
    let blocks = CLILayout.blocks(
      TurnLayout.segments(
        TranscriptLayout.items(for: [
          TranscriptFixture.user("u1", "hi"),
          TranscriptFixture.answer("a1", "Got it.", responseID: "r1"),
          TranscriptFixture.user("u2", "again"),
          Row(id: "a2", role: .assistant, text: "Working", isStreaming: true, responseId: "r2"),
        ]), isRunning: true), durations: ["r1": 12, "r2": 3], timestamps: ["a1": finished],
      isRunning: true, now: finished)
    let footers = blocks.compactMap { if case .footer(_, let text) = $0 { text } else { nil } }
    if case .segment? = blocks.last {} else { Issue.record("expected live segment last") }
    let palette = CLIPalette(theme: .nord, dark: true, increasedContrast: false)
    let source =
      "## Caf\u{00E9} \u{1F600}\n\nSome **bold**, *it*, `code`, [a link](https://example.com) and https://b.test/y.\n"
    let spans = SourceTinting.spans(in: source)
    let tinted = SourceTinting.attributed(source, spans: spans, palette: palette, cursor: false)
    var (inlineOK, softOK) = (false, false)
    if case .paragraph(let linkPara)? = MarkdownParser.parse(
      "[A link](https://example.com) and https://example.org"
    ).first {
      inlineOK =
        String(CLIInline.styled(linkPara, palette: palette).characters)
        == "A link (https://example.com) and https://example.org"
    }
    if case .paragraph(let softPara)? = MarkdownParser.parse("one **two\nthree** four").first {
      let kept = softPara.keepingSoftBreaks
      softOK =
        String(kept.characters) == "one two\nthree four"
        && kept.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized }
    }
    let (docCache, darkStyle, lightStyle, msgPalette) = (
      CLITextDocuments(limit: 8), CLITextStyle(points: 13, scale: 2, palette: palette),
      CLITextStyle(
        points: 13, scale: 2,
        palette: CLIPalette(theme: .nord, dark: false, increasedContrast: false)),
      MessageTextPalette(
        MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont()))
    )
    let keyA = CLITextKey(spec: .styled("Alpha"), style: darkStyle, width: 320)
    let docA = docCache.document(for: keyA, palette: msgPalette)
    let sameDoc = docCache.document(for: keyA, palette: msgPalette) === docA && docCache.count == 1
    let docB = docCache.document(
      for: CLITextKey(spec: .styled("Alpha"), style: lightStyle, width: 320), palette: msgPalette)
    let build = CLITextBuilder.build(
      .styled(
        "- First\n- Second\n\n> Quoted one\n> Quoted two\n\n| Column Alpha | Column Beta | Column Gamma | Column Delta |\n| --- | --- | --- | --- |\n| Value 111111 | Value 22222 | Value 333333 | Value 444444 |"
      ), style: darkStyle)
    let (narrow, wide) = (
      CLITextLayout.layOut(build, width: 180, metrics: darkStyle.metrics),
      CLITextLayout.layOut(build, width: 900, metrics: darkStyle.metrics)
    )
    #expect(
      footers == ["Worked for 12s \u{2022} \(MessageTimestamp.format(finished, now: finished))"]
        && inlineOK && softOK && String(tinted.characters) == source
        && Set(tinted.runs.compactMap { $0.link?.absoluteString }) == [
          "https://example.com", "https://b.test/y",
        ]
        && String(
          SourceTinting.attributed(source, spans: spans, palette: palette, cursor: true).characters)
          == source + CLICursor.glyph
        && [
          CLITextSpec.styled("Hello **world**"), .plain("raw"), .prompt("ask"),
          .footer("Worked for 2s"),
        ].allSatisfy { CLITextSpec(key: $0.key) == $0 }
        && CLITextSpec(key: "r\u{1}123") == nil && CLITextSpec(key: "invalid") == nil && sameDoc
        && docB !== docA && docCache.cached(keyA) == nil && docCache.count == 1
        && narrow.height > 0 && wide.height > 0 && narrow.tops.count == build.units.count
        && !narrow.overflows.isEmpty && wide.overflows.isEmpty
        && narrow.decorations.contains { if case .markers(">", _, _) = $0 { true } else { false } })
  }

  @Test func cliToolArgumentsCallsAndExplored() {
    let (args, jsonArgs, miniDiff) = (
      CLIToolArguments("command: echo a\ndescription: Says a\ntwice\nworkdir: /repo"),
      CLIToolArguments(#"{"b": ["x", "y"], "a": {"n": 2, "none": null}, "c": "text"}"#),
      "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b"
    )
    func toolEntry(
      _ id: String = "c", tool: String, args: String, out: String? = nil, fail: Bool = false
    ) -> ToolEntry {
      ToolEntry(
        call: TranscriptFixture.toolCall(id, title: tool, summary: args),
        result: out.map {
          TranscriptFixture.toolResult("\(id)-res", callID: id, output: $0, isFailure: fail)
        })
    }
    let explored = CLIExploredLine.lines(
      for: [
        toolEntry("a", tool: "Read", args: "path: x/a"),
        toolEntry("b", tool: "Read", args: "path: x/b"),
        toolEntry("c", tool: "Grep", args: "path: src\npattern: q"),
        toolEntry("d", tool: "Read", args: "path: x/d", out: "no", fail: true),
        toolEntry("e", tool: "Read", args: "path: x/e"),
      ].map(CLIToolStep.init))
    #expect(
      args.value(["cmd", "command"]) == "echo a"
        && args.value(["description"]) == "Says a\ntwice"
        && jsonArgs.value(["a"]) == "n: 2\nnone: " && jsonArgs.value(["b"]) == "x\ny"
        && CLIToolArguments("note: plan: later\nplan: a: 1\nb: 2\na: 3\nmore\nb: 4").items("plan")
          == [["a": "1", "b": "2"], ["a": "3\nmore", "b": "4"]]
        && ([
          ("shell", "command: /bin/bash -lc 'git status'", .command("git status")),
          ("Read", "file_path: a/b.swift\nlimit: 3", .read("a/b.swift")),
          ("Glob", "path: src\npattern: *.swift", .list("*.swift")),
          ("Grep", "pattern: x", .search(query: "x", path: nil)),
          ("Edit", "file_path: a.swift", .edit("a.swift")),
          ("github__search", "q: x", .other(name: "github.search", arguments: "q: x")),
          (
            "update_plan",
            "plan: status: done\nstep: A\nstatus: active\nstep: B\nstatus: odd\ntitle: C\nid: 9",
            .plan(
              note: nil,
              steps: [
                .init(text: "A", status: .completed), .init(text: "B", status: .inProgress),
                .init(text: "C", status: .pending),
              ])
          ),
        ] as [(String, String, CLIToolCall)]).allSatisfy {
          CLIToolCall(tool: $0.0, arguments: $0.1) == $0.2
        } && CLIToolStep(toolEntry(tool: "Edit", args: miniDiff)).diff?.added == 1
        && CLIToolStep(toolEntry(tool: "turn_diff", args: "", out: miniDiff)).diff?.removed == 1
        && CLIToolStep(toolEntry(tool: "shell", args: "command: git diff", out: miniDiff)).diff
          == nil
        && explored.map(\.id) == ["a", "c", "d", "e"]
        && explored.map(\.targets) == [["a", "b"], ["q"], ["d"], ["e"]]
        && explored.map(\.scope) == [nil, "src", nil, nil])
  }
}

#if os(macOS)
  @MainActor @Suite("Markdown tables on macOS", .serialized)
  struct MacMarkdownTableTests {
    private func sampleTable(rows: Int) -> String {
      let head = [
        "| Step | Owner | Status | Latency (ms) | Notes |", "| --- | :---: | --- | ---: | --- |",
      ]
      let body = (0..<rows).map {
        "| \($0 + 1) | team-\($0 % 4) | done | \($0 * 37 % 900) | `item_\($0)` with **bold** |"
      }
      return (head + body).joined(separator: "\n")
    }

    @Test func expandedTableScrollLinksAndExports() async throws {
      let url = try reqURL("https://example.org/guide")
      var (guide, cite) = (
        AttributedString("Read the guide"), AttributedString("Sources/Guide.swift")
      )
      (guide.link, cite[WorkspacePathAttribute.self]) = (url, "Sources/Guide.swift")
      let table = MarkdownTable(
        header: [AttributedString(String(repeating: "Context ", count: 12)), guide, "File"],
        rows: (0..<30).map {
          [AttributedString("Row \($0)"), "Portland, OR", $0 == 0 ? cite : "Ready"]
        }, alignments: [.leading, .center, .trailing])
      let log = HostLog()
      let ctx = NativeViewContext().setting(\.openURL, { log.add($0.absoluteString) })
      try await withWindow(
        MarkdownTableBlock(table: table).makeView(in: ctx), width: 480, height: 280
      ) { screen in
        let expand = try screen.button("markdown.table.expand")
        try screen.click(expand)
        let panel = try #require(screen.activeWindow as? MacExpandedMarkdownTable)
        let root = try #require(panel.contentView)
        let scroll = try screen.first(NSScrollView.self)
        let fields = screen.views(NSTextField.self)
        let heading = try #require(fields.first { $0.stringValue == "Read the guide" })
        let row = try #require(fields.first { $0.stringValue == "Row 8" })
        let citeField = try #require(fields.first { $0.stringValue == "Sources/Guide.swift" })
        let copyBtn = try screen.button("markdown.table.copy")
        let toolbarBefore = copyBtn.convert(copyBtn.bounds, to: nil)
        let headerBefore = heading.convert(heading.bounds, to: nil)
        let rowBefore = row.convert(row.bounds, to: nil)
        scroll.scrollTo(CGPoint(x: 400, y: 225))
        screen.settle()
        #expect(
          citeField.isSelectable && !citeField.isEditable && scroll.contentView.bounds.minX > 50
            && scroll.contentView.bounds.minY > 150
            && abs(heading.convert(heading.bounds, to: nil).minY - headerBefore.minY) < 1
            && abs(row.convert(row.bounds, to: nil).minY - rowBefore.minY) > 150
            && copyBtn.convert(copyBtn.bounds, to: nil) == toolbarBefore)
        let axLink = try #require(
          heading.cell?.accessibilityChildren()?.compactMap { $0 as? any NSAccessibilityProtocol }
            .first { $0.accessibilityURL() == url })
        try screen.click(
          root.convert(panel.convertFromScreen(axLink.accessibilityFrame()), from: nil).center)
        try screen.choose(
          "Copy as CSV", in: try screen.openMenu(copyBtn.convert(copyBtn.bounds, to: root).center))
        #expect(
          log.entries == [url.absoluteString] && copiedText()?.contains("\"Portland, OR\"") == true)
        let dlBtn = try screen.button("markdown.table.download")
        let dlCenter = dlBtn.convert(dlBtn.bounds, to: root).center
        for (item, needle) in [
          ("Download CSV", "\"Portland, OR\""), ("Download Markdown", "| Context"),
        ] {
          let dest = tempURL(UUID().uuidString)
          defer { try? FileManager.default.removeItem(at: dest) }
          SystemSideEffects.answer(panel: .OK, panelURL: dest)
          try screen.choose(item, in: try screen.openMenu(dlCenter))
          let wrote = await screen.waitUntil { FileManager.default.fileExists(atPath: dest.path) }
          #expect(wrote && screen.activeWindow === panel)
          #expect(try String(contentsOf: dest, encoding: .utf8).contains(needle))
          await screen.settleTasks()
        }
        try screen.clickButton(id: "markdown.table.done")
        #expect(screen.activeWindow === screen.window)
        try screen.click(expand)
        try screen.pressEscape()
        #expect(screen.activeWindow === screen.window)
      }
    }

    @Test func cellReuseAndEditedLayoutParity() throws {
      let (first, second) = (
        try reqURL("https://example.com/first"),
        try reqURL("https://example.com/second")
      )
      let cells = MacMarkdownTable.Cells()
      var opened: [URL] = []
      cells.openURL = { opened.append($0) }
      func showLink(_ url: URL) {
        var cap = AttributedString("Read guide")
        cap.link = url
        cells.show(
          MarkdownTable(header: ["Reference"], rows: [[cap]], alignments: [.leading]),
          style: MessageTextFixture.style, deferFields: true)
      }
      showLink(first)
      let field = try cells.firstSubview(NSTextField.self)
      func axLink() throws -> any NSAccessibilityProtocol {
        try #require(field.cell?.accessibilityChildren()?.first as? any NSAccessibilityProtocol)
      }
      let stale = try axLink()
      #expect(cells.canRecycle)
      showLink(second)
      try withWindow(cells, width: cells.frame.width, height: cells.frame.height) { win in
        #expect(stale.accessibilityPerformPress() == false)
        let frame = try axLink().accessibilityFrame()
        try win.click(win.host.convert(win.window.convertFromScreen(frame), from: nil).center)
        #expect(opened == [second] && cells.subviews.count == 1)
      }
      cells.mountFields()
      #expect(!cells.canRecycle)
      let editCells = MacMarkdownTable.Cells()
      var editTable = MarkdownTable(
        header: ["File", "Status"], rows: [["First", "Starting"]],
        alignments: [.leading, .trailing])
      var env = NativeViewContext()
      let code = MessageCodeFont()
      editCells.show(editTable, style: MessageTextStyle(environment: env, code: code))
      let firstCell = try editCells.firstSubview(NSTextField.self)
      for (index, path) in ["initial", "updated", "wrapped", "short"].enumerated() {
        var label = AttributedString(
          index == 2 ? String(repeating: "long status ", count: 24) : "details")
        label.link = URL(string: "https://example.org/" + path)
        editTable.rows[0][1] = label
        if index == 2 {
          editTable.alignments[1] = .center
          editTable.rows.append(["Second", "Pending"])
        } else if index == 3 {
          env.colorScheme = .dark
          editTable.rows.removeLast()
        }
        let style = MessageTextStyle(environment: env, code: code)
        let fresh = MacMarkdownTable.Cells()
        for grid in [editCells, fresh] { grid.show(editTable, style: style) }
        for width: CGFloat in [280, 640, 310] {
          for grid in [editCells, fresh] { grid.fit(minimumWidth: width) }
          let actual = editCells.subviews.compactMap { $0 as? NSTextField }
          let expected = fresh.subviews.compactMap { $0 as? NSTextField }
          #expect(
            editCells.frame.size == fresh.frame.size && editCells.headerHeight == fresh.headerHeight
              && actual.count == expected.count && actual.first === firstCell
              && zip(actual, expected).allSatisfy {
                $0.frame == $1.frame && $0.alignment == $1.alignment
                  && $0.attributedStringValue == $1.attributedStringValue
              })
        }
      }
    }

    @Test func linkedCellDragGridAlignmentAppendAndScroll() throws {
      let (first, second) = (
        try reqURL("https://example.com/first"), try reqURL("https://example.com/second")
      )
      var (guide, notes) = (AttributedString("guide"), AttributedString("notes"))
      (guide.link, notes.link) = (first, second)
      let richTable = MarkdownTable(
        header: ["Context", "Reference"],
        rows: [
          [
            AttributedString(String(repeating: "context ", count: 16)),
            AttributedString("Read a ") + guide + AttributedString(" or the ") + notes + ".",
          ]
        ], alignments: [.leading, .leading])
      let linked = LinkedTextScreen(
        {
          MarkdownTableBlock(table: richTable, measurement: MacMarkdownTable.Measurement())
            .makeView(in: $0)
        }, width: 280)
      defer { linked.screen.close() }
      let grid = try linked.screen.first(MacMarkdownTable.Scroll.self)
      let cellField = try #require(grid.cells.subviews.compactMap { $0 as? NSTextField }.last)
      cellField.scrollToVisible(cellField.bounds)
      linked.screen.settle()
      let offset = grid.contentView.bounds.minX
      let axLinks = try #require(
        cellField.cell?.accessibilityChildren()?.compactMap { $0 as? any NSAccessibilityProtocol })
      let guideAX = try #require(axLinks.first { $0.accessibilityURL() == first })
      let notesAX = try #require(axLinks.first { $0.accessibilityURL() == second })
      let rect = linked.screen.host.convert(
        linked.screen.window.convertFromScreen(guideAX.accessibilityFrame()), from: nil)
      try linked.screen.dragSelection(
        from: CGPoint(x: rect.minX - 12, y: rect.midY), to: CGPoint(x: rect.maxX + 12, y: rect.midY)
      )
      let editor = try #require(cellField.currentEditor() as? NSTextView)
      let sel = try #require(Range(editor.selectedRange(), in: editor.string))
      #expect(offset > 0 && editor.string[sel].contains("guide") && linked.opened.isEmpty)
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      try linked.screen.click(rect.center)
      let pressedNotes = notesAX.accessibilityPerformPress()
      let sameOff = abs(offset - grid.contentView.bounds.minX) < 1
      grid.cells.show(
        MarkdownTable(
          header: richTable.header, rows: [["Context", "No links"]],
          alignments: richTable.alignments), style: MessageTextFixture.style)
      #expect(
        pressedNotes && linked.opened == [first.absoluteString, second.absoluteString] && sameOff
          && notesAX.accessibilityPerformPress() == false && linked.opened.count == 2)
      try withSlot(MarkdownView(sampleTable(rows: 2)).makeView(), width: 700, height: 400) {
        screen in
        let fields = screen.views(MacMarkdownTable.Field.self).sorted {
          ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX)
        }
        try #require(fields.count == 15)
        let code = fields[9].attributedStringValue
        let font = try #require(MessageTextFixture.value(.font, at: 0, in: code, as: NSFont.self))
        #expect(
          fields.prefix(5).map(\.stringValue) == [
            "Step", "Owner", "Status", "Latency (ms)", "Notes",
          ]
            && fields.prefix(5).map(\.alignment) == [.left, .center, .left, .right, .left]
            && code.string.hasPrefix("item_0")
            && font.fontDescriptor.symbolicTraits.contains(.monoSpace)
            && (5..<fields.count).allSatisfy {
              fields[$0].frame.minX == fields[$0 % 5].frame.minX
                && fields[$0].alignment == fields[$0 % 5].alignment
            })
        screen.show(
          MarkdownTableBlock(
            table: MarkdownTable(
              header: ["A"], rows: [["1", "2", "3"], []], alignments: [.center])
          ).makeView(in: .init()))
        try screen.expectShows("A", "1", "3")
        screen.window.setContentSize(NSSize(width: 320, height: 600))
        let streamView = MarkdownView(sampleTable(rows: 2), isStreaming: true).makeView()
        screen.show(streamView)
        let scroll = try screen.first(MacMarkdownTable.Scroll.self)
        let toolbar = try screen.first(MessageTableControlsView.self)
        let label = try #require(
          scroll.cells.subviews.compactMap { $0 as? NSTextField }.first {
            $0.stringValue == "team-0"
          })
        scroll.scrollTo(CGPoint(x: 42, y: 0))
        let scrollOff = scroll.contentView.bounds.minX
        try #require(scrollOff > 0)
        MarkdownView(sampleTable(rows: 3)).update(streamView, in: .init())
        screen.settle()
        #expect(
          screen.allViews.contains(scroll) && screen.allViews.contains(label)
            && screen.allViews.contains(toolbar) && toolbar.table?.rows.count == 3
            && scroll.contentView.bounds.minX == scrollOff)
        try screen.expectShows("team-2")
        screen.show(MessageMarkdown(text: sampleTable(rows: 3)).makeView(in: .init()))
        let inner = try screen.first(InnerScrollView.self)
        let innerGrid = try #require(inner.documentView)
        inner.scrollTo(CGPoint(x: 48, y: 0))
        let innerOff = inner.contentView.bounds.origin.x
        try screen.click(inner.contentView.convert(CGPoint(x: innerOff + 16, y: 15), to: nil))
        #expect(
          innerGrid.frame.width > inner.contentView.bounds.width && innerOff > 0
            && inner.documentView === innerGrid && inner.contentView.bounds.origin.x == innerOff)
      }
    }
  }
#elseif os(iOS)
  @MainActor @Suite("Mobile markdown runs and tables", .serialized)
  struct MobileMarkdownTableTests {
    @Observable fileprivate final class Report {
      var table = MarkdownTable(
        header: (0..<8).map { AttributedString("Column \($0)") },
        rows: [
          (0..<8).map { AttributedString("Field \($0) " + String(repeating: "detail ", count: 4)) }
        ], alignments: [.leading, .center, .trailing])
    }
    private final class Screen: NativeSlot {
      private let observation = NativeObservation()
      init(report: Report, context: NativeViewContext = .init()) {
        super.init(frame: .zero)
        observation.start {
          report.table
        } deliver: { [weak self] table in
          guard let self else { return }
          content = MarkdownTableBlock(table: table).makeView(in: context, reusing: content)
        }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
    }

    @Test func runTapSelectionAndRichTableLinks() async throws {
      let url = try reqURL("https://example.com/docs")
      let text = NSMutableAttributedString(
        string: "Read the docs before you start, then come back to this paragraph.",
        attributes: [.font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.label])
      let range = NSRange(try #require(text.string.range(of: "docs")), in: text.string)
      text.addAttribute(.link, value: url, range: range)
      let run = MessageTextRun(text: text, topInset: 6, links: [(range: range, url: url)])
      let style = MessageTextRasterStyle(
        codeSurface: UIColor.secondarySystemBackground.cgColor,
        codeHeader: UIColor.tertiarySystemBackground.cgColor,
        separator: UIColor.separator.cgColor, border: UIColor.separator.cgColor,
        quoteBar: UIColor.systemGray.cgColor, link: UIColor.link.cgColor, codeRadius: 6)
      let raster = MessageTextRaster.make(run, width: 280, scale: 3, style: style)
      let view = MessageTextRunView(run: run, raster: raster)
      let runWindow = try InProcessWindow(view: view, width: 280, height: raster.size.height)
      defer { runWindow.close() }
      var opened: [URL] = []
      view.openURL = { opened.append($0) }
      let area = try #require(raster.links.first)
      view.tap(at: CGPoint(x: area.rect.midX, y: area.rect.midY + raster.topInset))
      view.beginSelecting(at: CGPoint(x: 12, y: raster.topInset + 10))
      let live = try #require(view.live)
      let selectedRead = Range(live.selectedRange, in: live.text).map { String(live.text[$0]) }
      view.tap(at: CGPoint(x: 1, y: 1))
      #expect(opened == [area.url] && selectedRead == "Read" && view.live == nil)
      let report = Report()
      var label = AttributedString("First row")
      label.inlinePresentationIntent = .stronglyEmphasized
      report.table.rows[0][0] = label
      let (first, second) = (
        try reqURL("https://example.test/first"), try reqURL("https://example.test/second")
      )
      report.table.rows[0][1] = MarkdownAutolink.link("Read report", to: first)
      var visits: [URL] = []
      let ctx = NativeViewContext().setting(\.openURL, { visits.append($0) })
      let window = try InProcessWindow(
        view: Screen(report: report, context: ctx), width: 390, height: 560)
      defer { window.close() }
      await window.settle()
      let grid = try #require(window.views(MobileRichTable.self).first)
      let cell = try #require(
        window.views(MobileMarkdownTable.Cell.self).first { $0.text == "First row" })
      #expect(cell.accessibilityActivate() == true)
      let field = try #require(window.views(UITextView.self).first { $0.text == "First row" })
      let selected = NSRange(location: 0, length: 5)
      field.selectedRange = selected
      grid.setContentOffset(CGPoint(x: 64, y: 0), animated: false)
      report.table.rows.append(["New row"])
      await window.settle()
      #expect(
        field.isFirstResponder && window.views(MobileRichTable.self).first === grid
          && window.views(UITextView.self).contains { $0 === field }
          && field.selectedRange == selected && abs(grid.contentOffset.x - 64) < 1
          && window.views(UILabel.self).contains { $0.text == "New row" })
      let scrollGrid = try #require(window.views(MobileMarkdownTable.Scroll.self).first)
      let link = try #require(
        scrollGrid.subviews.compactMap { $0 as? UILabel }.first { $0.text == "Read report" })
      scrollGrid.scrollRectToVisible(link.frame, animated: false)
      await window.settle()
      #expect(
        link.accessibilityTraits.contains(.link)
          && scrollGrid.openLink(at: CGPoint(x: link.frame.midX, y: link.frame.midY)) == true
          && link.accessibilityActivate() == true)
      report.table.rows[0][1] = MarkdownAutolink.link("Read report", to: second)
      await window.settle()
      let key = try #require(link.keyCommands?.first { $0.input == "\r" })
      let keyAction = try #require(key.action)
      let select = try #require(link.accessibilityCustomActions?.first { $0.name == "Select Text" })
      #expect(
        link.becomeFirstResponder() == true
          && UIApplication.shared.sendAction(keyAction, to: nil, from: key, for: nil) == true
          && visits == [first, first, second] && select.actionHandler?(select) == true)
      let selView = try #require(window.views(MessageTextSelectionView.self).first)
      #expect(selView.isFirstResponder && selView.copiedText == "Read report")
    }
  }
#endif
