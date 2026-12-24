import Foundation
import OmnigentCoreFFI
@testable import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

// Disambiguate slim UI wrapper types from raw FFI payloads in test files importing both modules.
typealias WorkspaceFile = OmnigentWorkspaceUI.WorkspaceFile
typealias FilePreview = OmnigentWorkspaceUI.FilePreview
typealias FileCommentLine = OmnigentWorkspaceUI.FileCommentLine
typealias SpreadsheetFormat = OmnigentWorkspaceUI.SpreadsheetFormat

// MARK: - Listed Source

// swiftlint:disable async_without_await

/// A directory listing with no more behavior than the tests ask of it.
@MainActor
final class ListedSource: WorkspaceDataSource {
  var entries: [String: [WorkspaceEntry]]
  var nextCursors: [String: String] = [:]
  var canBrowseHost = false
  var absoluteRoot: String?
  var requests: [String] = []
  var pathSearches: [[String]] = []
  var failure: WorkspaceFailure?
  var commentsFailure: WorkspaceFailure?
  var beforeDirectoryRead: (() async -> Void)?
  var searchedFolders: [String] = []
  var matches = PathSearchResult(entries: [])
  private let sample = SampleWorkspaceDataSource()

  init(_ entries: [String: [WorkspaceEntry]], absoluteRoot: String? = nil) {
    self.entries = entries
    self.absoluteRoot = absoluteRoot
  }

  func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure)
    -> DirectoryPage
  {
    requests.append("list \(path)")
    let failure = failure
    await beforeDirectoryRead?()
    if let failure { throw failure }
    return DirectoryPage(
      directory: path, entries: entries[path] ?? [],
      nextCursor: cursor == nil ? nextCursors[path] : nil)
  }
  func readFile(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFile { try await sample.readFile(path) }
  func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    async throws(WorkspaceFailure) -> PathSearchResult
  {
    requests.append("search \(query)")
    pathSearches.append([query, include, exclude])
    searchedFolders.append(folder)
    if let failure { throw failure }
    return matches
  }
  func searchContent(_ query: ContentSearchQuery) async throws(WorkspaceFailure) -> ContentSearchResult {
    try await sample.searchContent(query)
  }
  func changes() async throws(WorkspaceFailure) -> ChangesList { try await sample.changes() }
  func diff(_ path: String) async throws(WorkspaceFailure) -> FileDiff { try await sample.diff(path) }
  func absoluteLocation(of path: String) -> String? { absoluteRoot.map { path.isEmpty ? $0 : "\($0)/\(path)" } }
  func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure) -> FileSaveResult { .saved }
  func comments(on path: String, text: String) async throws(WorkspaceFailure) -> [FileCommentLine] {
    if let commentsFailure { throw commentsFailure }
    return []
  }
  func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {}
  // swiftlint:disable:next discouraged_optional_boolean
  func updateComment(_ id: String, body: String?, open: Bool?) async throws(WorkspaceFailure) {}
  func deleteComment(_ id: String) async throws(WorkspaceFailure) {}
  func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure) {}
}

// MARK: - Failing Changes

/// A source whose changes fail until told otherwise.
@MainActor
final class FailingChanges: WorkspaceDataSource {
  private let source: ListedSource
  var features = WorkspaceComparisonFeatures()
  var comparisonFailure: WorkspaceFailure?
  var comparedPaths: [String] = []
  var branches: [WorkspaceRevision] = []
  var commits: [WorkspaceRevision] = []
  var choice: WorkspaceComparisonChoice?
  var comparisonPreferenceKey: String?
  var fails = true
  var reads = 0
  var list = WorkspaceSamples.changes

  init(source: ListedSource) { self.source = source }

  func comparisonCapabilities() async throws(WorkspaceFailure) -> WorkspaceComparisonFeatures {
    features
  }
  func revisionSuggestions(commits: Bool) async throws(WorkspaceFailure) -> [WorkspaceRevision] {
    commits ? self.commits : branches
  }

  func comparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
    -> WorkspaceComparisonResult
  {
    if let comparisonFailure { throw comparisonFailure }
    self.choice = choice
    return .init(files: list, title: "main → topic", workingCopy: false) { path in
      self.comparedPaths.append(path)
      return WorkspaceSamples.mainDiff
    }
  }

  func changes() async throws(WorkspaceFailure) -> ChangesList {
    reads += 1
    if fails { throw WorkspaceFailure(.server, message: "The server broke") }
    return list
  }

  func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure) -> DirectoryPage {
    try await source.listDirectory(path, after: cursor)
  }
  func readFile(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFile { try await source.readFile(path) }
  func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    async throws(WorkspaceFailure) -> PathSearchResult
  { try await source.searchPaths(query, under: folder, include: include, exclude: exclude) }
  func searchContent(_ query: ContentSearchQuery) async throws(WorkspaceFailure) -> ContentSearchResult {
    try await source.searchContent(query)
  }
  func diff(_ path: String) async throws(WorkspaceFailure) -> FileDiff { try await source.diff(path) }
  func absoluteLocation(of path: String) -> String? { nil }
  func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure) -> FileSaveResult {
    try await source.save(path, text: text, base: base)
  }
  func comments(on path: String, text: String) async throws(WorkspaceFailure) -> [FileCommentLine] {
    try await source.comments(on: path, text: text)
  }
  func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {}
  // swiftlint:disable:next discouraged_optional_boolean
  func updateComment(_ id: String, body: String?, open: Bool?) async throws(WorkspaceFailure) {}
  func deleteComment(_ id: String) async throws(WorkspaceFailure) {}
  func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure) {}
}
// swiftlint:enable async_without_await

