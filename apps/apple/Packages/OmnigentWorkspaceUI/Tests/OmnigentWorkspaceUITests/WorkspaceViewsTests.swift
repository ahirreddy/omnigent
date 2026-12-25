#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentWorkspaceUI
  import Testing

  @Suite("Workspace browser, tree, and search views", .serialized) struct WorkspaceNavigationTests {
    private struct TreeEnv {
      let src: ListedSource
      let model: FileTreeModel
      let win: Win
    }
    private static let tree: [String: [WorkspaceEntry]] = [
      "": [ent("src", .directory), ent(".env", .file, 10), ent("readme.md", .file, 2_000)],
      "src": [ent("src/.hidden", .file, 1), ent("src/main.rs", .file, 40)], "empty": [],
    ]
    init() { RevFix.resetUI() }
    private func openTree(
      _ map: [String: [WorkspaceEntry]] = Self.tree, root: String? = nil,
      _ prep: (ListedSource) -> Void = { _ in }
    ) async -> TreeEnv {
      let src = run(ListedSource(map, root: root), prep)
      let model = await arun(FileTreeModel(source: src)) { await $0.loadRoot() }
      let win = Win(
        FileTreeView(model: model, source: src, actions: .none).makeView(), width: 320, height: 360)
      return TreeEnv(src: src, model: model, win: win)
    }
    private func withDoc(_ model: Browser, _ body: (Win) async throws -> Void) async throws {
      try await withWin(WorkspaceDocumentView(model: model, actions: .none).makeView()) {
        try await body($0)
      }
    }
    private func searchWin(
      _ model: ContentSearchModel, onOpen: @escaping (ContentMatch) -> Void = { _ in }
    ) -> Win {
      Win(
        ContentSearchPanel(model: model, source: SampleSrc(), actions: .none, onOpen: onOpen)
          .makeView(), width: 360, height: 480)
    }
    @Test func browserCompactFailuresDirtyCloseAndInvalidation() async throws {
      let compactModel = Browser(source: SampleSrc())
      try await withWin(WorkspaceBrowserView(model: compactModel).makeView(), 390, 500) { win in
        await win.settleTasks()
        await compactModel.open(.file(path: Samples.readmeFile.path, line: nil))
        await win.settleTasks()
        #expect(compactModel.document != nil)
        try win.clickID("workspace.panel.back")
        await win.expectWait { compactModel.document == nil && !win.segmentedPickers.isEmpty }
      }
      let (path, diffPath) = (Samples.mainFile.path, Samples.mainDiff.path)
      for (doc, failPath, err) in [
        (WorkspaceDocument.file(path: path, line: nil), path, WSFail(.notFound, message: "Gone")),
        (.diff(path: diffPath), diffPath, .init(.server, message: "Bad diff")),
      ] {
        let src = SampleSrc(failures: [failPath: err])
        let model = await arun(Browser(source: src)) { await $0.open(doc) }
        try await withDoc(model) { win in
          #expect(try win.shows(err.message))
          src.failures = [:]
          try win.click(try #require(win.controlFrames.last))
          await win.expectWait { model.file.value != nil || model.diff.value != nil }
        }
      }
      for (ans, closes, dirty) in [
        (NSApplication.ModalResponse.alertFirstButtonReturn, true, false),
        (.alertSecondButtonReturn, true, false), (.alertThirdButtonReturn, false, true),
      ] {
        let doc = WorkspaceDocument.file(path: path, line: nil)
        let model = await arun(Browser(source: SampleSrc())) { await $0.open(doc) }
        let edit = try #require(model.editors[path])
        (edit.autosaveDelay, edit.text) = (nil, "edited\n")
        await model.close(doc)
        _ = (#expect(model.pendingClose == doc), SystemSideEffects.answer(alert: ans))
        try await withDoc(model) { win in
          await win.expectWait { model.pendingClose == nil }
          chk(model.openDocuments.isEmpty == closes, edit.isDirty == dirty)
        }
      }
      let src = SampleSrc()
      let model = Browser(source: src)
      _ = await (model.tree.loadRoot(), model.open(.file(path: path, line: nil)))
      let before = src.requests.count
      await model.changedFilesInvalidated()
      let reqs = src.requests.dropFirst(before)
      let badComments = run(ListedSource()) {
        $0.commentsFailure = WSFail(.server, message: "No comments")
      }
      let browser = await arun(Browser(source: badComments)) {
        await $0.open(.file(path: path, line: nil))
      }
      chk(
        reqs.contains { $0.hasPrefix("list") }, reqs.contains { $0.contains("changes") },
        reqs.contains { $0.contains(path) }, browser.file.value?.path == path,
        browser.comments[path]?.failure?.message == "No comments")
    }
    @Test func fileTreeRetryToolbarChevronGlobsPaginationRaceAndOwner() async throws {
      let env = await openTree {
        $0.failure = WSFail(.runnerOffline, message: "The agent is asleep")
      }
      let (src, model, win) = (env.src, env.model, env.win)
      defer { win.close() }
      #expect(try win.allText().contains("Agent Is Asleep"))
      src.failure = nil
      try win.click(try #require(win.controlFrames.last))
      await win.expectWait { model.has("readme.md") }
      let hidBefore = !model.has(".env")
      try win.click(win.appKitButtons[1])
      let hidAfter = (model.showsHidden, model.has(".env"))
      src.requests = []
      try await win.clickWait(win.appKitButtons[2]) { src.requests == ["list "] }
      try win.pick("Size")
      let chev = try #require(
        win.allViews.compactMap { $0 as? MacFileTreeCell }.first { $0.row?.id == "src" }?.disclosure
      )
      try win.click(chev.convert(chev.bounds, to: win.host))
      await win.expectWait { model.has("src/main.rs") }
      (src.matches, model.searchDelay) = (
        .init(entries: [.init(path: "src/main.rs", kind: .file)], truncated: true),
        .milliseconds(10)
      )
      try win.fill(0, "mai")
      await win.expectWait { src.pathSearches.last == ["mai", "", ""] }
      try await win.clickWait(try #require(win.appKitButtons.first)) {
        win.editableFields.count == 3
      }
      for (idx, txt, exp) in [
        (1, "src/**", ["mai", "src/**", ""]), (2, "*.md", ["mai", "src/**", "*.md"]),
      ] {
        try win.fill(idx, txt)
        await win.expectWait { src.pathSearches.last == exp }
      }
      let pEnv = await openTree { $0.nextCursors[""] = "next" }
      defer { pEnv.win.close() }
      pEnv.src.entries[""] = [ent("zz.txt")]
      try await pEnv.win.clickWait(try #require(pEnv.win.appKitButtons.last)) {
        pEnv.model.has("zz.txt")
      }
      let raceSrc = run(ListedSource(Self.tree)) {
        $0.failure = WSFail(.runnerOffline, message: "Connecting")
      }
      let raceModel = FileTreeModel(source: raceSrc)
      var release: CheckedContinuation<Void, Never>?
      raceSrc.beforeDirectoryRead = { await withCheckedContinuation { release = $0 } }
      let stale = Task { await raceModel.loadRoot() }
      while release == nil { await Task.yield() }
      (raceSrc.beforeDirectoryRead, raceSrc.failure) = (nil, nil)
      _ = await (raceModel.retry(raceModel.root), release?.resume())
      await stale.value
      let map = [
        "": [], "/": [], "/work": [ent("/work/repo", .directory)],
        "/work/repo": [ent("/work/repo/notes.md")],
      ]
      let hEnv = await openTree(map, root: "/work/repo")
      defer { hEnv.win.close() }
      let noParent = hEnv.model.parentFolder == nil
      hEnv.src.canBrowseHost = true
      let hasParent = hEnv.model.parentFolder == "/work"
      try hEnv.win.pick("Go to Parent Folder", popUp: 1)
      await hEnv.win.expectWait { hEnv.model.root == "/work" && hEnv.model.parentFolder == "/" }
      await hEnv.model.reveal("notes.md")
      var opened = ""
      await hEnv.model.activateSelection { opened = $0.path }
      hEnv.src.canBrowseHost = false
      await hEnv.model.dismissHostFolders()
      chk(
        hidBefore, hidAfter.0, hidAfter.1, model.sort == .size, model.has("src/main.rs"),
        raceModel.hasLoadedRoot, raceModel.rootFailure == nil, noParent, hasParent,
        opened == "notes.md", hEnv.model.root.isEmpty)
    }
    @Test func contentSearchTogglesFiltersKeyboardAndMenus() async throws {
      let model = ContentSearchModel(source: SampleSrc())
      let win = searchWin(model)
      defer { win.close() }
      for tag in ["case", "regex", "filters"] { try win.clickID("workspace.search." + tag) }
      chk(model.query.caseSensitive, model.query.regex, model.showsFilters)
      await win.settleTasks()
      try #require(win.editableFields.count == 3)
      for (idx, val) in [(0, "needle"), (1, "src/**"), (2, "*.md")] {
        try win.fill(idx, val, enter: true)
        await win.expectWait { model.searchedQuery != nil }
      }
      await win.expectWait {
        model.searchedQuery?.query == "needle" && model.searchedQuery?.include == ["src/**"]
          && model.searchedQuery?.exclude == ["*.md"] && model.query.hasFilters
      }
      let searched = Samples.searchedModel()
      let firstFile = try #require(searched.state.value?.files.first)
      var opened: [ContentMatch] = []
      let navWin = searchWin(searched) { opened.append($0) }
      defer { navWin.close() }
      let tbl = try navWin.view(NSTableView.self)
      let scroll = try #require(tbl.enclosingScrollView)
      let box = scroll.convert(scroll.bounds, to: navWin.host)
      try navWin.click(CGPoint(x: box.midX, y: box.maxY - 10))
      try await navWin.tapKey(125, "\u{F701}")
      let first = try #require(searched.selection)
      try await navWin.tapKey(125, "\u{F701}")
      let moved = searched.selection != first
      _ = try await (navWin.tapKey(126, "\u{F700}"), navWin.tapKey(36, "\r"))
      SystemSideEffects.reset()
      func copyRow(_ row: Int, _ title: String) throws -> String? {
        let rect = tbl.convert(tbl.rect(ofRow: row), to: navWin.host)
        let menu = try #require(try navWin.contextMenuUnder(CGPoint(x: rect.midX, y: rect.midY)))
        try navWin.choose(title, in: menu)
        return SystemSideEffects.pasteboard.string(forType: .string)
      }
      chk(
        moved, searched.selection == first, opened.map(\.id) == [first],
        try copyRow(0, "Copy Absolute Path") == SampleSrc().absoluteLocation(of: firstFile.path),
        try copyRow(1, "Copy Path") == firstFile.path)
    }
  }

  @Suite("File viewer, editor, and comments views", .serialized) struct FileViewerAndEditorTests {
    init() { RevFix.resetUI() }
    private func viewer(
      _ file: WorkspaceFile = RevFix.textFile(), line: UInt64? = nil, editor: FileEditor? = nil,
      review: FileReviewContext? = nil, ctx: NativeViewContext = .init(), width: CGFloat = 700,
      height: CGFloat = 400
    ) -> Win {
      Win(
        FileViewerView(
          file: file, line: line, source: SampleSrc(),
          actions: mod(WorkspaceActions()) { $0.canEdit = true }, editor: editor, review: review
        ).makeView(in: ctx), width: width, height: height)
    }
    private func editorShown(_ win: Win) -> NSTextView? {
      try? win.view(NSTextView.self, id: "workspace.editor")
    }
    private func commentsWin(_ review: FileReviewContext, selected: String? = nil) -> Win {
      var sel = selected
      return Win(
        FileCommentsPanel(
          review: review, selectedID: NativeValue(get: { sel }, set: { sel = $0 }), close: {}
        ).makeView(), width: 340, height: 520)
    }
    @Test func viewerModesCommentsMarkdownRoutingFindAndOffsets() async throws {
      let modePref = { UserDefaults.standard.string(forKey: "workspace.fileViewMode") }
      let win = viewer(
        editor: RevFix.editor(), review: RevFix.context(comments: [RevFix.comment("one")]),
        width: 900)
      defer { win.close() }
      let initState = (win.segmentedPickers.first?.segmentCount, editorShown(win) == nil)
      try win.clickSegment(1)
      let editState = (editorShown(win)?.string, modePref())
      try win.clickSegment(0)
      let (srcState, before) = ((editorShown(win) == nil, modePref()), win.appKitButtons.count)
      try win.click(try #require(win.appKitButtons.first))
      let shown = try win.allText()
      try win.clickID("workspace.comments.close")
      let afterClose = (
        win.appKitButtons.count == before,
        !UserDefaults.standard.bool(forKey: FileViewerView.showsCommentsKey)
      )
      UserDefaults.standard.set("preview", forKey: "workspace.fileViewMode")
      let cited = viewer(
        RevFix.textFile("doc.md", "# Title\n\nCited"), line: 3,
        editor: RevFix.editor(path: "doc.md", text: "# Title\n\nCited"))
      defer { cited.close() }
      let bigText = String(repeating: "🐚", count: WorkspaceMarkdownFileRouting.richLimit / 4 + 1)
      var file = RevFix.textFile("large.md", bigText)
      let bigEd = RevFix.editor(path: file.path, text: bigText)
      let route = WorkspaceMarkdownFileRouting(file: file, editor: bigEd)
      let bigOK = (
        route.modes, route.mode(preference: .edit, visit: nil),
        route.mode(preference: .source, visit: nil)
      )
      file.byteCount = UInt64(WorkspaceMarkdownFileRouting.previewLimit) + 1
      let overLimit = WorkspaceMarkdownFileRouting(file: file, editor: nil).modes
      file.preview = .text(TextPreview(text: "# First", lineCount: 1, serverTruncated: true))
      let truncated = WorkspaceMarkdownFileRouting(file: file, editor: bigEd).modes
      let ctx = mod(NativeViewContext()) {
        $0.workspaceMarkdownRenderer = WorkspaceMarkdownRenderer(id: "test") { text, _ in
          WorkspaceLabel(text)
        }
      }
      let findText = "🐚Beta BETa\n\n~~~mermaid\nbeTa\n~~~"
      let findEd = RevFix.editor(path: "notes/plan.md", text: findText)
      let findWin = viewer(
        RevFix.textFile("notes/plan.md", findText), editor: findEd, ctx: ctx, width: 680,
        height: 480)
      defer { findWin.close() }
      try findWin.clickSegment(2)
      let openedFind = try findWin.pressShortcut("f", keyCode: 3)
      try findWin.type("beta")
      let match1 = try findWin.shows("1 of 3")
      try findWin.pressReturn(modifiers: .shift)
      let match3 = try findWin.shows("3 of 3")
      try findWin.pressReturn()
      let (matchWrap, cleanEd) = (try findWin.shows("1 of 3"), !findEd.isDirty)
      findEd.serverChanged("betaX updated")
      await findWin.expectWait { (try? findWin.shows("1 of 1")) == true }
      try findWin.pressEscape()
      let closedFind = try !findWin.shows("1 of 1")
      findEd.text = "dirty edit"
      for (ans, seg, dirty) in [
        (NSApplication.ModalResponse.alertThirdButtonReturn, 2, true),
        (.alertSecondButtonReturn, 0, false),
      ] {
        _ = (SystemSideEffects.answer(alert: ans), try findWin.clickSegment(0))
        await findWin.settleTasks()
        chk(findWin.segmentedPickers.first?.selectedSegment == seg, findEd.isDirty == dirty)
      }
      let lines = SourceLines(
        CodeTextView(
          preview: TextPreview(text: "🧩a\r\n\nlet café = 1\r\n", lineCount: 3), markedLine: nil
        ).lines)
      chk(
        initState.0 == 2, initState.1, editState.0 == "old pond\n", editState.1 == "edit",
        srcState.0, srcState.1 == "source", shown.contains("Check this"), afterClose.0,
        afterClose.1, cited.segmentedPickers.first?.selectedSegment == 1, modePref() == "preview",
        bigOK.0 == [.preview, .edit], bigOK.1 == .preview, bigOK.2 == .edit, overLimit == [.source],
        truncated == [.source], openedFind, match1, match3, matchWrap, cleanEd, closedFind,
        findEd.text == "betaX updated", lines.offsets == [0, 5, 6],
        lines.range(of: 0) == NSRange(location: 0, length: 3), lines.index(at: 4) == 0,
        lines.index(at: 5) == 1, lines.index(at: 6) == 2,
        lines.range(for: SourceCommentMark(id: "p", columns: 0..<1), on: 0)
          == NSRange(location: 0, length: 2))
    }
    // swiftlint:disable legacy_objc_type
    @Test func editorSelectionShortcutsSaveRevertConflictAndDiagram() async throws {
      var (writes, diagWrites): ([String], [String]) = ([], [])
      var commented: [FileTextSpan] = []
      let editor = run(
        FileEditor(path: "poems/haiku.txt", text: "one\ntwo\nthree\n", lineEnding: .lf) { txt, _ in
          _ = await (Task.yield(), writes.append(txt))
          return .saved
        }
      ) { $0.autosaveDelay = nil }
      let spy = ReviewSpy()
      let win = Win(
        FileEditorView(
          editor: editor, language: .swift, isMarkdown: true, review: RevFix.context(spy: spy),
          comment: { commented.append($0) }
        ).makeView(), width: 760, height: 360)
      defer { win.close() }
      let (plain, txt) = (win.appKitButtons.count, try win.view(NSTextView.self))
      let saveBtns = {
        win.appKitButtons.filter {
          ["workspace.editor.revert", "workspace.editor.save"].contains(
            $0.accessibilityIdentifier())
        }
      }
      txt.setSelectedRange(NSRange(location: 4, length: 5))
      await win.expectWait { win.appKitButtons.count == plain + 3 }
      for btn in win.appKitButtons.suffix(3) { try win.click(btn) }
      txt.setSelectedRange(NSRange(location: 4, length: 0))
      await win.expectWait { win.appKitButtons.count == plain }
      let box = txt.convert(txt.bounds, to: win.host)
      try win.click(CGPoint(x: box.minX + 8, y: box.minY + 16))
      _ = try await (win.pressShortcut("s", keyCode: 1), win.settleTasks())
      let noWriteYet = writes.isEmpty
      txt.setSelectedRange(NSRange(location: 0, length: 3))
      for (key, code, pfx) in [
        ("b", UInt16(11), "**one**\n"), ("b", 11, "one\n"), ("i", 34, "*one*\n"),
      ] {
        #expect(try win.pressShortcut(key, keyCode: code))
        await win.expectWait { editor.text.hasPrefix(pfx) }
      }
      #expect(try win.pressShortcut("s", keyCode: 1))
      await win.expectWait { writes == ["*one*\ntwo\nthree\n"] && !editor.isDirty }
      _ = (txt.setSelectedRange(NSRange(location: 0, length: 0)), try win.type("x"))
      await win.expectWait { editor.text.hasPrefix("x*one*\n") }
      for (selName, pfx) in [("undo:", "*one*\n"), ("redo:", "x*one*\n")] {
        #expect(win.sendMenuCommand(Selector((selName))))
        await win.expectWait { editor.text.hasPrefix(pfx) }
      }
      try await win.clickWait(saveBtns()[1]) { editor.status == .saved && !editor.isDirty }
      txt.insertText("!", replacementRange: NSRange(location: 0, length: 0))
      await win.expectWait { editor.isDirty && saveBtns().allSatisfy(\.isEnabled) }
      try await win.clickWait(saveBtns()[0]) {
        txt.string == "x*one*\ntwo\nthree\n" && !editor.isDirty
      }
      for (mine, theirs, btnID, exp) in [
        ("mine\n", "theirs\n", "workspace.editor.loadLatest", "theirs\n"),
        ("overwrite\n", "other\n", "workspace.editor.keepMine", "overwrite\n"),
      ] {
        editor.text = mine
        _ = await (editor.serverChanged(theirs), win.settleTasks())
        _ = (#expect(!saveBtns()[1].isEnabled), try win.clickID(btnID))
        await win.expectWait { editor.conflict == nil && !editor.isDirty && editor.text == exp }
      }
      let src = "# Status 🐚\n\n```mermaid\nflowchart LR\nA --> B\n```\n\nMore.\n"
      let diagEd = run(
        FileEditor(path: "diagram.md", text: src, lineEnding: .lf) { content, _ in
          diagWrites.append(content)
          return .saved
        }
      ) { $0.autosaveDelay = nil }
      let (doc, view) = (MDDoc(src), NSTextView())
      var sel: NSRange?
      let diagBlock = try #require(doc.blocks.first { $0.isDiagram })
      let coord = CodeEditorTextView.Coordinator(
        editor: diagEd, language: .markdown, scheme: .light, onSelection: { sel = $0 },
        markdownDocument: doc, markdownBlock: diagBlock)
      view.delegate = coord
      unsafe coord.load(view.textStorage)
      view.insertText("Beta", replacementRange: (view.string as NSString).range(of: "B"))
      coord.selectionChanged((view.string as NSString).range(of: "Beta"))
      await diagEd.save()
      chk(
        commented.map(\.linesTitle) == ["lines 2-3"],
        spy.log == ["attach poems/haiku.txt:2-3", "ask two\nt"], noWriteYet,
        (diagEd.text as NSString).substring(with: try #require(sel)) == "Beta", !diagEd.isDirty,
        diagWrites == [src.replacingOccurrences(of: "A --> B", with: "A --> Beta")])
    }
    // swiftlint:enable legacy_objc_type
    @Test func commentsPanelAndComposerSheet() async throws {
      let (open, spy) = (RevFix.comment("open-one"), ReviewSpy())
      let sent = RevFix.comment("sent-one", body: "Already sent", isOpen: false, canModify: false)
      let btns = { (win: Win) in
        win.appKitButtons.filter { $0.accessibilityIdentifier() != "workspace.comments.addressAll" }
      }
      let panel = commentsWin(RevFix.context(comments: [open, sent], spy: spy))
      defer { panel.close() }
      let openText = try panel.allText()
      try panel.clickID("workspace.comments.addressAll")
      await panel.expectWait { spy.log == ["sendAll"] }
      try #require(btns(panel).count == 4)
      _ = try await (panel.click(btns(panel)[1]), panel.settleTasks())
      _ = try await (panel.fill(0, " please  "), panel.settleTasks())
      let saveBtn = try #require(btns(panel).first { $0.title == "Save" })
      try await panel.clickWait(saveBtn) { spy.log.count == 2 && btns(panel).count == 4 }
      let editedLog = spy.log.last
      try await panel.clickWait(btns(panel)[2]) { spy.log.last == "upd open-one:-:false" }
      try await panel.clickWait(try #require(btns(panel).last)) { spy.log.last == "del open-one" }
      try panel.clickSegment(1)
      await panel.expectWait { btns(panel).count == 2 }
      let sentText = try panel.allText()
      try await panel.clickWait(btns(panel)[1]) { spy.log.last == "upd sent-one:-:true" }
      let readOnly = mod(RevFix.context(comments: [open, sent], canComment: false)) {
        $0.commentLink = {
          URL(string: "https://example.com/c/session?file=notes.md&comment=" + $0)
        }
      }
      let linked = commentsWin(readOnly, selected: sent.id)
      defer { linked.close() }
      await linked.expectWait { linked.segmentedPickers.first?.selectedSegment == 1 }
      try linked.click(try #require(btns(linked).last))
      let span = FileTextSpan(
        path: "a.txt", start: 0, end: 3, firstLine: 2, lastLine: 4, text: "one\ntwo")
      let failSpy = run(ReviewSpy()) { $0.failure = WSFail(.server, message: "Could not comment") }
      let failWin = Win(
        CommentComposer(span: span, add: RevFix.context(spy: failSpy).add).makeView(), width: 420,
        height: 260)
      defer { failWin.close() }
      let send = try failWin.button(id: "workspace.review.commentSend")
      let input = try #require(failWin.editableFields.first)
      let disabledBefore = !send.isEnabled
      _ = try await (failWin.fill(0, "Why?"), failWin.settleTasks(), failWin.click(send))
      await failWin.settleTasks()
      let (sheetSpy, trigger) = (ReviewSpy(), WorkspaceButton("Comment"))
      let review = RevFix.context(spy: sheetSpy)
      trigger.invoke = { [weak trigger] in
        CommentComposer(span: span, add: review.add).present(
          in: mod(NativeViewContext()) { $0.presentationAnchor = trigger })
      }
      try await withWin(trigger as NSView, 420, 300) { sheetWin in
        for (typed, submit) in [("Dismiss me", false), ("Keep me", true)] {
          try sheetWin.clickControl(at: 0)
          await sheetWin.expectWait { sheetWin.window.attachedSheet != nil }
          _ = try await (sheetWin.fill(0, typed), sheetWin.settleTasks())
          if submit {
            #expect(try sheetWin.pressShortcut("\r", keyCode: 36, modifiers: []))
          } else {
            try sheetWin.pressEscape()
          }
          await sheetWin.expectWait { sheetWin.window.attachedSheet == nil }
        }
      }
      chk(
        openText.contains("Check this"), !openText.contains("Already sent"),
        editedLog?.contains("please") == true, sentText.contains("Already sent"),
        SystemSideEffects.pasteboard.string(forType: .string)
          == readOnly.commentLink?(sent.id)?.absoluteString, disabledBefore,
        try failWin.allText().contains("Could not comment"), input.stringValue == "Why?",
        sheetSpy.log == ["add Keep me@a.txt:2-4"])
    }
  }
#endif
