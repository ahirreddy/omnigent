import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

enum MarkdownTableView {
  static let rowPadding = MessageTextMetrics.tableRowPadding
}

/// The controls and the native scrollable grid share the exact same measured viewport.
struct MarkdownTableBlock {
  let table: MarkdownTable
  #if os(macOS)
    var measurement: MacMarkdownTable.Measurement?
  #endif

  func makeView(in context: NativeViewContext, reusing previous: NativeView? = nil) -> TableCardView
  {
    if let card = previous as? TableCardView {
      card.update(self, in: context)
      return card
    }
    return TableCardView(self, context: context)
  }
}

final class TableCardView: NativeLayoutView {
  private let toolbar: BoundControl<MarkdownTableControls>
  private var grid: NativeView
  private let padding = MessageTextMetrics.small

  init(_ block: MarkdownTableBlock, context: NativeViewContext) {
    let raw = block.table
    toolbar = MarkdownTableControls(table: raw, isExpanded: .constant(false)).makeView(in: context)
    grid = Self.grid(block, in: context)
    super.init(frame: .zero)
    addSubview(toolbar)
    addSubview(grid)
    style(in: context)
  }

  func update(_ block: MarkdownTableBlock, in context: NativeViewContext) {
    toolbar.apply(
      MarkdownTableControls(table: block.table, isExpanded: .constant(false)), in: context)
    let next = Self.grid(block, in: context, reusing: grid)
    if next !== grid {
      grid.removeFromSuperview()
      grid = next
      addSubview(grid)
    }
    style(in: context)
    invalidateMeasurement()
  }

  private static func grid(
    _ block: MarkdownTableBlock, in context: NativeViewContext, reusing previous: NativeView? = nil
  ) -> NativeView {
    makePlatformGrid(block, table: block.table.linking(in: context), in: context, reusing: previous)
  }

  private func style(in context: NativeViewContext) {
    let colors = MessageTableColors(environment: context)
    round(
      self, radius: MessageTextMetrics.tableCardRadius, fill: colors.card, border: colors.border)
    round(
      grid, radius: MessageTextMetrics.tableGridRadius, fill: colors.grid, border: colors.border)
  }

  private func round(_ view: NativeView, radius: CGFloat, fill: NativeColor, border: NativeColor) {
    view.setSurface(
      background: fill, border: border, borderWidth: 1, cornerRadius: radius, continuous: false)
    Self.clipLayerBounds(view)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let controls = toolbar.configuration.size
    let width = limit.width.map { max(0, $0 - 2 * padding) }
    let size = grid.contentSizeThatFits(width: width)
    return CGSize(
      width: limit.width ?? max(size.width, controls.width) + 2 * padding,
      height: size.height + controls.height + 3 * padding)
  }

  override func arrange(in rect: CGRect) {
    let width = max(0, rect.width - 2 * padding)
    let controls = toolbar.configuration.size
    let barWidth = min(width, controls.width)
    toolbar.place(
      in: CGRect(
        x: padding + (isLayoutRightToLeft ? 0 : width - barWidth), y: padding,
        width: barWidth, height: controls.height))
    let top = controls.height + 2 * padding
    grid.place(
      in: CGRect(x: padding, y: top, width: width, height: max(0, rect.height - top - padding)))
  }
}

extension MarkdownTable {
  @MainActor func linking(in context: NativeViewContext) -> Self {
    guard let links = context.workspaceFileLinks else { return self }
    return Self(
      header: header.map(links.linking), rows: rows.map { $0.map(links.linking) },
      alignments: alignments)
  }
}

enum MarkdownTableAction: String {
  case copyMarkdown = "Copy as Markdown"
  case copyCSV = "Copy as CSV"
  case copyTSV = "Copy as TSV"
  case downloadCSV = "Download CSV"
  case downloadMarkdown = "Download Markdown"

  static let copy: [Self] = [.copyMarkdown, .copyCSV, .copyTSV]
  static let download: [Self] = [.downloadCSV, .downloadMarkdown]

