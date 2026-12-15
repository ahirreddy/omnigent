import Foundation
import OmnigentWorkspaceUI

extension MarkdownBlock {
  @MainActor func highlighting(_ query: String) -> Self {
    switch self {
    case .paragraph(let text): .paragraph(WorkspaceMarkdownFind.highlighting(text, query: query))
    case .heading(let level, let text):
      .heading(level: level, text: WorkspaceMarkdownFind.highlighting(text, query: query))
    case .quote(let children): .quote(children.map { $0.highlighting(query) })
    case .list(let ordered, let start, let items):
      .list(
        ordered: ordered, start: start,
        items: items.map {
          MarkdownListItem(blocks: $0.blocks.map { $0.highlighting(query) }, task: $0.task)
        })
    default: self
    }
  }
}
