import Foundation
import OmnigentCoreFFI

@testable import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing
#endif

typealias WorkspaceFile = OmnigentWorkspaceUI.WorkspaceFile
typealias FileCommentLine = OmnigentWorkspaceUI.FileCommentLine
typealias SampleSrc = SampleWorkspaceDataSource
typealias Samples = WorkspaceSamples
typealias WSFail = WorkspaceFailure
typealias Browser = WorkspaceBrowserModel
typealias MDTable = MarkdownTableSource
typealias MDDoc = MarkdownEditingDocument

extension FileTreeModel { func has(_ id: String) -> Bool { rows.contains { $0.id == id } } }

// swiftlint:disable async_without_await
final class ListedSource: WorkspaceDataSource {
  typealias Fail = WSFail
  private let sample = SampleSrc()
  var entries: [String: [WorkspaceEntry]]
  var nextCursors: [String: String] = [:]
  var canBrowseHost = false
  var absoluteRoot: String?
  var requests: [String] = []
  var pathSearches: [[String]] = []
  var failure: Fail?
  var commentsFailure: Fail?
  var beforeDirectoryRead: (() async -> Void)?
  var searchedFolders: [String] = []
  var matches = PathSearchResult(entries: [])
  var features = WorkspaceComparisonFeatures()
  var comparisonFailure: Fail?
  var comparedPaths: [String] = []
  var branches: [WorkspaceRevision] = []
  var commits: [WorkspaceRevision] = []
  var choice: WorkspaceComparisonChoice?
  var comparisonPreferenceKey: String?
  var changesFail = false
  var changesReads = 0
  var changesList = Samples.changes
  init(_ entries: [String: [WorkspaceEntry]] = [:], root: String? = nil, fail: Bool = false) {
    (self.entries, absoluteRoot, changesFail) = (entries, root, fail)
  }
  func listDirectory(_ path: String, after cur: String?) async throws(Fail) -> DirectoryPage {
    requests.append("list \(path)")
    let err = failure
    await beforeDirectoryRead?()
    if let err { throw err }
    return .init(
      directory: path, entries: entries[path] ?? [],
      nextCursor: cur == nil ? nextCursors[path] : nil
    )
  }
  func readFile(_ path: String) async throws(Fail) -> WorkspaceFile {
    try await sample.readFile(path)
  }
  func searchPaths(_ qry: String, under dir: String, include: String, exclude: String)
    async throws(Fail) -> PathSearchResult
  {
    requests.append("search \(qry)")
    pathSearches.append([qry, include, exclude])
    searchedFolders.append(dir)
    if let failure { throw failure }
    return matches
  }
  func searchContent(_ qry: ContentSearchQuery) async throws(Fail) -> ContentSearchResult {
    try await sample.searchContent(qry)
  }
  func comparisonCapabilities() async throws(Fail) -> WorkspaceComparisonFeatures { features }
  func revisionSuggestions(commits: Bool) async throws(Fail) -> [WorkspaceRevision] {
    commits ? self.commits : branches
  }
  func comparison(_ pick: WorkspaceComparisonChoice) async throws(Fail) -> WorkspaceComparisonResult
  {
    if let comparisonFailure { throw comparisonFailure }
    choice = pick
    return .init(files: changesList, title: "main → topic", workingCopy: false) { path in
      self.comparedPaths.append(path)
      return Samples.mainDiff
    }
  }
  func changes() async throws(Fail) -> ChangesList {
    changesReads += 1
    if changesFail { throw Fail(.server, message: "The server broke") }
    return changesList
  }
  func diff(_ path: String) async throws(Fail) -> FileDiff { try await sample.diff(path) }
  func absoluteLocation(of path: String) -> String? {
    absoluteRoot.map { path.isEmpty ? $0 : "\($0)/\(path)" }
  }
  func save(_ path: String, text: String, base: String?) async throws(Fail) -> FileSaveResult {
    .saved
  }
  func comments(on path: String, text: String) async throws(Fail) -> [FileCommentLine] {
    if let commentsFailure { throw commentsFailure }
    return []
  }
  func addComment(_ body: String, on span: FileTextSpan) async throws(Fail) {}
  // swiftlint:disable:next discouraged_optional_boolean
  func updateComment(_ id: String, body: String?, open: Bool?) async throws(Fail) {}
  func deleteComment(_ id: String) async throws(Fail) {}
  func sendCommentsToAgent(_ ids: [String]) async throws(Fail) {}
}
// swiftlint:enable async_without_await