  func run(on table: MarkdownTable, save: (TextExport) -> Void) {
    switch self {
    case .copyMarkdown: Pasteboard.copy(MarkdownTableText.markdown(table))
    case .copyCSV: Pasteboard.copy(MarkdownTableText.csv(table))
    case .copyTSV: Pasteboard.copy(MarkdownTableText.tsv(table))
    case .downloadCSV:
      save(
        TextExport(text: MarkdownTableText.csv(table), name: "table.csv", type: .commaSeparatedText)
      )
    case .downloadMarkdown:
      save(TextExport(text: MarkdownTableText.markdown(table), name: "table.md", type: .plainText))
    }
  }
}
struct TextExport: Identifiable {
  let text: String
  let name: String
  let type: UTType
  var id: String { name + String(text.hashValue) }
}

struct TextExportDocument {
  static var readableContentTypes: [UTType] { [.plainText] }
  static var writableContentTypes: [UTType] { [.plainText, .commaSeparatedText] }
  let text: String

  init(text: String) {
    self.text = text
  }

  init(file: FileWrapper) throws {
    guard file.isRegularFile, let data = file.regularFileContents,
      let text = String(bytes: data, encoding: .utf8)
    else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.text = text
  }

  func fileWrapper() -> FileWrapper {
    FileWrapper(regularFileWithContents: Data(text.utf8))
  }
}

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

/// The actions above the grid, shared with the expanded table.
struct MarkdownTableControls {
  let table: MarkdownTable
  @NativeValue var isExpanded: Bool

  var size: CGSize {
    let last: MarkdownTableControl = isExpanded ? .download : .expand
    let rect = last.frame(in: .zero, rightToLeft: false)
    return CGSize(width: rect.maxX, height: rect.height)
  }
}

#if os(macOS)
  extension TableCardView {
    fileprivate static func makePlatformGrid(
      _ block: MarkdownTableBlock, table: MarkdownTable, in context: NativeViewContext,
      reusing previous: NativeView?
    ) -> NativeView {
      let next = MacMarkdownTable(table: table, measurement: block.measurement)
      if let grid = previous as? BoundControl<MacMarkdownTable> {
        grid.apply(next, in: context)
        return grid
      }
      return next.makeView(in: context)
    }

    fileprivate static func clipLayerBounds(_ view: NativeView) {
      view.layer?.masksToBounds = true
    }
  }

  extension MarkdownTableControls: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MessageTableControlsView
    func makeControl(context: Context) -> MessageTableControlsView {
      MessageTableControlsView(environment: nil)
    }

    func refresh(_ view: MessageTableControlsView, context: Context) {
      view.table = table
      view.onExpand = { [weak view, values = context.environment] in
        if view?.presentNativeTable(in: values) != true { isExpanded = true }
      }
      view.direction = context.environment.layoutDirection
      view.showsExpand = !isExpanded
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MessageTableControlsView, context: Context
    ) -> CGSize? { size }
  }
#else
  extension TableCardView {
    fileprivate static func makePlatformGrid(
      _ block: MarkdownTableBlock, table: MarkdownTable, in context: NativeViewContext,
      reusing previous: NativeView?
    ) -> NativeView {
      if let compact = MobileMarkdownTable(table, environment: context) {
        if let grid = previous as? BoundControl<MobileMarkdownTable> {
          grid.apply(compact, in: context)
          return grid
        }
        return compact.makeView(in: context)
      }
      if let rich = previous as? MobileRichTable {
        rich.update(table: table, context: context)
        return rich
      }
      return MobileRichTable(table: table, context: context, expanded: false)
    }

    fileprivate static func clipLayerBounds(_ view: NativeView) {
      view.clipsToBounds = true
    }
  }

  extension MarkdownTableControls: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MessageTextTableControls
    func makeControl(context: Context) -> MessageTextTableControls {
      MessageTextTableControls(
        table: table, environment: nil,
        size: context.environment.typeRamp.body, tint: .secondaryLabel)
    }

    func refresh(_ view: MessageTextTableControls, context: Context) {
      view.table = table
      view.onExpand = { [weak view, values = context.environment] in
        if let view, view.window != nil { view.presentTable(in: values) } else { isExpanded = true }
      }
      view.showsExpand = !isExpanded
      view.direction = context.environment.layoutDirection
      view.updateSymbols(size: context.environment.typeRamp.body, tint: .secondaryLabel)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MessageTextTableControls, context: Context
    ) -> CGSize? {
      CGSize(width: min(size.width, proposal.width ?? size.width), height: size.height)
    }
  }
