import CoreGraphics

enum MarkdownTableControl: String, CaseIterable {
  case copy, download, expand

  var systemImage: String {
    switch self {
    case .copy: "doc.on.doc"
    case .download: "arrow.down.circle"
    case .expand: "arrow.up.left.and.arrow.down.right"
    }
  }

  var label: String {
    switch self {
    case .copy: "Copy table"
    case .download: "Download table"
    case .expand: "Expand table"
    }
  }

  var identifier: String { "markdown.table.\(rawValue)" }

  var actions: [MarkdownTableAction] {
    switch self {
    case .copy: MarkdownTableAction.copy
    case .download: MarkdownTableAction.download
    case .expand: []
    }
  }

  func frame(in bounds: CGRect, rightToLeft: Bool) -> CGRect {
    let size = Theme.Control.target
    let step = size + Theme.Spacing.extraSmall
    let offset: CGFloat =
      switch self {
      case .copy: 0
      case .download: step
      case .expand: 2 * step
      }
    return CGRect(
      x: rightToLeft ? bounds.maxX - offset - size : bounds.minX + offset,
      y: bounds.minY, width: size, height: size)
  }
}
