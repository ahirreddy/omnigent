#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentWorkspaceUI
  import Testing

  @MainActor
  @Suite("Workspace browser, tree, and search views", .serialized)
  struct WorkspaceNavigationTests {
    private static func entry(
      _ path: String, _ kind: WorkspaceEntryKind = .file, _ size: UInt64? = nil
    )
      -> WorkspaceEntry
    { WorkspaceEntry(path: path, kind: kind, size: size) }
    private static let tree: [String: [WorkspaceEntry]] = [
      "": [entry("src", .directory), entry(".env", .file, 10), entry("readme.md", .file, 2_000)],
      "src": [entry("src/.hidden", .file, 1), entry("src/main.rs", .file, 40)], "empty": [],
    ]

    init() { ReviewFixtures.resetUI() }
    private func treeWin(_ model: FileTreeModel, _ src: ListedSource) -> OffscreenWindow<NSView> {
      let view = FileTreeView(model: model, source: src, actions: .none)
      return OffscreenWindow(view.makeView(), width: 320, height: 360)
    }
    private func docWin(_ model: WorkspaceBrowserModel) -> OffscreenWindow<NSView> {
      let view = WorkspaceDocumentView(model: model, actions: .none)
      return OffscreenWindow(view.makeView(), width: 760, height: 480)
    }
    private func searchWin(
      _ model: ContentSearchModel, onOpen: @escaping (ContentMatch) -> Void = { _ in }
    ) -> OffscreenWindow<NSView> {
      let view = ContentSearchPanel(
        model: model, source: SampleWorkspaceDataSource(), actions: .none, onOpen: onOpen)
      return OffscreenWindow(view.makeView(), width: 360, height: 480)
    }

    @Test func browserCompactFailuresDirtyCloseAndInvalidation() async throws {
      let compactModel = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
      let compact = OffscreenWindow(
        WorkspaceBrowserView(model: compactModel).makeView(), width: 390, height: 500)
      defer { compact.close() }
      await compact.settleTasks()
      await compactModel.open(.file(path: WorkspaceSamples.readmeFile.path, line: nil))
      await compact.settleTasks()
      #expect(compactModel.document != nil)
      try compact.click(try compact.button(id: "workspace.panel.back"))
      let back = await compact.wait {
        compactModel.document == nil && !compact.segmentedPickers.isEmpty
      }
      #expect(back)
      let path = WorkspaceSamples.mainFile.path
      let diffPath = WorkspaceSamples.mainDiff.path
      let failCases: [(WorkspaceDocument, String, WorkspaceFailure)] = [
        (.file(path: path, line: nil), path, .init(.notFound, message: "Gone")),
        (.diff(path: diffPath), diffPath, .init(.server, message: "Bad diff")),
      ]
      for (doc, failPath, err) in failCases {
        let src = SampleWorkspaceDataSource(failures: [failPath: err])
        let model = WorkspaceBrowserModel(source: src)
        await model.open(doc)
        let win = docWin(model)
        defer { win.close() }
        #expect(try win.shows(err.message))
        src.failures = [:]
        try win.click(try #require(win.controlFrames.last))
        #expect(await win.wait { model.file.value != nil || model.diff.value != nil })
      }
      for (answer, closes, staysDirty) in [
        (NSApplication.ModalResponse.alertFirstButtonReturn, true, false),
        (.alertSecondButtonReturn, true, false), (.alertThirdButtonReturn, false, true),
      ] {
        let model = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
        let doc = WorkspaceDocument.file(path: path, line: nil)
        await model.open(doc)
        let edit = try #require(model.editors[path])
        (edit.autosaveDelay, edit.text) = (nil, "edited\n")
        await model.close(doc)
        #expect(model.pendingClose == doc)
        SystemSideEffects.answer(alert: answer)
        let win = docWin(model)
        defer { win.close() }
        let closed = await win.wait { model.pendingClose == nil }
        #expect(closed && model.openDocuments.isEmpty == closes && edit.isDirty == staysDirty)
      }
      let src = SampleWorkspaceDataSource()
      let model = WorkspaceBrowserModel(source: src)
      await model.tree.loadRoot()
      await model.open(.file(path: path, line: nil))
      let before = src.requests.count
      await model.changedFilesInvalidated()
      let reqs = src.requests.dropFirst(before)
      let badComments = ListedSource()
      badComments.commentsFailure = WorkspaceFailure(.server, message: "No comments")
      let browser = WorkspaceBrowserModel(source: badComments)
      await browser.open(.file(path: path, line: nil))
      #expect(reqs.contains { $0.hasPrefix("list") } && reqs.contains { $0.contains("changes") })
      #expect(reqs.contains { $0.contains(path) } && browser.file.value?.path == path)
      #expect(browser.comments[path]?.failure?.message == "No comments")
    }

    @Test func fileTreeRetryToolbarChevronGlobsPaginationRaceAndOwner() async throws {
      let src = ListedSource(Self.tree)
      src.failure = WorkspaceFailure(.runnerOffline, message: "The agent is asleep")
      let model = FileTreeModel(source: src)
      await model.loadRoot()
      let win = treeWin(model, src)
      defer { win.close() }
      #expect(try win.allText().contains("Agent Is Asleep"))
      src.failure = nil
      try win.click(try #require(win.controlFrames.last))
      let loaded = await win.wait { model.rows.contains { $0.id == "readme.md" } }
      #expect(loaded && !model.rows.contains { $0.id == ".env" })
      try win.click(win.appKitButtons[1])
      #expect(model.showsHidden && model.rows.contains { $0.id == ".env" })
      src.requests = []
      try win.click(win.appKitButtons[2])
      #expect(await win.wait { src.requests == ["list "] })
      try win.choose("Size", in: try win.menu(ofPopUp: 0))
      #expect(model.sort == .size)
      let cell = win.allViews.compactMap { $0 as? MacFileTreeCell }.first { $0.row?.id == "src" }
      let chevron = try #require(cell?.disclosure)
      try win.click(chevron.convert(chevron.bounds, to: win.host))
      #expect(await win.wait { model.rows.contains { $0.id == "src/main.rs" } })
      src.matches = PathSearchResult(
        entries: [.init(path: "src/main.rs", kind: .file)], truncated: true)
      model.searchDelay = .milliseconds(10)
      try win.click(try #require(win.editableFields.first))
      try win.type("mai")
      #expect(await win.wait { src.pathSearches.last == ["mai", "", ""] })
      try win.click(try #require(win.appKitButtons.first))
      #expect(await win.wait { win.editableFields.count == 3 })
      for (idx, txt, exp) in [
        (1, "src/**", ["mai", "src/**", ""]), (2, "*.md", ["mai", "src/**", "*.md"]),
      ] {
        try win.click(win.editableFields[idx])
        try win.type(txt)
        #expect(await win.wait { src.pathSearches.last == exp })
      }
      #expect(model.rows.contains { $0.id == "src/main.rs" })
      let paged = ListedSource(Self.tree)
      paged.nextCursors[""] = "next"
      let pagedModel = FileTreeModel(source: paged)
      await pagedModel.loadRoot()
      paged.entries[""] = [.init(path: "zz.txt", kind: .file)]
      let pagedWin = treeWin(pagedModel, paged)
      defer { pagedWin.close() }
      try pagedWin.click(try #require(pagedWin.appKitButtons.last))
      #expect(await pagedWin.wait { pagedModel.rows.contains { $0.id == "zz.txt" } })
      let raceSrc = ListedSource(Self.tree)
      let raceModel = FileTreeModel(source: raceSrc)
      raceSrc.failure = WorkspaceFailure(.runnerOffline, message: "Connecting")
      var release: CheckedContinuation<Void, Never>?
      raceSrc.beforeDirectoryRead = { await withCheckedContinuation { release = $0 } }
      let stale = Task { await raceModel.loadRoot() }
      while release == nil { await Task.yield() }
      (raceSrc.beforeDirectoryRead, raceSrc.failure) = (nil, nil)
      await raceModel.retry(raceModel.root)
      release?.resume()
      await stale.value
      #expect(raceModel.hasLoadedRoot && raceModel.rootFailure == nil)
      let folder = WorkspaceEntry(path: "/work/repo", kind: .directory)
      let notes = WorkspaceEntry(path: "/work/repo/notes.md", kind: .file)
      let hostSrc = ListedSource(
        ["": [], "/": [], "/work": [folder], folder.path: [notes]], root: "/work/repo")
      let hostModel = FileTreeModel(source: hostSrc)
      await hostModel.loadRoot()
      #expect(hostModel.parentFolder == nil)
      hostSrc.canBrowseHost = true
      #expect(hostModel.parentFolder == "/work")
      let hostWin = treeWin(hostModel, hostSrc)
      defer { hostWin.close() }
      try hostWin.choose("Go to Parent Folder", in: try hostWin.menu(ofPopUp: 1))
      #expect(await hostWin.wait { hostModel.root == "/work" && hostModel.parentFolder == "/" })
      await hostModel.reveal("notes.md")
      var opened = ""
      await hostModel.activateSelection { opened = $0.path }
      hostSrc.canBrowseHost = false
      await hostModel.dismissHostFolders()
      #expect(opened == "notes.md" && hostModel.root.isEmpty)
    }

    @Test func contentSearchTogglesFiltersKeyboardAndMenus() async throws {
      let model = ContentSearchModel(source: SampleWorkspaceDataSource())
      let win = searchWin(model)
      defer { win.close() }
      for tag in ["case", "regex", "filters"] {
        try win.click(try win.button(id: "workspace.search." + tag))
      }
      #expect(model.query.caseSensitive && model.query.regex && model.showsFilters)
      await win.settleTasks()
      let fields = win.editableFields
      try #require(fields.count == 3)
      for (idx, val) in [(0, "needle"), (1, "src/**"), (2, "*.md")] {
        try win.click(fields[idx])
        try win.type(val)
        try win.pressReturn()
        #expect(await win.wait { model.searchedQuery != nil })
      }
      let matched = await win.wait {
        model.searchedQuery?.query == "needle" && model.searchedQuery?.include == ["src/**"]
          && model.searchedQuery?.exclude == ["*.md"] && model.query.hasFilters
      }
      #expect(matched)
      let searched = WorkspaceSamples.searchedModel()
      let firstFile = try #require(searched.state.value?.files.first)
      var opened: [ContentMatch] = []
      let navWin = searchWin(searched) { opened.append($0) }
      defer { navWin.close() }
      let tbl = try #require(navWin.allViews.compactMap { $0 as? NSTableView }.first)
      let scroll = try #require(tbl.enclosingScrollView)
      let box = scroll.convert(scroll.bounds, to: navWin.host)
      try navWin.click(CGPoint(x: box.midX, y: box.maxY - 10))
      func key(_ code: UInt16, _ chars: String) async throws {
        try navWin.press(keyCode: code, characters: chars)
        await navWin.settleTasks()
      }
      try await key(125, "\u{F701}")
      let first = try #require(searched.selection)
      try await key(125, "\u{F701}")
      #expect(searched.selection != first)
      try await key(126, "\u{F700}")
      try await key(36, "\r")
      #expect(searched.selection == first && opened.map(\.id) == [first])
      SystemSideEffects.reset()
      let copyRow = { (row: Int, title: String) throws -> String? in
        let rect = tbl.convert(tbl.rect(ofRow: row), to: navWin.host)
        let menu = try #require(try navWin.contextMenuUnder(CGPoint(x: rect.midX, y: rect.midY)))
        try navWin.choose(title, in: menu)
        return SystemSideEffects.pasteboard.string(forType: .string)
      }
      let absPath = try copyRow(0, "Copy Absolute Path")
      let relPath = try copyRow(1, "Copy Path")
      #expect(absPath == SampleWorkspaceDataSource().absoluteLocation(of: firstFile.path))
      #expect(relPath == firstFile.path)
    }
  }

  @MainActor
  @Suite("File viewer, editor, and comments views", .serialized)
  struct FileViewerAndEditorTests {
    init() { ReviewFixtures.resetUI() }
    private static func textFile(_ path: String = "poems/haiku.txt", _ txt: String = "old pond\n")
      -> WorkspaceFile
    {
      WorkspaceFile(
        path: path, byteCount: UInt64(txt.utf8.count),
        preview: .text(TextPreview(text: txt, lineCount: 1)))
    }
    private func viewer(
      _ file: WorkspaceFile = Self.textFile(), line: UInt64? = nil, editor: FileEditor? = nil,
      review: FileReviewContext? = nil, ctx: NativeViewContext = .init(), width: CGFloat = 700,
      height: CGFloat = 400
    ) -> OffscreenWindow<NSView> {
      var act = WorkspaceActions()
      act.canEdit = true
      let view = FileViewerView(
        file: file, line: line, source: SampleWorkspaceDataSource(), actions: act, editor: editor,
        review: review)
      return OffscreenWindow(view.makeView(in: ctx), width: width, height: height)
    }
    private func editorShown(_ win: OffscreenWindow<NSView>) -> NSTextView? {
      win.allViews.compactMap { $0 as? NSTextView }.first {
        $0.accessibilityIdentifier() == "workspace.editor"
      }
    }
    private func commentsWin(_ review: FileReviewContext, selected: String? = nil)
      -> OffscreenWindow<NSView>
    {
      var sel = selected
      return OffscreenWindow(
        FileCommentsPanel(
          review: review, selectedID: NativeValue(get: { sel }, set: { sel = $0 }), close: {}
        ).makeView(), width: 340, height: 520)
    }

    @Test func viewerModesCommentsMarkdownRoutingFindAndOffsets() async throws {
      let modePref = { UserDefaults.standard.string(forKey: "workspace.fileViewMode") }
      let win = viewer(
        editor: ReviewFixtures.editor(),
        review: ReviewFixtures.context(comments: [ReviewFixtures.comment("one")]), width: 900)
      defer { win.close() }
      let picker = try #require(win.segmentedPickers.first)
      #expect(picker.segmentCount == 2 && editorShown(win) == nil)
      try win.clickSegment(1, of: picker)
      #expect(editorShown(win)?.string == "old pond\n" && modePref() == "edit")
      try win.clickSegment(0, of: try #require(win.segmentedPickers.first))
      #expect(editorShown(win) == nil && modePref() == "source")
      let before = win.appKitButtons.count
      try win.click(try #require(win.appKitButtons.first))
      let shown = try win.allText()
      try win.click(try win.button(id: "workspace.comments.close"))
      #expect(shown.contains("Check this") && win.appKitButtons.count == before)
      #expect(!UserDefaults.standard.bool(forKey: FileViewerView.showsCommentsKey))
      UserDefaults.standard.set("preview", forKey: "workspace.fileViewMode")
      let cited = viewer(
        Self.textFile("doc.md", "# Title\n\nCited"), line: 3,
        editor: ReviewFixtures.editor(path: "doc.md", text: "# Title\n\nCited"))
      defer { cited.close() }
      let citedSeg = try #require(cited.segmentedPickers.first).selectedSegment
      #expect(citedSeg == 1 && modePref() == "preview")
      let bigText = String(repeating: "🐚", count: WorkspaceMarkdownFileRouting.richLimit / 4 + 1)
      var file = Self.textFile("large.md", bigText)
      let bigEd = ReviewFixtures.editor(path: file.path, text: bigText)
      let route = WorkspaceMarkdownFileRouting(file: file, editor: bigEd)
      #expect(route.modes == [.preview, .edit])
      #expect(route.mode(preference: .edit, visit: nil) == .preview)
      #expect(route.mode(preference: .source, visit: nil) == .edit)
      file.byteCount = UInt64(WorkspaceMarkdownFileRouting.previewLimit) + 1
      #expect(WorkspaceMarkdownFileRouting(file: file, editor: nil).modes == [.source])
      file.preview = .text(TextPreview(text: "# First", lineCount: 1, serverTruncated: true))
      #expect(WorkspaceMarkdownFileRouting(file: file, editor: bigEd).modes == [.source])
      var ctx = NativeViewContext()
      ctx.workspaceMarkdownRenderer = WorkspaceMarkdownRenderer(id: "test") { text, _ in
        WorkspaceLabel(text)
      }
      let findText = "🐚Beta BETa\n\n~~~mermaid\nbeTa\n~~~"
      let findEd = ReviewFixtures.editor(path: "notes/plan.md", text: findText)
      let findWin = viewer(
        Self.textFile("notes/plan.md", findText), editor: findEd, ctx: ctx, width: 680, height: 480)
      defer { findWin.close() }
      let mdPicker = try #require(findWin.segmentedPickers.first)
      try findWin.clickSegment(2, of: mdPicker)
      #expect(try findWin.pressShortcut("f", keyCode: 3))
      try findWin.type("beta")
      #expect(try findWin.shows("1 of 3"))
      try findWin.pressReturn(modifiers: .shift)
      #expect(try findWin.shows("3 of 3"))
      try findWin.pressReturn()
      let wrapped = try findWin.shows("1 of 3")
      #expect(wrapped && !findEd.isDirty)
      findEd.serverChanged("betaX updated")
      #expect(await findWin.wait { (try? findWin.shows("1 of 1")) == true })
      try findWin.pressEscape()
      #expect(try !findWin.shows("1 of 1"))
      findEd.text = "dirty edit"
      for (answer, seg, dirty) in [
        (NSApplication.ModalResponse.alertThirdButtonReturn, 2, true),
        (.alertSecondButtonReturn, 0, false),
      ] {
        SystemSideEffects.answer(alert: answer)
        try findWin.clickSegment(0, of: mdPicker)
        await findWin.settleTasks()
        #expect(mdPicker.selectedSegment == seg && findEd.isDirty == dirty)
      }
      #expect(findEd.text == "betaX updated")
      let preview = TextPreview(text: "🧩a\r\n\nlet café = 1\r\n", lineCount: 3)
      let lines = SourceLines(CodeTextView(preview: preview, markedLine: nil).lines)
      #expect(lines.offsets == [0, 5, 6] && lines.range(of: 0) == NSRange(location: 0, length: 3))
      #expect(lines.index(at: 4) == 0 && lines.index(at: 5) == 1 && lines.index(at: 6) == 2)
      let mark = SourceCommentMark(id: "p", columns: 0..<1)
      #expect(lines.range(for: mark, on: 0) == NSRange(location: 0, length: 2))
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
      let edView = FileEditorView(
        editor: editor, language: .swift, isMarkdown: true,
        review: ReviewFixtures.context(spy: spy), comment: { commented.append($0) })
      let win = OffscreenWindow(edView.makeView(), width: 760, height: 360)
      defer { win.close() }
      let plain = win.appKitButtons.count
      let txt = try #require(win.allViews.compactMap { $0 as? NSTextView }.first)
      let saveBtns = {
        win.appKitButtons.filter {
          ["workspace.editor.revert", "workspace.editor.save"].contains(
            $0.accessibilityIdentifier())
        }
      }
      txt.setSelectedRange(NSRange(location: 4, length: 5))
      #expect(await win.wait { win.appKitButtons.count == plain + 3 })
      for btn in win.appKitButtons.suffix(3) { try win.click(btn) }
      #expect(commented.map(\.linesTitle) == ["lines 2-3"])
      #expect(spy.log == ["attach poems/haiku.txt:2-3", "ask two\nt"])
      txt.setSelectedRange(NSRange(location: 4, length: 0))
      #expect(await win.wait { win.appKitButtons.count == plain })
      let box = txt.convert(txt.bounds, to: win.host)
      try win.click(CGPoint(x: box.minX + 8, y: box.minY + 16))
      try win.pressShortcut("s", keyCode: 1)
      await win.settleTasks()
      #expect(writes.isEmpty)
      txt.setSelectedRange(NSRange(location: 0, length: 3))
      for (key, code, prefix) in [
        ("b", UInt16(11), "**one**\n"), ("b", 11, "one\n"), ("i", 34, "*one*\n"),
      ] {
        #expect(try win.pressShortcut(key, keyCode: code))
        #expect(await win.wait { editor.text.hasPrefix(prefix) })
      }
      #expect(try win.pressShortcut("s", keyCode: 1))
      #expect(await win.wait { writes == ["*one*\ntwo\nthree\n"] && !editor.isDirty })
      txt.setSelectedRange(NSRange(location: 0, length: 0))
      try win.type("x")
      #expect(await win.wait { editor.text.hasPrefix("x*one*\n") })
      let undid = win.sendMenuCommand(Selector(("undo:")))
      let undidOk = await win.wait { editor.text.hasPrefix("*one*\n") }
      let redid = win.sendMenuCommand(Selector(("redo:")))
      let redidOk = await win.wait { editor.text.hasPrefix("x*one*\n") }
      #expect(undid && undidOk && redid && redidOk)
      try win.click(saveBtns()[1])
      #expect(await win.wait { editor.status == .saved && !editor.isDirty })
      txt.insertText("!", replacementRange: NSRange(location: 0, length: 0))
      #expect(await win.wait { editor.isDirty && saveBtns().allSatisfy(\.isEnabled) })
      try win.click(saveBtns()[0])
      #expect(await win.wait { txt.string == "x*one*\ntwo\nthree\n" && !editor.isDirty })
      for (mine, theirs, btnID, exp) in [
        ("mine\n", "theirs\n", "workspace.editor.loadLatest", "theirs\n"),
        ("overwrite\n", "other\n", "workspace.editor.keepMine", "overwrite\n"),
      ] {
        editor.text = mine
        editor.serverChanged(theirs)
        await win.settleTasks()
        #expect(!saveBtns()[1].isEnabled)
        try win.click(try win.button(id: btnID))
        #expect(await win.wait { editor.conflict == nil && !editor.isDirty && editor.text == exp })
      }
      let src = "# Status 🐚\n\n```mermaid\nflowchart LR\nA --> B\n```\n\nMore.\n"
      var diagWrites: [String] = []
      let diagEd = FileEditor(path: "diagram.md", text: src, lineEnding: .lf) { content, _ in
        diagWrites.append(content)
        return .saved
      }
      diagEd.autosaveDelay = nil
      let doc = MarkdownEditingDocument(src)
      let block = try #require(doc.blocks.first { $0.isDiagram })
      var sel: NSRange?
      let coord = CodeEditorTextView.Coordinator(
        editor: diagEd, language: .markdown, scheme: .light, onSelection: { sel = $0 },
        markdownDocument: doc, markdownBlock: block)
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
      let open = ReviewFixtures.comment("open-one")
      let sent = ReviewFixtures.comment(
        "sent-one", body: "Already sent", isOpen: false, canModify: false)
      let btns = { (win: OffscreenWindow<NSView>) in
        win.appKitButtons.filter { $0.accessibilityIdentifier() != "workspace.comments.addressAll" }
      }
      let spy = ReviewSpy()
      let panel = commentsWin(ReviewFixtures.context(comments: [open, sent], spy: spy))
      defer { panel.close() }
      let openText = try panel.allText()
      #expect(openText.contains("Check this") && !openText.contains("Already sent"))
      try panel.click(try panel.button(id: "workspace.comments.addressAll"))
      #expect(await panel.wait { spy.log == ["sendAll"] })
      try #require(btns(panel).count == 4)
      try panel.click(btns(panel)[1])
      await panel.settleTasks()
      try panel.click(try #require(panel.editableFields.first))
      try panel.type(" please  ")
      await panel.settleTasks()
      try panel.click(try #require(btns(panel).first { $0.title == "Save" }))
      let saved = await panel.wait { spy.log.count == 2 && btns(panel).count == 4 }
      #expect(saved && spy.log.last?.contains("please") == true)
      try panel.click(btns(panel)[2])
      #expect(await panel.wait { spy.log.last == "upd open-one:-:false" })
      try panel.click(try #require(btns(panel).last))
      #expect(await panel.wait { spy.log.last == "del open-one" })
      try panel.clickSegment(1, of: try #require(panel.segmentedPickers.first))
      #expect(await panel.wait { btns(panel).count == 2 })
      #expect(try panel.allText().contains("Already sent"))
      try panel.click(btns(panel)[1])
      #expect(await panel.wait { spy.log.last == "upd sent-one:-:true" })
      var readOnly = ReviewFixtures.context(comments: [open, sent], canComment: false)
      readOnly.commentLink = {
        URL(string: "https://example.com/c/session?file=notes.md&comment=" + $0)
      }
      let linked = commentsWin(readOnly, selected: sent.id)
      defer { linked.close() }
      #expect(await linked.wait { linked.segmentedPickers.first?.selectedSegment == 1 })
      try linked.click(try #require(btns(linked).last))
      let clip = SystemSideEffects.pasteboard.string(forType: .string)
      #expect(clip == readOnly.commentLink?(sent.id)?.absoluteString)
      let span = FileTextSpan(
        path: "a.txt", start: 0, end: 3, firstLine: 2, lastLine: 4, text: "one\ntwo")
      let failSpy = ReviewSpy()
      failSpy.failure = WorkspaceFailure(.server, message: "Could not comment")
      let comp = CommentComposer(span: span, add: ReviewFixtures.context(spy: failSpy).add)
      let failWin = OffscreenWindow(comp.makeView(), width: 420, height: 260)
      defer { failWin.close() }
      let send = try failWin.button(id: "workspace.review.commentSend")
      let input = try #require(failWin.editableFields.first)
      #expect(!send.isEnabled)
      try failWin.click(input)
      try failWin.type("Why?")
      await failWin.settleTasks()
      try failWin.click(send)
      await failWin.settleTasks()
      let failText = try failWin.allText()
      #expect(failText.contains("Could not comment") && input.stringValue == "Why?")
      let sheetSpy = ReviewSpy()
      let review = ReviewFixtures.context(spy: sheetSpy)
      let trigger = WorkspaceButton("Comment")
      trigger.invoke = { [weak trigger] in
        var ctx = NativeViewContext()
        ctx.presentationAnchor = trigger
        CommentComposer(span: span, add: review.add).present(in: ctx)
      }
      let sheetWin = OffscreenWindow(trigger as NSView, width: 420, height: 300)
      defer { sheetWin.close() }
      for (typed, submit) in [("Dismiss me", false), ("Keep me", true)] {
        try sheetWin.clickControl(at: 0)
        #expect(await sheetWin.wait { sheetWin.window.attachedSheet != nil })
        try sheetWin.click(try #require(sheetWin.editableFields.first))
        try sheetWin.type(typed)
        await sheetWin.settleTasks()
        if submit {
          #expect(try sheetWin.pressShortcut("\r", keyCode: 36, modifiers: []))
        } else {
          try sheetWin.pressEscape()
        }
        #expect(await sheetWin.wait { sheetWin.window.attachedSheet == nil })
      }
      #expect(sheetSpy.log == ["add Keep me@a.txt:2-4"])
    }
  }
#endif