#endif

/// A Markdown table as text to copy or save: Markdown, CSV (RFC 4180 quoting) or TSV.
enum MarkdownTableText {
  /// The table as a GitHub-flavored Markdown table.
  static func markdown(_ table: MarkdownTable) -> String {
    let columns = columnCount(table)
    let escape = { (cell: String) in
      cell.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }
    let row = { (cells: [String]) in
      "| " + padded(cells, to: columns).map(escape).joined(separator: " | ") + " |"
    }
    let rule = (0..<columns).map { column in
      switch column < table.alignments.count ? table.alignments[column] : .leading {
      case .leading: "---"
      case .center: ":---:"
      case .trailing: "---:"
      }
    }
    return
      ([row(plain(table.header)), "| " + rule.joined(separator: " | ") + " |"]
      + table.rows.map { row(plain($0)) }).joined(separator: "\n") + "\n"
  }

  /// The table as comma-separated values; cells with a comma, quote or line break are quoted.
  static func csv(_ table: MarkdownTable) -> String {
    delimited(table, separator: ",") { cell in
      guard cell.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return cell }
      return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
  }

  /// The table as tab-separated values; tabs and line breaks in cells become spaces.
  static func tsv(_ table: MarkdownTable) -> String {
    delimited(table, separator: "\t") { cell in
      String(cell.map { $0 == "\t" || $0.isNewline ? " " : $0 })
    }
  }

  private static func delimited(
    _ table: MarkdownTable, separator: String, escape: (String) -> String
  ) -> String {
    let columns = columnCount(table)
    return ([table.header] + table.rows)
      .map { padded(plain($0), to: columns).map(escape).joined(separator: separator) }
      .joined(separator: "\n") + "\n"
  }

  private static func plain(_ cells: [AttributedString]) -> [String] {
    cells.map { String($0.characters) }
  }

  private static func columnCount(_ table: MarkdownTable) -> Int {
    ([table.header.count] + table.rows.map(\.count)).max() ?? 0
  }

  private static func padded(_ cells: [String], to count: Int) -> [String] {
    cells + Array(repeating: "", count: max(count - cells.count, 0))
  }
}

/// The file extension for a code block's language, for downloads.
enum CodeFileExtension {
  /// `language`'s usual extension; `txt` when unknown.
  static func `for`(_ language: String?) -> String {
    let name = (language ?? "").lowercased().trimmingCharacters(in: .whitespaces)
    if let fence = CodeHighlighting.fenceName(language), let known = known[fence] { return known }
    let isPlainName = !name.isEmpty && name.count <= 10 && name.allSatisfy(\.isLetter)
    return isPlainName ? name : "txt"
  }

  private static let known: [String: String] = [
    "python": "py", "py": "py", "javascript": "js", "js": "js", "typescript": "ts", "ts": "ts",
    "tsx": "tsx", "jsx": "jsx", "rust": "rs", "rs": "rs", "swift": "swift", "go": "go",
    "golang": "go", "ruby": "rb", "rb": "rb", "kotlin": "kt", "java": "java", "c": "c",
    "cpp": "cpp", "c++": "cpp", "csharp": "cs", "c#": "cs", "cs": "cs", "shell": "sh",
    "bash": "sh", "sh": "sh", "zsh": "sh", "console": "sh", "json": "json", "yaml": "yaml",
    "yml": "yaml", "toml": "toml", "html": "html", "css": "css", "scss": "scss", "sql": "sql",
    "markdown": "md", "md": "md", "diff": "diff", "patch": "diff", "xml": "xml",
    "dockerfile": "dockerfile", "makefile": "mk", "text": "txt", "plaintext": "txt",
  ]
}