#if os(macOS)
  typealias Win = OffscreenWindow<NSView>
  typealias RevFix = ReviewFixtures
  final class ReviewSpy {
    var log: [String] = []
    var failure: WSFail?
  }
  enum ReviewFixtures {
    static func resetUI() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      for key in ["workspace.fileViewMode", "workspace.showsComments"] {
        UserDefaults.standard.removeObject(forKey: key)
      }
    }
    static func textFile(_ path: String = "poems/haiku.txt", _ txt: String = "old pond\n")
      -> WorkspaceFile
    {
      .init(
        path: path, byteCount: UInt64(txt.utf8.count),
        preview: .text(.init(text: txt, lineCount: 1)))
    }
    static func editor(
      path: String = "poems/haiku.txt", text: String = "old pond\n", ending: LineEnding = .lf
    ) -> FileEditor {
      let edit = FileEditor(path: path, text: text, lineEnding: ending) { _, _ in
        await Task.yield()
        return .saved
      }
      edit.autosaveDelay = nil
      return edit
    }
    static func comment(
      _ id: String, body: String = "Check this", anchor: String? = "old pond", isOpen: Bool = true,
      canModify: Bool = true
    ) -> FileCommentLine {
      .init(
        id: id, line: 1, body: body, anchor: anchor, author: "ada",
        createdAt: Date(timeIntervalSince1970: 1_793_502_799), isOpen: isOpen, canModify: canModify)
    }
    static func context(
      comments: [FileCommentLine] = [], canComment: Bool = true, spy: ReviewSpy = ReviewSpy()
    ) -> FileReviewContext {
      func rec(_ entry: String) throws(WSFail) {
        if let failure = spy.failure { throw failure }
        spy.log.append(entry)
      }
      var ctx = FileReviewContext(
        comments: comments, canComment: canComment,
        add: { body, span throws(WSFail) in try rec("add \(body)@\(span.reference)") },
        reveal: { _ in }, attach: { spy.log.append("attach \($0.reference)") },
        ask: { spy.log.append("ask \($0.text)") })
      ctx.update = { cmt, body, open throws(WSFail) in
        try rec("upd \(cmt.id):\(body ?? "-"):\(open.map(String.init) ?? "-")")
      }
      ctx.delete = { cmt throws(WSFail) in try rec("del \(cmt.id)") }
      ctx.sendAll = { () throws(WSFail) in try rec("sendAll") }
      return ctx
    }
  }
  extension OffscreenWindow {
    var appKitButtons: [NSButton] {
      allViews.compactMap { $0 as? NSButton }.filter {
        !($0 is NSPopUpButton) && !$0.isHiddenOrHasHiddenAncestor
      }.sorted {
        let (lhs, rhs) = ($0.convert($0.bounds, to: host), $1.convert($1.bounds, to: host))
        return abs(lhs.midY - rhs.midY) < 8 ? lhs.minX < rhs.minX : lhs.midY < rhs.midY
      }
    }
    var editableFields: [NSTextField] {
      allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable).sorted {
        $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY
      }
    }
    var segmentedPickers: [NSSegmentedControl] { allViews.compactMap { $0 as? NSSegmentedControl } }
    var popUps: [NSPopUpButton] { allViews.compactMap { $0 as? NSPopUpButton } }
    func view<T: NSView>(_: T.Type, id: String? = nil) throws -> T {
      try #require(
        allViews.compactMap { $0 as? T }.first { id == nil || $0.accessibilityIdentifier() == id })
    }
    func button(id: String) throws -> NSButton {
      try #require(appKitButtons.first { $0.accessibilityIdentifier() == id })
    }
    func clickID(_ id: String) throws { try click(try button(id: id)) }
    func allText() throws -> String { try shownText().joined(separator: "\n") }
    func wait(_ ready: () -> Bool) async -> Bool { await waitUntil(timeout: .seconds(5), ready) }
    func expectWait(_ ready: () -> Bool, loc: SourceLocation = #_sourceLocation) async {
      #expect(await wait(ready), sourceLocation: loc)
    }
    func click(_ rect: CGRect) throws { try click(CGPoint(x: rect.midX, y: rect.midY)) }
    func tap(_ rect: CGRect) async throws {
      try click(rect)
      await settleTasks()
    }
    func tapKey(_ code: UInt16, _ chars: String) async throws {
      try press(keyCode: code, characters: chars)
      await settleTasks()
    }
    func fill(_ idx: Int = 0, _ text: String, enter: Bool = false) throws {
      try click(try #require(editableFields.dropFirst(idx).first))
      try type(text)
      if enter { try pressReturn() }
    }
    func pick(_ title: String, popUp: Int = 0) throws {
      try choose(title, in: try menu(ofPopUp: popUp))
    }
    func clickWait(_ item: NSView, loc: SourceLocation = #_sourceLocation, _ ready: () -> Bool)
      async throws
    {
      try click(item)
      await expectWait(ready, loc: loc)
    }
    func pressReturn(modifiers: NSEvent.ModifierFlags = []) throws {
      try press(keyCode: 36, characters: "\r", modifiers: modifiers)
    }
    func pressEscape() throws { try press(keyCode: 53, characters: "\u{1B}") }
    func clickSegment(_ idx: Int, of picker: NSSegmentedControl? = nil) throws {
      let ctl = try picker ?? #require(segmentedPickers.first)
      let box = ctl.convert(ctl.bounds, to: host)
      let segW = box.width / CGFloat(max(ctl.segmentCount, 1))
      try click(CGPoint(x: box.minX + segW * (CGFloat(idx) + 0.5), y: box.midY))
    }
    func contextMenuUnder(_ point: CGPoint) throws -> NSMenu? {
      if let menu = try contextMenu(at: point) { return menu }
      guard
        let evt = NSEvent.mouseEvent(
          with: .rightMouseDown, location: host.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
      else { throw OffscreenWindowError.eventUnavailable }
      for item in allViews.reversed() where item.convert(item.bounds, to: host).contains(point) {
        if let menu = item.menu(for: evt) { return menu }
      }
      return nil
    }
    @discardableResult
    func pressShortcut(
      _ chars: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = .command
    ) throws -> Bool {
      guard
        let evt = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: activeWindow.windowNumber,
          context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
          keyCode: keyCode)
      else { throw OffscreenWindowError.eventUnavailable }
      let taken = activeWindow.performKeyEquivalent(with: evt)
      settle(0.05)
      return taken
    }
    @discardableResult
    func sendMenuCommand(_ action: Selector) -> Bool {
      let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
      let taken = activeWindow.firstResponder?.tryToPerform(action, with: item) ?? false
      settle(0.05)
      return taken
    }
    func menu(ofPopUp idx: Int) throws -> NSMenu {
      let btn = try #require(popUps.dropFirst(idx).first)
      let box = btn.convert(btn.bounds, to: host)
      return try openMenu(CGPoint(x: box.midX, y: box.midY))
    }
  }
#endif
