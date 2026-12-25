#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentWorkspaceUI
  import Testing

  @Suite("Workspace browser, tree, and search views", .serialized)
  struct WorkspaceNavigationTests {
    private static func ent(
      _ path: String, _ kind: WorkspaceEntryKind = .file, _ size: UInt64? = nil
    ) -> WorkspaceEntry {
      .init(path: path, kind: kind, size: size)
    }
    private static let tree: [String: [WorkspaceEntry]] = [
      "": [ent("src", .directory), ent(".env", .file, 10), ent("readme.md", .file, 2_000)],
      "src": [ent("src/.hidden", .file, 1), ent("src/main.rs", .file, 40)], "empty": [],
    ]
    init() { RevFix.resetUI() }
    private func openTree(
      _ map: [String: [WorkspaceEntry]] = Self.tree, root: String? = nil,
      _ prep: (ListedSource) -> Void = { _ in }
    ) async -> (ListedSource, FileTreeModel, Win) {
      let src = ListedSource(map, root: root)
      prep(src)
      let model = FileTreeModel(source: src)
      await model.loadRoot()
      return (
        src, model,
        Win(
          FileTreeView(model: model, source: src, actions: .none).makeView(), width: 320,
          height: 360)
      )
    }
    private func docWin(_ model: Browser) -> Win {
      Win(WorkspaceDocumentView(model: model, actions: .none).makeView(), width: 760, height: 480)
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
      let compact = Win(
        WorkspaceBrowserView(model: compactModel).makeView(), width: 390, height: 500)
      defer { compact.close() }
      await compact.settleTasks()
      await compactModel.open(.file(path: Samples.readmeFile.path, line: nil))
      await compact.settleTasks()
      #expect(compactModel.document != nil)
      try compact.clickID("workspace.panel.back")
      await compact.expectWait { compactModel.document == nil && !compact.segmentedPickers.isEmpty }
      let (path, diffPath) = (Samples.mainFile.path, Samples.mainDiff.path)
      for (doc, failPath, err) in [
        (WorkspaceDocument.file(path: path, line: nil), path, WSFail(.notFound, message: "Gone")),
        (.diff(path: diffPath), diffPath, .init(.server, message: "Bad diff")),
      ] {
        let src = SampleSrc(failures: [failPath: err])
        let model = Browser(source: src)
        await model.open(doc)
        let win = docWin(model)
        defer { win.close() }
        #expect(try win.shows(err.message))
        src.failures = [:]
        try win.click(try #require(win.controlFrames.last))
        await win.expectWait { model.file.value != nil || model.diff.value != nil }
      }
      for (ans, closes, dirty) in [
        (NSApplication.ModalResponse.alertFirstButtonReturn, true, false),
        (.alertSecondButtonReturn, true, false), (.alertThirdButtonReturn, false, true),
      ] {
        let (model, doc) = (
          Browser(source: SampleSrc()), WorkspaceDocument.file(path: path, line: nil)
        )
        await model.open(doc)
        let edit = try #require(model.editors[path])
        (edit.autosaveDelay, edit.text) = (nil, "edited\n")
        await model.close(doc)
        #expect(model.pendingClose == doc)
        SystemSideEffects.answer(alert: ans)
        let win = docWin(model)
        defer { win.close() }
        await win.expectWait { model.pendingClose == nil }
        #expect(model.openDocuments.isEmpty == closes && edit.isDirty == dirty)
      }
      let src = SampleSrc()
      let model = Browser(source: src)
      await model.tree.loadRoot()
      await model.open(.file(path: path, line: nil))
      let before = src.requests.count
      await model.changedFilesInvalidated()
      let reqs = src.requests.dropFirst(before)
      let badComments = ListedSource()
      badComments.commentsFailure = WSFail(.server, message: "No comments")
      let browser = Browser(source: badComments)
      await browser.open(.file(path: path, line: nil))
      #expect(
        reqs.contains { $0.hasPrefix("list") } && reqs.contains { $0.contains("changes") }
          && reqs.contains { $0.contains(path) })
      #expect(
        browser.file.value?.path == path
          && browser.comments[path]?.failure?.message == "No comments")
    }
    @Test func fileTreeRetryToolbarChevronGlobsPaginationRaceAndOwner() async throws {
      let (src, model, win) = await openTree {
        $0.failure = WSFail(.runnerOffline, message: "The agent is asleep")
      }
      defer { win.close() }
      #expect(try win.allText().contains("Agent Is Asleep"))
      src.failure = nil
      try win.click(try #require(win.controlFrames.last))
      await win.expectWait { model.has("readme.md") }
      #expect(!model.has(".env"))
      try win.click(win.appKitButtons[1])
      #expect(model.showsHidden && model.has(".env"))
      src.requests = []
      try await win.clickWait(win.appKitButtons[2]) { src.requests == ["list "] }
      try win.pick("Size")
      #expect(model.sort == .size)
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
      #expect(model.has("src/main.rs"))
      let (paged, pModel, pWin) = await openTree { $0.nextCursors[""] = "next" }
      defer { pWin.close() }
      paged.entries[""] = [Self.ent("zz.txt")]
      try await pWin.clickWait(try #require(pWin.appKitButtons.last)) { pModel.has("zz.txt") }
      let raceSrc = ListedSource(Self.tree)
      let raceModel = FileTreeModel(source: raceSrc)
      raceSrc.failure = WSFail(.runnerOffline, message: "Connecting")
      var release: CheckedContinuation<Void, Never>?
      raceSrc.beforeDirectoryRead = { await withCheckedContinuation { release = $0 } }
      let stale = Task { await raceModel.loadRoot() }
      while release == nil { await Task.yield() }
      (raceSrc.beforeDirectoryRead, raceSrc.failure) = (nil, nil)
      await raceModel.retry(raceModel.root)
      release?.resume()
      await stale.value
      #expect(raceModel.hasLoadedRoot && raceModel.rootFailure == nil)
      let map = [
        "": [], "/": [], "/work": [Self.ent("/work/repo", .directory)],
        "/work/repo": [Self.ent("/work/repo/notes.md")],
      ]
      let (hostSrc, hostModel, hostWin) = await openTree(map, root: "/work/repo")
      defer { hostWin.close() }
      #expect(hostModel.parentFolder == nil)
      hostSrc.canBrowseHost = true
      #expect(hostModel.parentFolder == "/work")
      try hostWin.pick("Go to Parent Folder", popUp: 1)
      await hostWin.expectWait { hostModel.root == "/work" && hostModel.parentFolder == "/" }
      await hostModel.reveal("notes.md")
      var opened = ""
      await hostModel.activateSelection { opened = $0.path }
      hostSrc.canBrowseHost = false
      await hostModel.dismissHostFolders()
      #expect(opened == "notes.md" && hostModel.root.isEmpty)
    }
    @Test func contentSearchTogglesFiltersKeyboardAndMenus() async throws {
      let model = ContentSearchModel(source: SampleSrc())
      let win = searchWin(model)
      defer { win.close() }
      for tag in ["case", "regex", "filters"] { try win.clickID("workspace.search." + tag) }
      #expect(model.query.caseSensitive && model.query.regex && model.showsFilters)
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
      #expect(searched.selection != first)
      try await navWin.tapKey(126, "\u{F700}")
      try await navWin.tapKey(36, "\r")
      #expect(searched.selection == first && opened.map(\.id) == [first])
      SystemSideEffects.reset()
      let copyRow: (Int, String) throws -> String? = { row, title in
        let rect = tbl.convert(tbl.rect(ofRow: row), to: navWin.host)
        let menu = try #require(try navWin.contextMenuUnder(CGPoint(x: rect.midX, y: rect.midY)))
        try navWin.choose(title, in: menu)
        return SystemSideEffects.pasteboard.string(forType: .string)
      }
      #expect(
        try copyRow(0, "Copy Absolute Path") == SampleSrc().absoluteLocation(of: firstFile.path))
      #expect(try copyRow(1, "Copy Path") == firstFile.path)
    }
  }

  @Suite("File viewer, editor, and comments views", .serialized)
  struct FileViewerAndEditorTests {
    init() { RevFix.resetUI() }
    private func viewer(
      _ file: WorkspaceFile = RevFix.textFile(), line: UInt64? = nil, editor: FileEditor? = nil,
      review: FileReviewContext? = nil, ctx: NativeViewContext = .init(), width: CGFloat = 700,
      height: CGFloat = 400
    ) -> Win {
      var act = WorkspaceActions()
      act.canEdit = true
      let view = FileViewerView(
        file: file, line: line, source: SampleSrc(), actions: act, editor: editor, review: review)
      return Win(view.makeView(in: ctx), width: width, height: height)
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
      #expect(win.segmentedPickers.first?.segmentCount == 2 && editorShown(win) == nil)
      try win.clickSegment(1)
      #expect(editorShown(win)?.string == "old pond\n" && modePref() == "edit")
      try win.clickSegment(0)
      #expect(editorShown(win) == nil && modePref() == "source")
      let before = win.appKitButtons.count
      try win.click(try #require(win.appKitButtons.first))
      let shown = try win.allText()
      try win.clickID("workspace.comments.close")
      #expect(
        shown.contains("Check this") && win.appKitButtons.count == before
          && !UserDefaults.standard.bool(forKey: FileViewerView.showsCommentsKey))
      UserDefaults.standard.set("preview", forKey: "workspace.fileViewMode")
      let cited = viewer(
        RevFix.textFile("doc.md", "# Title\n\nCited"), line: 3,
        editor: RevFix.editor(path: "doc.md", text: "# Title\n\nCited"))
      defer { cited.close() }
      #expect(cited.segmentedPickers.first?.selectedSegment == 1 && modePref() == "preview")
      let bigText = String(repeating: "🐚", count: WorkspaceMarkdownFileRouting.richLimit / 4 + 1)
      var file = RevFix.textFile("large.md", bigText)
      let bigEd = RevFix.editor(path: file.path, text: bigText)
      let route = WorkspaceMarkdownFileRouting(file: file, editor: bigEd)
      #expect(
        route.modes == [.preview, .edit] && route.mode(preference: .edit, visit: nil) == .preview
          && route.mode(preference: .source, visit: nil) == .edit)
      file.byteCount = UInt64(WorkspaceMarkdownFileRouting.previewLimit) + 1
      #expect(WorkspaceMarkdownFileRouting(file: file, editor: nil).modes == [.source])
      file.preview = .text(TextPreview(text: "# First", lineCount: 1, serverTruncated: true))
      #expect(WorkspaceMarkdownFileRouting(file: file, editor: bigEd).modes == [.source])
      var ctx = NativeViewContext()
      ctx.workspaceMarkdownRenderer = WorkspaceMarkdownRenderer(id: "test") { text, _ in
        WorkspaceLabel(text)
      }
      let findText = "🐚Beta BETa\n\n~~~mermaid\nbeTa\n~~~"
      let findEd = RevFix.editor(path: "notes/plan.md", text: findText)
      let findWin = viewer(
        RevFix.textFile("notes/plan.md", findText), editor: findEd, ctx: ctx, width: 680,
        height: 480)
      defer { findWin.close() }
      try findWin.clickSegment(2)
      #expect(try findWin.pressShortcut("f", keyCode: 3))
      try findWin.type("beta")
      #expect(try findWin.shows("1 of 3"))
      try findWin.pressReturn(modifiers: .shift)
      #expect(try findWin.shows("3 of 3"))
      try findWin.pressReturn()
      #expect(try findWin.shows("1 of 3"))
      #expect(!findEd.isDirty)
      findEd.serverChanged("betaX updated")
      await findWin.expectWait { (try? findWin.shows("1 of 1")) == true }
      try findWin.pressEscape()
      #expect(try !findWin.shows("1 of 1"))
      findEd.text = "dirty edit"
      for (ans, seg, dirty) in [
        (NSApplication.ModalResponse.alertThirdButtonReturn, 2, true),
        (.alertSecondButtonReturn, 0, false),
      ] {
        SystemSideEffects.answer(alert: ans)
        try findWin.clickSegment(0)
        await findWin.settleTasks()
        #expect(findWin.segmentedPickers.first?.selectedSegment == seg && findEd.isDirty == dirty)
      }
      #expect(findEd.text == "betaX updated")
      let preview = TextPreview(text: "🧩a\r\n\nlet café = 1\r\n", lineCount: 3)
      let lines = SourceLines(CodeTextView(preview: preview, markedLine: nil).lines)
      #expect(lines.offsets == [0, 5, 6] && lines.range(of: 0) == NSRange(location: 0, length: 3))
      #expect(lines.index(at: 4) == 0 && lines.index(at: 5) == 1 && lines.index(at: 6) == 2)
      #expect(
        lines.range(for: SourceCommentMark(id: "p", columns: 0..<1), on: 0)
          == NSRange(location: 0, length: 2))
    }
    // swiftlint:disable legacy_objc_type
    @Test func editorSelectionShortcutsSaveRevertConflictAndDiagram() async throws {
      var writes: [String] = []
      let editor = FileEditor(path: "poems/haiku.txt", text: "one\ntwo\nthree\n", lineEnding: .lf) {
        content, _ in
        await Task.yield()
        writes.append(content)
        return .saved
      }
      editor.autosaveDelay = nil
      let spy = ReviewSpy()
      var commented: [FileTextSpan] = []
      let win = Win(
        FileEditorView(
          editor: editor, language: .swift, isMarkdown: true, review: RevFix.context(spy: spy),
          comment: { commented.append($0) }
        ).makeView(),
        width: 760, height: 360)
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
      #expect(
        commented.map(\.linesTitle) == ["lines 2-3"]
          && spy.log == ["attach poems/haiku.txt:2-3", "ask two\nt"])
      txt.setSelectedRange(NSRange(location: 4, length: 0))
      await win.expectWait { win.appKitButtons.count == plain }
      let box = txt.convert(txt.bounds, to: win.host)
      try win.click(CGPoint(x: box.minX + 8, y: box.minY + 16))
      try win.pressShortcut("s", keyCode: 1)
      await win.settleTasks()
      #expect(writes.isEmpty)
      txt.setSelectedRange(NSRange(location: 0, length: 3))
      for (key, code, pfx) in [
        ("b", UInt16(11), "**one**\n"), ("b", 11, "one\n"), ("i", 34, "*one*\n"),
      ] {
        #expect(try win.pressShortcut(key, keyCode: code))
        await win.expectWait { editor.text.hasPrefix(pfx) }
      }
      #expect(try win.pressShortcut("s", keyCode: 1))
      await win.expectWait { writes == ["*one*\ntwo\nthree\n"] && !editor.isDirty }
      txt.setSelectedRange(NSRange(location: 0, length: 0))
      try win.type("x")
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
        editor.serverChanged(theirs)
        await win.settleTasks()
        #expect(!saveBtns()[1].isEnabled)
        try win.clickID(btnID)
        await win.expectWait { editor.conflict == nil && !editor.isDirty && editor.text == exp }
      }
      let src = "# Status 🐚\n\n```mermaid\nflowchart LR\nA --> B\n```\n\nMore.\n"
      var diagWrites: [String] = []
      let diagEd = FileEditor(path: "diagram.md", text: src, lineEnding: .lf) { content, _ in
        diagWrites.append(content)
        return .saved
      }
      diagEd.autosaveDelay = nil
      let doc = MDDoc(src)
      var sel: NSRange?
      let diagBlock = try #require(doc.blocks.first { $0.isDiagram })
      let coord = CodeEditorTextView.Coordinator(
        editor: diagEd, language: .markdown, scheme: .light, onSelection: { sel = $0 },
        markdownDocument: doc, markdownBlock: diagBlock)
      let view = NSTextView()
      view.delegate = coord
      unsafe coord.load(view.textStorage)
      view.insertText("Beta", replacementRange: (view.string as NSString).range(of: "B"))
      coord.selectionChanged((view.string as NSString).range(of: "Beta"))
      let range = try #require(sel)
      await diagEd.save()
      #expect((diagEd.text as NSString).substring(with: range) == "Beta" && !diagEd.isDirty)
      #expect(diagWrites == [src.replacingOccurrences(of: "A --> B", with: "A --> Beta")])
    }
    // swiftlint:enable legacy_objc_type
    @Test func commentsPanelAndComposerSheet() async throws {
      let (open, sent) = (
        RevFix.comment("open-one"),
        RevFix.comment("sent-one", body: "Already sent", isOpen: false, canModify: false)
      )
      let btns = { (win: Win) in
        win.appKitButtons.filter { $0.accessibilityIdentifier() != "workspace.comments.addressAll" }
      }
      let spy = ReviewSpy()
      let panel = commentsWin(RevFix.context(comments: [open, sent], spy: spy))
      defer { panel.close() }
      let openText = try panel.allText()
      #expect(openText.contains("Check this") && !openText.contains("Already sent"))
      try panel.clickID("workspace.comments.addressAll")
      await panel.expectWait { spy.log == ["sendAll"] }
      try #require(btns(panel).count == 4)
      try panel.click(btns(panel)[1])
      await panel.settleTasks()
      try panel.fill(0, " please  ")
      await panel.settleTasks()
      let saveBtn = try #require(btns(panel).first { $0.title == "Save" })
      try await panel.clickWait(saveBtn) { spy.log.count == 2 && btns(panel).count == 4 }
      #expect(spy.log.last?.contains("please") == true)
      try await panel.clickWait(btns(panel)[2]) { spy.log.last == "upd open-one:-:false" }
      try await panel.clickWait(try #require(btns(panel).last)) { spy.log.last == "del open-one" }
      try panel.clickSegment(1)
      await panel.expectWait { btns(panel).count == 2 }
      #expect(try panel.allText().contains("Already sent"))
      try await panel.clickWait(btns(panel)[1]) { spy.log.last == "upd sent-one:-:true" }
      var readOnly = RevFix.context(comments: [open, sent], canComment: false)
      readOnly.commentLink = {
        URL(string: "https://example.com/c/session?file=notes.md&comment=" + $0)
      }
      let linked = commentsWin(readOnly, selected: sent.id)
      defer { linked.close() }
      await linked.expectWait { linked.segmentedPickers.first?.selectedSegment == 1 }
      try linked.click(try #require(btns(linked).last))
      #expect(
        SystemSideEffects.pasteboard.string(forType: .string)
          == readOnly.commentLink?(sent.id)?.absoluteString)
      let span = FileTextSpan(
        path: "a.txt", start: 0, end: 3, firstLine: 2, lastLine: 4, text: "one\ntwo")
      let failSpy = ReviewSpy()
      failSpy.failure = WSFail(.server, message: "Could not comment")
      let failWin = Win(
        CommentComposer(span: span, add: RevFix.context(spy: failSpy).add).makeView(), width: 420,
        height: 260)
      defer { failWin.close() }
      let (send, input) = (
        try failWin.button(id: "workspace.review.commentSend"),
        try #require(failWin.editableFields.first)
      )
      #expect(!send.isEnabled)
      try failWin.fill(0, "Why?")
      await failWin.settleTasks()
      try failWin.click(send)
      await failWin.settleTasks()
      #expect(try failWin.allText().contains("Could not comment"))
      #expect(input.stringValue == "Why?")
      let sheetSpy = ReviewSpy()
      let review = RevFix.context(spy: sheetSpy)
      let trigger = WorkspaceButton("Comment")
      trigger.invoke = { [weak trigger] in
        var ctx = NativeViewContext()
        ctx.presentationAnchor = trigger
        CommentComposer(span: span, add: review.add).present(in: ctx)
      }
      let sheetWin = Win(trigger as NSView, width: 420, height: 300)
      defer { sheetWin.close() }
      for (typed, submit) in [("Dismiss me", false), ("Keep me", true)] {
        try sheetWin.clickControl(at: 0)
        await sheetWin.expectWait { sheetWin.window.attachedSheet != nil }
        try sheetWin.fill(0, typed)
        await sheetWin.settleTasks()
        if submit {
          #expect(try sheetWin.pressShortcut("\r", keyCode: 36, modifiers: []))
        } else {
          try sheetWin.pressEscape()
        }
        await sheetWin.expectWait { sheetWin.window.attachedSheet == nil }
      }
      #expect(sheetSpy.log == ["add Keep me@a.txt:2-4"])
    }
  }
#endif
