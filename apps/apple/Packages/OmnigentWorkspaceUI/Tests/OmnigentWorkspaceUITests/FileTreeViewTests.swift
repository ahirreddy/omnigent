#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentWorkspaceUI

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

    private func render(_ screen: OffscreenWindow<NSView>) throws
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
        FileTreeView(model: model, source: source, actions: .none).makeView(), width: width,
        height: 200)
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
        FileTreeView(model: model, source: source, actions: .none).makeView(), width: width,
        height: 120)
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
