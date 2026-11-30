#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentWorkspaceUI

  // A fake's witnesses are async because the protocol's are.
  // swiftlint:disable async_without_await

  /// A directory listing with no more behavior than the tests ask of it.
  @MainActor
  final class ListedSource: WorkspaceDataSource {
    var entries: [String: [WorkspaceEntry]]
    var nextCursors: [String: String] = [:]
    var canBrowseHost = false
    var absoluteRoot: String?
    var requests: [String] = []
    /// Each path search's query, include globs and exclude globs, in order.
    var pathSearches: [[String]] = []
    var failure: WorkspaceFailure?
    var commentsFailure: WorkspaceFailure?
    var beforeDirectoryRead: (() async -> Void)?
    /// Runs before a content search answers, to hold one in flight.
    var beforeContentSearch: (() async -> Void)?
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
    func readFile(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFile {
      try await sample.readFile(path)
    }
    func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
      async throws(WorkspaceFailure) -> PathSearchResult
    {
      requests.append("search \(query)")
      pathSearches.append([query, include, exclude])
      searchedFolders.append(folder)
      if let failure { throw failure }
      return matches
    }
    func searchContent(_ query: ContentSearchQuery) async throws(WorkspaceFailure)
      -> ContentSearchResult
    {
      await beforeContentSearch?()
      return try await sample.searchContent(query)
    }
    func changes() async throws(WorkspaceFailure) -> ChangesList { try await sample.changes() }
    func diff(_ path: String) async throws(WorkspaceFailure) -> FileDiff {
      try await sample.diff(path)
    }
    func absoluteLocation(of path: String) -> String? {
      absoluteRoot.map { path.isEmpty ? $0 : "\($0)/\(path)" }
    }
    func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure)
      -> FileSaveResult
    { .saved }
    func comments(on path: String, text: String) async throws(WorkspaceFailure)
      -> [FileCommentLine]
    {
      if let commentsFailure { throw commentsFailure }
      return []
    }
    func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {}
    // swiftlint:disable:next discouraged_optional_boolean
    func updateComment(_ id: String, body: String?, open: Bool?) async throws(WorkspaceFailure) {}
    func deleteComment(_ id: String) async throws(WorkspaceFailure) {}
    func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure) {}
  }
  // swiftlint:enable async_without_await

  @MainActor
  @Suite("File tree view", .serialized)
  struct FileTreeViewTests {
    static let files = [
      WorkspaceEntry(path: "a.txt", kind: .file, size: 12),
      WorkspaceEntry(path: "a-rather-longer-name.txt", kind: .file, size: 12_000),
      WorkspaceEntry(path: "mid.rs", kind: .file, size: 4_096),
      WorkspaceEntry(path: "z.md", kind: .file, size: 1_048_576),
    ]

    private func tree(_ source: ListedSource) async -> FileTreeModel {
      let model = FileTreeModel(source: source)
      await model.loadRoot()
      return model
    }

    private func render<Content: View>(_ screen: OffscreenWindow<Content>) throws
      -> NSBitmapImageRep
    {
      let bitmap = try #require(screen.host.bitmapImageRepForCachingDisplay(in: screen.host.bounds))
      screen.host.cacheDisplay(in: screen.host.bounds, to: bitmap)
      return bitmap
    }

    @Test(
      "file sizes line up on the right however long the name", arguments: [280.0, 360.0, 520.0])
    func sizesAlign(width: Double) async throws {
      let source = ListedSource(["": Self.files])
      let model = await tree(source)
      let screen = OffscreenWindow(
        FileTreeView(model: model, source: source, actions: .none), width: width, height: 200)
      defer { screen.close() }
      let image = try render(screen)
      let scale = CGFloat(image.pixelsWide) / width
      // Below the toolbar; the sizes are the only ink near the right edge.
      let rightColumns = Int((width - 60) * scale)...(image.pixelsWide - 4)
      let bands = InkScan.bands(image, xRange: rightColumns, scale: scale)
        .filter { CGFloat($0.lowerBound) > 44 * scale }
      #expect(bands.count == Self.files.count)
      let edges = bands.compactMap { InkScan.rightEdge(image, band: $0) }
      #expect(edges.count == Self.files.count)
      let spread = (edges.max() ?? 0) - (edges.min() ?? 0)
      #expect(CGFloat(spread) <= 2 * scale, "right edges \(edges) should line up")
      let margin = (CGFloat(image.pixelsWide) - CGFloat(edges.max() ?? 0)) / scale
      #expect(margin < 20, "the sizes sit at the right edge, not \(margin) points in")
    }

    @Test("a late unbound-runner error cannot replace the new runner’s root listing")
    func rootAfterWake() async throws {
      let source = ListedSource(["": Self.files])
      let model = FileTreeModel(source: source)
      source.failure = WorkspaceFailure(.runnerOffline, message: "Runner is connecting")
      var release: CheckedContinuation<Void, Never>?
      source.beforeDirectoryRead = { await withCheckedContinuation { release = $0 } }
      let previous = Task { await model.loadRoot() }
      while release == nil { await Task.yield() }
      source.beforeDirectoryRead = nil
      source.failure = nil
      await model.retry(model.root)
      release?.resume()
      await previous.value
      #expect(model.hasLoadedRoot)
      #expect(model.rootFailure == nil)
      #expect(Set(model.rows.compactMap(\.entry).map(\.path)) == Set(Self.files.map(\.path)))
    }

    @Test("a long name truncates before its size does")
    func longNameKeepsSize() async throws {
      let long = String(repeating: "very-long-file-name-", count: 8) + ".txt"
      let source = ListedSource(["": [WorkspaceEntry(path: long, kind: .file, size: 4_096)]])
      let model = await tree(source)
      let width = 260.0
      let screen = OffscreenWindow(
        FileTreeView(model: model, source: source, actions: .none), width: width, height: 120)
      defer { screen.close() }
      let image = try render(screen)
      let scale = CGFloat(image.pixelsWide) / width
      let bands = InkScan.bands(
        image, xRange: Int((width - 34) * scale)...(image.pixelsWide - 4), scale: scale
      )
      .filter { CGFloat($0.lowerBound) > 44 * scale }
      #expect(bands.count == 1, "the size is still drawn at the edge")
    }

    static let tree: [String: [WorkspaceEntry]] = [
      "": [
        WorkspaceEntry(path: "src", kind: .directory),
        WorkspaceEntry(path: ".env", kind: .file, size: 10),
        WorkspaceEntry(path: "readme.md", kind: .file, size: 2_000),
        WorkspaceEntry(path: "link", kind: .symlink),
        WorkspaceEntry(path: "socket", kind: .other),
        WorkspaceEntry(path: "future", kind: .unknown("door")),
      ],
      "src": [
        WorkspaceEntry(path: "src/.hidden", kind: .file, size: 1),
        WorkspaceEntry(path: "src/main.rs", kind: .file, size: 40),
      ],
      "empty": [],
    ]
  }
#endif
