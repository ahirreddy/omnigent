public import OmnigentWorkspaceUI
import SwiftUI

/// Prepares large workspace previews away from the UI thread. Cached groups contain only
/// parsed source; images, links and actions resolve in the currently mounted workspace.
public actor WorkspaceMarkdownPreviews {
  private static let shared = WorkspaceMarkdownPreviews()
  private let entryLimit: Int
  private let byteLimit: Int
  private let parse: @Sendable (String) -> [MarkdownBlock]
  private struct Entry {
    let source: Data
    let preview: WorkspaceMarkdownPreview
  }
  private var entries: [Entry] = []
  private var retainedBytes = 0

  init(
    entryLimit: Int = 4, byteLimit: Int = 4 * 1024 * 1024,
    parse: @escaping @Sendable (String) -> [MarkdownBlock] = MarkdownParser.parse
  ) {
    self.entryLimit = entryLimit
    self.byteLimit = byteLimit
    self.parse = parse
  }

  /// The prepared document shared by reopened file previews.
  /// - Parameter source: The exact file contents.
  /// - Returns: Preview groups in reading order, or nil when cancelled.
  nonisolated public static func cachedPreview(_ source: String) async -> WorkspaceMarkdownPreview?
  {
    await shared.prepare(source)
  }

  /// Parses a document once and retains recently opened previews within both size bounds.
  /// - Parameter source: The exact file contents.
  /// - Returns: Preview groups in reading order, or nil when the caller left during preparation.
  func prepare(_ source: String) -> WorkspaceMarkdownPreview? {
    guard !Task.isCancelled else { return nil }
    let bytes = Data(source.utf8)
    if let hit = entries.firstIndex(where: { $0.source == bytes }) {
      let entry = entries.remove(at: hit)
      entries.append(entry)
      return entry.preview
    }
    let blocks = parse(source)
    guard !Task.isCancelled else { return nil }
    let groups = Self.groups(blocks)
    let preview = WorkspaceMarkdownPreview(groups: groups.map(\.heading)) { group in
      let item = groups[group.id]
      return AnyView(
        MarkdownBlocksView(blocks: item.blocks, precedingBlock: item.previous)
          .readingProseStyle()
          .tint(Theme.link)
          .modifier(WorkspacePathLinking(paths: item.paths)))
    }
    if entryLimit > 0, bytes.count <= byteLimit {
      while entries.count >= entryLimit || retainedBytes > byteLimit - bytes.count {
        retainedBytes -= entries.removeFirst().source.count
      }
      entries.append(Entry(source: bytes, preview: preview))
      retainedBytes += bytes.count
    }
    return preview
  }

  nonisolated struct BlockGroup {
    let heading: WorkspaceMarkdownPreview.Group
    let blocks: [MarkdownBlock]
    let previous: MarkdownBlock?
    let paths: [CitedPath]
  }

  /// Split only between parsed top-level blocks. A heading starts its own scroll target.
  nonisolated static func groups(_ blocks: [MarkdownBlock]) -> [BlockGroup] {
    var result: [BlockGroup] = []
    var start = blocks.startIndex
    while start < blocks.endIndex {
      var end = start + 1
      while end < blocks.endIndex, end - start < 32 {
        if case .heading = blocks[end] { break }
        end += 1
      }
      let heading: WorkspaceMarkdownPreview.Group
      if case .heading(let level, let text) = blocks[start] {
        heading = .init(id: result.count, title: String(text.characters), level: level)
      } else {
        heading = .init(id: result.count)
      }
      let group = Array(blocks[start..<end])
      result.append(
        BlockGroup(
          heading: heading, blocks: group, previous: start > 0 ? blocks[start - 1] : nil,
          paths: MarkdownBlock.citedPaths(in: group)))
      start = end
    }
    return result
  }
}
