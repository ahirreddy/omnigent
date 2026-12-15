#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentBrowser

  /// Remembers what a library view asked to open.
  @MainActor
  private final class OpenRecorder {
    var opened: [(url: URL, newTab: Bool)] = []
    func open(_ url: URL, newTab: Bool) { opened.append((url, newTab)) }
  }

  extension OffscreenWindow {
    /// The middle of each table row, top to bottom.
    var rowPoints: [CGPoint] {
      allViews.compactMap { $0 as? NSTableRowView }
        .map { $0.convert($0.bounds, to: host) }
        .sorted { $0.minY < $1.minY }
        .map { CGPoint(x: $0.midX, y: $0.midY) }
    }
  }

  @MainActor
  @Suite("History view, off screen", .serialized)
  struct HistoryViewTests {
    private func fixture() throws -> (BrowserHistoryStore, OpenRecorder) {
      SystemSideEffects.install()
      let store = BrowserHistoryStore(fileURL: nil)
      store.recordVisit(url: try testURL("https://a.example/"), title: "Alpha")
      store.recordVisit(url: try testURL("https://b.example/"), title: "")
      return (store, OpenRecorder())
    }

    @Test("visits are listed, and the search narrows them or says there are none")
    func listingAndSearch() async throws {
      let (store, recorder) = try fixture()
      let screen = OffscreenWindow(
        controller: BrowserHistoryController(store: store, open: recorder.open), width: 640,
        height: 480)
      defer { screen.close() }
      await screen.catchUp()
      // A header and the day's two visits, one named and one by its address.
      #expect(screen.rowPoints.count == 3)
      #expect(try screen.shows("Alpha"))
      #expect(try screen.shows("b.example"))
      #expect(try !screen.shows("No History"))

      try screen.focusField()
      try screen.type("zzz")
      await screen.catchUp()
      #expect(try screen.shows("No Matches"))
      #expect(try !screen.shows("Alpha"))

      store.remove(visitIDs: Set(store.visits.map(\.id)))
      screen.selectFieldText()
      try screen.press(keyCode: 51, characters: "\u{7f}")
      await screen.catchUp()
      #expect(try screen.shows("No History"))
    }

    @Test("a visit's menu opens it here or in a new tab, and removes it")
    func contextMenu() async throws {
      let (store, recorder) = try fixture()
      let screen = OffscreenWindow(
        controller: BrowserHistoryController(store: store, open: recorder.open), width: 640,
        height: 480)
      defer { screen.close() }
      await screen.catchUp()
      // A section header comes first, so the visits are the last rows.
      let point = try #require(screen.rowPoints.last)
      let menu = try #require(try screen.contextMenu(at: point))

      try screen.choose("Open", in: menu)
      #expect(recorder.opened.last?.newTab == false)
      try screen.choose("Open in New Tab", in: menu)
      #expect(recorder.opened.last?.newTab == true)
      #expect(recorder.opened.count == 2)

      let before = store.visits.count
      try screen.choose("Remove from History", in: menu)
      await screen.catchUp()
      #expect(store.visits.count == before - 1)
    }

    @Test("A new visit keeps the selected page and a previously opened row menu targets that page")
    func historySelectionSurvivesInsertion() async throws {
      let (store, recorder) = try fixture()
      let screen = OffscreenWindow(
        controller: BrowserHistoryController(store: store, open: recorder.open), width: 640,
        height: 480)
      defer { screen.close() }
      await screen.catchUp()
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      table.selectRowIndexes(IndexSet(integer: table.numberOfRows - 1), byExtendingSelection: false)
      await screen.catchUp()
      let page = try #require(store.visits.last)
      let point = try #require(screen.rowPoints.last)
      let menu = try #require(try screen.contextMenu(at: point))

      store.recordVisit(url: try testURL("https://other.example/"), title: "Another page")
      await screen.catchUp()
      #expect(table.selectedRow == table.numberOfRows - 1)
      try screen.choose("Open in New Tab", in: menu)
      #expect(recorder.opened.last?.url == page.url && recorder.opened.last?.newTab == true)
      try screen.choose("Remove from History", in: menu)
      await screen.catchUp()
      #expect(!store.visits.contains { $0.id == page.id })
      #expect(store.visits.count == 2)
    }

    @Test("Searching keeps focus and excludes hidden visits from Remove Selected")
    func searchRetainsControlsAndProtectsHiddenVisits() async throws {
      let (store, recorder) = try fixture()
      let screen = OffscreenWindow(
        controller: BrowserHistoryController(store: store, open: recorder.open), width: 640,
        height: 480)
      defer { screen.close() }
      await screen.catchUp()
      let search = try #require(screen.fields.first as? NSSearchField)
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let remove = try #require(screen.buttons.first { $0.title == "Remove Selected" })
      table.selectRowIndexes(IndexSet(integer: table.numberOfRows - 1), byExtendingSelection: false)
      try screen.click(search)
      try screen.type("later")
      await screen.catchUp()
      #expect(try screen.shows("No Matches"))
      #expect(!remove.isEnabled)
      #expect(store.visits.count == 2)

      store.recordVisit(url: try testURL("https://later.example/"), title: "Later page")
      await screen.catchUp()
      #expect(try screen.shows("Later page"))
      #expect(screen.allViews.contains { $0 === table })
      let editor = try #require(search.currentEditor())
      #expect(screen.window.firstResponder === editor)
      #expect(search.stringValue == "later")
      #expect(!remove.isEnabled)
    }

    @Test("Remove Selected removes the selected visit and then has nothing left to remove")
    func removeSelected() async throws {
      let (store, recorder) = try fixture()
      let screen = OffscreenWindow(
        controller: BrowserHistoryController(store: store, open: recorder.open), width: 640,
        height: 480)
      defer { screen.close() }
      await screen.catchUp()
      let remove = try #require(screen.buttons.first { $0.title == "Remove Selected" })
      #expect(!remove.isEnabled)
      #expect(!screen.buttons.contains { $0.title == "Clear Browsing Data…" })

      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      table.selectRowIndexes(IndexSet(integer: table.numberOfRows - 1), byExtendingSelection: false)
      await screen.catchUp()
      #expect(remove.isEnabled)

      try screen.click(remove)
      await screen.catchUp()
      #expect(store.visits.count == 1)
      #expect(!remove.isEnabled)
    }

    @Test("Clear Browsing Data shows only where the caller offers it, and calls back")
    func clearData() async throws {
      let (store, recorder) = try fixture()
      var cleared = 0
      let screen = OffscreenWindow(
        controller: BrowserHistoryController(store: store, open: recorder.open) { cleared += 1 },
        width: 640,
        height: 480)
      defer { screen.close() }
      await screen.catchUp()
      let clear = try #require(screen.buttons.first { $0.title == "Clear Browsing Data…" })
      #expect(!clear.visibleRect.isEmpty)
      try screen.click(clear)
      #expect(cleared == 1)
    }
  }

  @MainActor
  @Suite("Bookmarks, off screen", .serialized)
  struct BookmarksViewTests {
    private func store() throws -> BrowserBookmarkStore {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let store = BrowserBookmarkStore(fileURL: nil)
      try store.add(url: try testURL("https://a.example/"), title: "Alpha")
      let folder = try store.addFolder(title: "Reading")
      try store.add(url: try testURL("https://b.example/"), title: "Beta", to: folder.id)
      let nested = try store.addFolder(title: "Nested", to: folder.id)
      try store.add(url: try testURL("https://c.example/"), title: "Gamma", to: nested.id)
      return store
    }

    @Test("the bar's bookmark opens here; its menu opens a new tab or deletes it")
    func barBookmark() async throws {
      let store = try store()
      let recorder = OpenRecorder()
      var reported: [BrowserError] = []
      let screen = OffscreenWindow(
        BrowserBookmarksBar(store: store, open: recorder.open) { reported.append($0) }, width: 500,
        height: 40)
      defer { screen.close() }
      await screen.catchUp()
      #expect(try screen.shows("Alpha"))

      let alpha = try #require(screen.controlFrames.first)
      let point = CGPoint(x: alpha.midX, y: alpha.midY)
      try screen.click(point)
      #expect(recorder.opened.last?.url.host() == "a.example")
      #expect(recorder.opened.last?.newTab == false)

      let menu = try #require(try screen.contextMenu(at: point))
      try screen.choose("Open in New Tab", in: menu)
      #expect(recorder.opened.last?.newTab == true)
      try screen.choose("Delete", in: menu)
      await screen.catchUp()
      #expect(store.bar.children?.contains { $0.title == "Alpha" } == false)
      #expect(reported.isEmpty)

      // The menu of a bookmark deleted meanwhile reports that instead of crashing.
      try screen.choose("Delete", in: menu)
      #expect(reported.count == 1)
    }

    @Test("a folder on the bar is a menu that opens what is inside, at any depth")
    func barFolder() async throws {
      let store = try store()
      let recorder = OpenRecorder()
      let screen = OffscreenWindow(
        BrowserBookmarksBar(store: store, open: recorder.open) { _ in }, width: 500, height: 40)
      defer { screen.close() }
      await screen.catchUp()
      let menu = try screen.popupMenu()
      try screen.choose("Beta", in: menu)
      #expect(recorder.opened.last?.url.host() == "b.example")
      try screen.choose("Gamma", in: menu)
      #expect(recorder.opened.last?.url.host() == "c.example")
    }

    @Test("the manager lists both roots, and a row's menu opens, renames and deletes")
    func managerRowMenu() async throws {
      let store = try store()
      let recorder = OpenRecorder()
      let screen = OffscreenWindow(
        BrowserBookmarksManagerView(store: store, open: recorder.open), width: 600, height: 480)
      defer { screen.close() }
      await screen.catchUp()
      #expect(try screen.shows("Bookmarks"))
      #expect(try screen.shows("Alpha"))
      #expect(try screen.shows("a.example"))

      let row = try #require(screen.rowPoints.dropFirst().first)
      let menu = try #require(try screen.contextMenu(at: row))
      try screen.choose("Open", in: menu)
      #expect(recorder.opened.last?.newTab == false)
      try screen.choose("Open in New Tab", in: menu)
      #expect(recorder.opened.last?.newTab == true)

      try screen.choose("Delete", in: menu)
      await screen.catchUp()
      #expect(store.bar.children?.contains { $0.title == "Alpha" } == false)

      // Deleting it again shows the store's refusal in the sheet.
      try screen.choose("Delete", in: menu)
      await screen.catchUp()
      #expect(try screen.shows("No bookmark has that ID."))
    }

    @Test("Import reads the chosen file; Cancel in the panel changes nothing")
    func importPanel() async throws {
      let store = try store()
      let before = store.allBookmarks.count
      let screen = OffscreenWindow(
        BrowserBookmarksManagerView(store: store, open: { _, _ in }), width: 600, height: 480)
      defer { screen.close() }
      await screen.catchUp()
      let importButton = try #require(screen.controlFrames.first)
      try screen.click(CGPoint(x: importButton.midX, y: importButton.midY))
      await screen.catchUp()
      #expect(SystemSideEffects.record.panelCount == 1)
      #expect(store.allBookmarks.count == before)
    }

    @Test("a chosen file is imported and counted; one that can't be read or parsed says why")
    func importChosenFile() async throws {
      let store = try store()
      let before = store.allBookmarks.count
      let screen = OffscreenWindow(
        BrowserBookmarksManagerView(store: store, open: { _, _ in }), width: 600, height: 480)
      defer {
        screen.close()
        SystemSideEffects.reset()
      }
      await screen.catchUp()
      let folder = try temporaryDirectory()

      func importFile(_ file: URL) async throws {
        SystemSideEffects.answer(panel: .OK, panelURL: file)
        let importButton = try #require(screen.controlFrames.first)
        try screen.click(CGPoint(x: importButton.midX, y: importButton.midY))
        await screen.catchUp()
      }

      let exported = folder.appending(path: "bookmarks.html")
      try Data(#"<DL><DT><A HREF="https://chosen.example/">Chosen</A></DL>"#.utf8).write(
        to: exported)
      try await importFile(exported)
      #expect(store.allBookmarks.count == before + 1)
      #expect(try screen.shows("Imported 1 bookmark."))

      try await importFile(folder.appending(path: "gone.html"))
      #expect(store.allBookmarks.count == before + 1)
      #expect(try screen.shows("Could not read gone.html"))

      let binary = folder.appending(path: "binary.html")
      try Data([0xFF, 0xFE, 0xC0]).write(to: binary)
      try await importFile(binary)
      #expect(store.allBookmarks.count == before + 1)
      #expect(try screen.shows("no <DL> list"))
    }
  }
#endif