#if os(macOS)
  // MARK: - Review Fixtures

  struct CommentUpdate: Equatable {
    let id: String
    let body: String?
    // swiftlint:disable:next discouraged_optional_boolean
    let open: Bool?
  }

  @MainActor
  final class ReviewSpy {
    var added: [(String, FileTextSpan)] = []
    var attached: [FileTextSpan] = []
    var asked: [FileTextSpan] = []
    var updates: [CommentUpdate] = []
    var deleted: [String] = []
    var sentAll = 0
    var failure: WorkspaceFailure?
  }

  @MainActor
  enum ReviewFixtures {
    static func editor(
      path: String = "poems/haiku.txt", text: String = "old pond\n",
      lineEnding: LineEnding = .lf, result: FileSaveResult = .saved
    ) -> FileEditor {
      let editor = FileEditor(path: path, text: text, lineEnding: lineEnding) { _, _ in
        await Task.yield()
        return result
      }
      editor.autosaveDelay = nil
      return editor
    }

    static func comment(
      _ id: String, line: UInt64? = 1, body: String = "Check this", anchor: String? = "old pond",
      author: String? = "ada", isOpen: Bool = true, canModify: Bool = true
    ) -> FileCommentLine {
      FileCommentLine(
        id: id, line: line, body: body, anchor: anchor, author: author,
        createdAt: Date(timeIntervalSince1970: 1_793_502_799), isOpen: isOpen, canModify: canModify)
    }

    static func context(
      comments: [FileCommentLine] = [], canComment: Bool = true, spy: ReviewSpy = ReviewSpy()
    ) -> FileReviewContext {
      var review = FileReviewContext(
        comments: comments, canComment: canComment,
        add: { body, span throws(WorkspaceFailure) in
          if let failure = spy.failure { throw failure }
          spy.added.append((body, span))
        },
        reveal: { _ in },
        attach: { spy.attached.append($0) },
        ask: { spy.asked.append($0) })
      review.update = { comment, body, open throws(WorkspaceFailure) in
        if let failure = spy.failure { throw failure }
        spy.updates.append(CommentUpdate(id: comment.id, body: body, open: open))
      }
      review.delete = { comment throws(WorkspaceFailure) in
        if let failure = spy.failure { throw failure }
        spy.deleted.append(comment.id)
      }
      review.sendAll = { () throws(WorkspaceFailure) in
        if let failure = spy.failure { throw failure }
        spy.sentAll += 1
      }
      return review
    }
  }

  @MainActor
  func settle<Content>(_ screen: OffscreenWindow<Content>, until condition: () -> Bool) async -> Bool {
    await screen.waitUntil(timeout: .seconds(5), condition)
  }

  @MainActor
  func flush<Content>(_ screen: OffscreenWindow<Content>) async { await screen.settleTasks() }

  @MainActor
  func shownString<Content>(_ screen: OffscreenWindow<Content>) throws -> String {
    try screen.shownText().joined(separator: "\n")
  }

  extension OffscreenWindow {
    private static func inReadingOrder(_ left: CGRect, _ right: CGRect) -> Bool {
      abs(left.midY - right.midY) < 8 ? left.minX < right.minX : left.midY < right.midY
    }

    var appKitButtons: [NSButton] {
      allViews.compactMap { $0 as? NSButton }
        .filter { !($0 is NSPopUpButton) && !$0.isHiddenOrHasHiddenAncestor }
        .sorted {
          Self.inReadingOrder($0.convert($0.bounds, to: host), $1.convert($1.bounds, to: host))
        }
    }

    var segmentedPickers: [NSSegmentedControl] { allViews.compactMap { $0 as? NSSegmentedControl } }
    var popUps: [NSPopUpButton] { allViews.compactMap { $0 as? NSPopUpButton } }

    func clickSegment(_ index: Int, of picker: NSSegmentedControl) throws {
      let frame = picker.convert(picker.bounds, to: host)
      let width = frame.width / CGFloat(max(picker.segmentCount, 1))
      try click(CGPoint(x: frame.minX + width * (CGFloat(index) + 0.5), y: frame.midY))
    }

    func contextMenuUnder(_ point: CGPoint) throws -> NSMenu? {
      if let menu = try contextMenu(at: point) { return menu }
      let event = NSEvent.mouseEvent(
        with: .rightMouseDown, location: host.convert(point, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
      guard let event else { throw OffscreenWindowError.eventUnavailable }
      for view in allViews.reversed() where view.convert(view.bounds, to: host).contains(point) {
        if let menu = view.menu(for: event) { return menu }
      }
      return nil
    }

    @discardableResult
    func pressShortcut(
      _ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = .command
    ) throws -> Bool {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: activeWindow.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: keyCode)
      guard let event else { throw OffscreenWindowError.eventUnavailable }
      let handled = activeWindow.performKeyEquivalent(with: event)
      settle(0.05)
      return handled
    }

    @discardableResult
    func sendMenuCommand(_ action: Selector, tag: Int = 0) -> Bool {
      let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
      item.tag = tag
      let taken = activeWindow.firstResponder?.tryToPerform(action, with: item) ?? false
      settle(0.05)
      return taken
    }

    var listRowPoints: [CGPoint] {
      allViews.compactMap { $0 as? NSTableRowView }
        .map { $0.convert($0.bounds, to: host) }
        .sorted { $0.minY < $1.minY }
        .map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    func menu(ofPopUp index: Int) throws -> NSMenu {
      let buttons = popUps
      guard buttons.indices.contains(index) else {
        throw OffscreenWindowError.notFound("pop-up \(index) of \(buttons.count)")
      }
      let frame = buttons[index].convert(buttons[index].bounds, to: host)
      return try openMenu(CGPoint(x: frame.midX, y: frame.midY))
    }
  }
#endif
