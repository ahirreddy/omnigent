import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
  typealias MarkdownTableMeasurement = MacMarkdownTable.Measurement
#else
  import UIKit
  enum MarkdownTableMeasurement {}
#endif
struct MarkdownTableBlock {
  let table: MDTable
  var measurement: MarkdownTableMeasurement?
  func makeView(in ctx: TabCtx, reusing previous: NativeView? = nil) -> TableCardView {
    if let card = previous as? TableCardView {
      card.update(self, in: ctx)
      return card
    }
    return TableCardView(self, context: ctx)
  }
}
final class TableCardView: NativeLayoutView {
  private let toolbar: TableCtrls
  private var grid: NativeView
  private let padding = MTMetrics.small
  init(_ block: MarkdownTableBlock, context ctx: TabCtx) {
    toolbar = .make(for: block.table, in: ctx, showsExpand: true)
    grid = Self.makeGrid(block, table: block.table.linking(in: ctx), in: ctx, reusing: nil)
    super.init(frame: .zero)
    addSubviews([toolbar, grid])
    style(in: ctx)
  }
  func update(_ block: MarkdownTableBlock, in ctx: TabCtx) {
    toolbar.configure(table: block.table, in: ctx, showsExpand: true)
    let next = Self.makeGrid(block, table: block.table.linking(in: ctx), in: ctx, reusing: grid)
    if next !== grid {
      grid.removeFromSuperview()
      grid = next
      addSubview(grid)
    }
    style(in: ctx)
    invalidateMeasurement()
  }
  private static func makeGrid(
    _ block: MarkdownTableBlock, table: MDTable, in ctx: TabCtx, reusing prev: NativeView?
  ) -> NativeView {
    #if os(macOS)
      return MacMarkdownTable(table: table, measurement: block.measurement)
        .applyOrMake(reusing: prev, in: ctx)
    #else
      if let compact = MobileMarkdownTable(table, environment: ctx) {
        return compact.applyOrMake(reusing: prev, in: ctx)
      }
      if let rich = prev as? MobileRichTable {
        rich.update(table: table, context: ctx)
        return rich
      }
      return MobileRichTable(table: table, context: ctx, expanded: false)
    #endif
  }
  private func style(in ctx: TabCtx) {
    let colors = MTColors(environment: ctx)
    for (view, rad, fill) in [
      (self as NativeView, MTMetrics.tableCardRadius, colors.card),
      (grid, MTMetrics.tableGridRadius, colors.grid),
    ] {
      view.setSurface(
        background: fill, border: colors.border, borderWidth: 1, cornerRadius: rad,
        continuous: false)
      view.backingLayer?.masksToBounds = true
    }
  }
  override func preferredSize(in limit: CtrlLimit) -> CGSize {
    let ctrls = TableCtrls.barSize(showsExpand: true)
    let size = grid.contentSizeThatFits(width: limit.width.map { max(0, $0 - 2 * padding) })
    return cgSize(
      limit.width ?? max(size.width, ctrls.width) + 2 * padding,
      size.height + ctrls.height + 3 * padding)
  }
  override func arrange(in rect: CGRect) {
    let (wid, ctrls) = (max(0, rect.width - 2 * padding), TableCtrls.barSize(showsExpand: true))
    let barW = min(wid, ctrls.width)
    toolbar.place(
      x: padding + (isLayoutRightToLeft ? 0 : wid - barW), y: padding, width: barW,
      height: ctrls.height)
    let top = ctrls.height + 2 * padding
    grid.place(x: padding, y: top, width: wid, height: max(0, rect.height - top - padding))
  }
}
extension MarkdownTable {
  @MainActor func linking(in ctx: TabCtx) -> Self {
    guard let links = ctx.workspaceFileLinks else { return self }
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
  func run(on table: MDTable, save: (TextExport) -> Void) {
    switch self {
    case .copyMarkdown: Pasteboard.copy(MarkdownTableText.markdown(table))
    case .copyCSV: Pasteboard.copy(MarkdownTableText.csv(table))
    case .copyTSV: Pasteboard.copy(MarkdownTableText.tsv(table))
    case .downloadCSV:
      save(.init(text: MarkdownTableText.csv(table), name: "table.csv", type: .commaSeparatedText))
    case .downloadMarkdown:
      save(.init(text: MarkdownTableText.markdown(table), name: "table.md", type: .plainText))
    }
  }
}
struct TextExport: Identifiable {
  let text, name: String
  let type: UTType
  var id: String { name + String(text.hashValue) }
}
struct TextExportDocument {
  static var readableContentTypes: [UTType] { [.plainText] }
  static var writableContentTypes: [UTType] { [.plainText, .commaSeparatedText] }
  let text: String
  init(text: String) { self.text = text }
  init(file: FileWrapper) throws {
    guard file.isRegularFile, let data = file.regularFileContents,
      let text = String(bytes: data, encoding: .utf8)
    else { throw CocoaError(.fileReadCorruptFile) }
    self.text = text
  }
  func fileWrapper() -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}
enum MarkdownTableControl: String, CaseIterable {
  case copy, download, expand
  var systemImage: String {
    pick("doc.on.doc", "arrow.down.circle", "arrow.up.left.and.arrow.down.right")
  }
  var label: String { pick("Copy table", "Download table", "Expand table") }
  var identifier: String { "markdown.table.\(rawValue)" }
  var actions: [MarkdownTableAction] {
    pick(MarkdownTableAction.copy, MarkdownTableAction.download, [])
  }
  func frame(in bounds: CGRect, rightToLeft: Bool) -> CGRect {
    let size = Theme.Control.target
    let off = CGFloat(Self.allCases.firstIndex(of: self) ?? 0) * (size + Gap.extraSmall)
    return cgRect(
      rightToLeft ? bounds.maxX - off - size : bounds.minX + off, bounds.minY, size, size)
  }
}
enum MarkdownTableText {
  static func markdown(_ table: MDTable) -> String {
    let cols = table.allRows.map(\.count).max() ?? 0
    let row = { (cells: [AStr]) in
      "| "
        + padded(cells, to: cols).map {
          $0.replacing("|", with: "\\|").replacing("\n", with: " ")
        }.joined(separator: " | ") + " |"
    }
    let rule = (0..<cols).map {
      let align = table.alignment(at: $0)
      return align == .center ? ":---:" : align == .trailing ? "---:" : "---"
    }
    return ([row(table.header), "| " + rule.joined(separator: " | ") + " |"] + table.rows.map(row))
      .nlJoined + "\n"
  }
  static func csv(_ table: MDTable) -> String {
    delimited(table, separator: ",") { cell in
      cell.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline })
        ? "\"" + cell.replacing("\"", with: "\"\"") + "\"" : cell
    }
  }
  static func tsv(_ table: MDTable) -> String {
    delimited(table, separator: "\t") { String($0.map { $0 == "\t" || $0.isNewline ? " " : $0 }) }
  }
  private static func delimited(
    _ table: MDTable, separator: String, escape: (String) -> String
  ) -> String {
    let cols = table.allRows.map(\.count).max() ?? 0
    return table.allRows.map { padded($0, to: cols).map(escape).joined(separator: separator) }
      .nlJoined + "\n"
  }
  private static func padded(_ cells: [AStr], to count: Int) -> [String] {
    cells.map { String($0.characters) } + Array(repeating: "", count: max(count - cells.count, 0))
  }
}
nonisolated enum CodeFileExtension {
  static func `for`(_ language: String?) -> String {
    if let ext = CodeLanguageName.entry(for: language)?.ext { return ext }
    let name = (language ?? "").lowercased().trimmedSpaces
    return !name.isEmpty && name.count <= 10 && name.allSatisfy(\.isLetter) ? name : "txt"
  }
}
