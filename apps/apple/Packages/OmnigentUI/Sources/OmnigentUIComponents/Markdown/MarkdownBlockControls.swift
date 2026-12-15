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
    let table = block.table.linking(in: context)
    #if os(macOS)
      let next = MacMarkdownTable(table: table, measurement: block.measurement)
      if let grid = previous as? BoundControl<MacMarkdownTable> {
        grid.apply(next, in: context)
        return grid
      }
      return next.makeView(in: context)
    #else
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
    #endif
  }

  private func style(in context: NativeViewContext) {
    let colors = MessageTableColors(environment: context)
    round(
      self, radius: MessageTextMetrics.tableCardRadius, fill: colors.card, border: colors.border)
    round(
      grid, radius: MessageTextMetrics.tableGridRadius, fill: colors.grid, border: colors.border)
  }

  private func round(_ view: NativeView, radius: CGFloat, fill: NativeColor, border: NativeColor) {
    #if os(macOS)
      view.wantsLayer = true
      guard let layer = view.layer else { return }
    #else
      let layer = view.layer
    #endif
    layer.backgroundColor = fill.cgColor
    layer.borderColor = border.cgColor
    layer.borderWidth = 1
    layer.cornerRadius = radius
    layer.masksToBounds = true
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

enum TextExporter {
  /// What the alert says about a finished save; `nil` when it went through.
  static func failureMessage(for result: Result<URL, any Error>) -> String? {
    guard case .failure(let error) = result else { return nil }
    return error.localizedDescription
  }

}
