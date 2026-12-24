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

// swiftlint:disable async_without_await
@MainActor
final class ListedSource: WorkspaceDataSource {
  typealias Fail = WorkspaceFailure
  typealias Rev = WorkspaceRevision
  typealias Choice = WorkspaceComparisonChoice
  typealias Comp = WorkspaceComparisonResult
  typealias Feat = WorkspaceComparisonFeatures
  typealias Qry = ContentSearchQuery
  typealias Hit = ContentSearchResult
  typealias File = WorkspaceFile
  typealias Cmt = FileCommentLine
  typealias Save = FileSaveResult
  private let sample = SampleWorkspaceDataSource()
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
  var features = Feat()
  var comparisonFailure: Fail?
  var comparedPaths: [String] = []
  var branches: [Rev] = []
  var commits: [Rev] = []
  var choice: Choice?
  var comparisonPreferenceKey: String?
  var changesFail = false
  var changesReads = 0
  var changesList = WorkspaceSamples.changes

  init(_ entries: [String: [WorkspaceEntry]] = [:], root: String? = nil, fail: Bool = false) {
    (self.entries, absoluteRoot, changesFail) = (entries, root, fail)
  }
  func listDirectory(_ path: String, after cursor: String?) async throws(Fail) -> DirectoryPage {
    requests.append("list \(path)")
    let current = failure
    await beforeDirectoryRead?()
    if let current { throw current }
    let next = cursor == nil ? nextCursors[path] : nil
    return DirectoryPage(directory: path, entries: entries[path] ?? [], nextCursor: next)
  }
  func readFile(_ path: String) async throws(Fail) -> File { try await sample.readFile(path) }
  func searchPaths(_ qry: String, under dir: String, include: String, exclude: String)
    async throws(Fail) -> PathSearchResult
  {
    requests.append("search \(qry)")
    pathSearches.append([qry, include, exclude])
    searchedFolders.append(dir)
    if let failure { throw failure }
    return matches
  }
  func searchContent(_ qry: Qry) async throws(Fail) -> Hit { try await sample.searchContent(qry) }
  func comparisonCapabilities() async throws(Fail) -> Feat { features }
  func revisionSuggestions(commits: Bool) async throws(Fail) -> [Rev] {
    commits ? self.commits : branches
  }
  func comparison(_ pick: Choice) async throws(Fail) -> Comp {
    if let comparisonFailure { throw comparisonFailure }
    choice = pick
    return .init(files: changesList, title: "main → topic", workingCopy: false) { path in
      self.comparedPaths.append(path)
      return WorkspaceSamples.mainDiff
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
  func save(_ path: String, text: String, base: String?) async throws(Fail) -> Save { .saved }
  func comments(on path: String, text: String) async throws(Fail) -> [Cmt] {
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
  @MainActor
  final class ReviewSpy {
    var log: [String] = []
    var failure: WorkspaceFailure?
  }

  @MainActor
  enum ReviewFixtures {
    static func resetUI() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      UserDefaults.standard.removeObject(forKey: "workspace.fileViewMode")
      UserDefaults.standard.removeObject(forKey: "workspace.showsComments")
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
      FileCommentLine(
        id: id, line: 1, body: body, anchor: anchor, author: "ada",
        createdAt: Date(timeIntervalSince1970: 1_793_502_799), isOpen: isOpen, canModify: canModify)
    }
    static func context(
      comments: [FileCommentLine] = [], canComment: Bool = true, spy: ReviewSpy = ReviewSpy()
    ) -> FileReviewContext {
      func rec(_ entry: String) throws(WorkspaceFailure) {
        if let failure = spy.failure { throw failure }
        spy.log.append(entry)
      }
      var ctx = FileReviewContext(
        comments: comments, canComment: canComment,
        add: { body, span throws(WorkspaceFailure) in try rec("add \(body)@\(span.reference)") },
        reveal: { _ in }, attach: { spy.log.append("attach \($0.reference)") },
        ask: { spy.log.append("ask \($0.text)") })
      ctx.update = { comment, body, open throws(WorkspaceFailure) in
        try rec("upd \(comment.id):\(body ?? "-"):\(open.map(String.init) ?? "-")")
      }
      ctx.delete = { comment throws(WorkspaceFailure) in try rec("del \(comment.id)") }
      ctx.sendAll = { () throws(WorkspaceFailure) in try rec("sendAll") }
      return ctx
    }
  }

  extension OffscreenWindow {
    var appKitButtons: [NSButton] {
      allViews.compactMap { $0 as? NSButton }.filter {
        !($0 is NSPopUpButton) && !$0.isHiddenOrHasHiddenAncestor
      }.sorted {
        let lhs = $0.convert($0.bounds, to: host)
        let rhs = $1.convert($1.bounds, to: host)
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
    var listRowPoints: [CGPoint] {
      allViews.compactMap { $0 as? NSTableRowView }.map { $0.convert($0.bounds, to: host) }
        .sorted { $0.minY < $1.minY }.map { CGPoint(x: $0.midX, y: $0.midY) }
    }
    func button(id: String) throws -> NSButton {
      try #require(appKitButtons.first { $0.accessibilityIdentifier() == id })
    }
    func allText() throws -> String { try shownText().joined(separator: "\n") }
    func wait(_ ready: () -> Bool) async -> Bool { await waitUntil(timeout: .seconds(5), ready) }
    func click(_ rect: CGRect) throws { try click(CGPoint(x: rect.midX, y: rect.midY)) }
    func tap(_ rect: CGRect) async throws {
      try click(rect)
      await settleTasks()
    }
    func pressReturn(modifiers: NSEvent.ModifierFlags = []) throws {
      try press(keyCode: 36, characters: "\r", modifiers: modifiers)
    }
    func pressEscape() throws { try press(keyCode: 53, characters: "\u{1B}") }
    func clickSegment(_ idx: Int, of picker: NSSegmentedControl) throws {
      let box = picker.convert(picker.bounds, to: host)
      let segW = box.width / CGFloat(max(picker.segmentCount, 1))
      try click(CGPoint(x: box.minX + segW * (CGFloat(idx) + 0.5), y: box.midY))
    }
    func contextMenuUnder(_ point: CGPoint) throws -> NSMenu? {
      if let menu = try contextMenu(at: point) { return menu }
      let now = ProcessInfo.processInfo.systemUptime
      let event = NSEvent.mouseEvent(
        with: .rightMouseDown, location: host.convert(point, to: nil), modifierFlags: [],
        timestamp: now, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
        clickCount: 1, pressure: 1)
      guard let event else { throw OffscreenWindowError.eventUnavailable }
      for view in allViews.reversed() where view.convert(view.bounds, to: host).contains(point) {
        if let menu = view.menu(for: event) { return menu }
      }
      return nil
    }
    @discardableResult
    func pressShortcut(
      _ chars: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = .command
    ) throws -> Bool {
      let now = ProcessInfo.processInfo.systemUptime
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: now,
        windowNumber: activeWindow.windowNumber, context: nil, characters: chars,
        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode)
      guard let event else { throw OffscreenWindowError.eventUnavailable }
      let taken = activeWindow.performKeyEquivalent(with: event)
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
