import OmnigentPlatform
import SwiftUI
import UniformTypeIdentifiers

/// A Markdown table sitting in the text, with its controls above the grid: Copy (as
/// Markdown, CSV or TSV), Download (CSV or Markdown) and Expand, which shows the table on its
/// own, scrolling both ways.
struct MarkdownTableBlock: View {
  let table: MarkdownTable
  #if os(macOS)
    var measurement: MacMarkdownTable.Measurement?
  #endif
  @Environment(\.layoutDirection) private var direction
  @Environment(\.self) private var environment

  @ViewBuilder private var grid: some View {
    #if os(macOS)
      if let measurement, direction == .leftToRight, MacMarkdownTable.supports(table) {
        MacMarkdownTable(table: table, measurement: measurement)
      } else {
        MarkdownTableView(table: table)
      }
    #elseif os(iOS)
      if let grid = MobileMarkdownTable(table, environment: environment) {
        grid
      } else {
        MarkdownTableView(table: table)
      }
    #else
      MarkdownTableView(table: table)
    #endif
  }

  var body: some View {
    let colors = MessageTableColors(environment: environment)
    let panel = RoundedRectangle(cornerRadius: MessageTextMetrics.tableCardRadius)
    let inset = RoundedRectangle(cornerRadius: MessageTextMetrics.tableGridRadius)
    VStack(alignment: .trailing, spacing: MessageTextMetrics.small) {
      MarkdownTableControlsRow(table: table)
      grid
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(colors.grid))
        .clipShape(inset)
        .overlay { inset.strokeBorder(Color(colors.border), lineWidth: 1).allowsHitTesting(false) }
    }
    .padding(MessageTextMetrics.small)
    .background(Color(colors.card), in: panel)
    .overlay { panel.strokeBorder(Color(colors.border), lineWidth: 1).allowsHitTesting(false) }
  }
}

/// A table's controls row, which shows the table on its own when Expand is chosen: above a
/// SwiftUI table or a table drawn by TextKit.
struct MarkdownTableControlsRow: View {
  let table: MarkdownTable
  @State private var isExpanded = false

  var body: some View {
    MarkdownTableControls(table: table, isExpanded: $isExpanded)
      .expandedPresentation(isPresented: $isExpanded) {
        ExpandedTable(table: table)
      }
  }
}

struct MarkdownTableView: View {
  let table: MarkdownTable
  var expanded = false
  @Environment(\.workspaceFileLinks) private var links
  @Environment(\.typeRamp) private var ramp
  @Environment(\.self) private var environment
  @State private var viewportWidth: CGFloat = 0

  static let rowPadding = MessageTextMetrics.tableRowPadding

  var body: some View {
    Group {
      if expanded {
        ScrollView([.horizontal, .vertical]) {
          grid.overlay {
            Rectangle().strokeBorder(Color(colors.border), lineWidth: 1).allowsHitTesting(false)
          }
        }
        .defaultScrollAnchor(.topLeading)
      } else {
        SidewaysScrollView { grid }
      }
    }
    .scrollIndicators(.automatic)
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      viewportWidth = $0
    }
  }

  private var colors: MessageTableColors { MessageTableColors(environment: environment) }

  private var grid: some View {
    let colors = self.colors
    return Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
      GridRow {
        ForEach(Array(table.header.enumerated()), id: \.offset) { column, cell in
          cellView(cell, column: column, header: true)
            .background(Color(colors.header))
            .visualEffect { content, geometry in
              content.offset(
                y: expanded ? max(0, -geometry.frame(in: .scrollView(axis: .vertical)).minY) : 0)
            }
            .zIndex(1)
        }
      }
      ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
        Rectangle().fill(Color(colors.border)).frame(height: 1).gridCellUnsizedAxes(.horizontal)
        GridRow {
          ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
            cellView(cell, column: column, header: false)
          }
        }
      }
    }
    .frame(minWidth: viewportWidth, alignment: .leading)
    .background(Color(colors.grid))
  }

  private func cellView(_ text: AttributedString, column: Int, header: Bool) -> some View {
    let alignment = column < table.alignments.count ? table.alignments[column] : .leading
    let linked = links?.linking(text) ?? text
    let content = Text(ramp.sizingCode(in: linked, size: ramp.code))
      .font(.system(size: ramp.body, weight: header ? .semibold : .regular))
      .linkPointer(LinkGeometry.spans(in: linked))
      .fileCitationMenu(LinkGeometry.fileCitations(in: linked))
      .textSelection(.enabled)
      .multilineTextAlignment(textAlignment(alignment))
      .fixedSize(horizontal: header, vertical: true)
    return Group {
      if header {
        content
      } else {
        WrappingTableCell { content }
      }
    }
    .frame(
      minWidth: MessageTableColumns.minimum,
      maxWidth: header ? .infinity : MessageTableColumns.maximum,
      alignment: frameAlignment(alignment)
    )
    .padding(.horizontal, MessageTextMetrics.large)
    .padding(.vertical, Self.rowPadding)
    .frame(maxWidth: .infinity, alignment: frameAlignment(alignment))
    .gridColumnAlignment(horizontalAlignment(alignment))
  }

  private func textAlignment(_ alignment: MarkdownAlignment) -> TextAlignment {
    switch alignment {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }

  private func frameAlignment(_ alignment: MarkdownAlignment) -> Alignment {
    switch alignment {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }

  private func horizontalAlignment(_ alignment: MarkdownAlignment) -> HorizontalAlignment {
    switch alignment {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }
}

/// Grid probes a horizontally scrolling cell at its ideal width. Measure wrapped text at the same
/// column width used to draw it so the grid reserves all of its lines.
private struct WrappingTableCell: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let cell = subviews.first else { return .zero }
    let ideal = cell.sizeThatFits(.unspecified)
    let width = max(
      MessageTableColumns.minimum, min(proposal.width ?? ideal.width, MessageTableColumns.maximum))
    guard ideal.width > width else { return ideal }
    let wrapped = cell.sizeThatFits(ProposedViewSize(width: width, height: nil))
    return CGSize(width: width, height: wrapped.height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(
      at: bounds.origin, anchor: .topLeading,
      proposal: ProposedViewSize(width: bounds.width, height: nil))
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

struct ExpandedTable: View {
  let table: MarkdownTable
  var close: (() -> Void)?
  @Environment(\.dismiss) private var dismiss

  @Environment(\.self) private var environment

  var body: some View {
    let colors = MessageTableColors(environment: environment)
    VStack(alignment: .trailing, spacing: 0) {
      HStack(spacing: MessageTextMetrics.extraSmall) {
        MarkdownTableControls(table: table, isExpanded: .constant(true))
        Button {
          if let close { close() } else { dismiss() }
        } label: {
          Image(systemName: "xmark")
            .frame(minWidth: Theme.Control.target, minHeight: Theme.Control.target)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Exit fullscreen")
        .help("Exit fullscreen")
        .accessibilityIdentifier("markdown.table.done")
      }
      .padding(MessageTextMetrics.large)
      MarkdownTableView(table: table, expanded: true)
        .padding([.horizontal, .bottom], MessageTextMetrics.large)
    }
    .background(Color(colors.grid))
    #if os(macOS)
      .frame(minWidth: 320, idealWidth: 960, minHeight: 240, idealHeight: 640)
    #endif
  }
}

/// Download for a code block, as the web's: saves the code under a name with its language's
/// extension.
struct CodeBlockDownloadButton: View {
  let code: String
  let language: String?
  @State private var export: TextExport?

  var body: some View {
    Button {
      export = TextExport(
        text: code, name: "snippet.\(CodeFileExtension.for(language))", type: .plainText)
    } label: {
      Image(systemName: "arrow.down.circle")
        .frame(minWidth: Theme.Control.target, minHeight: Theme.Control.target)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
    .help("Download code")
    .accessibilityLabel("Download code")
    .accessibilityIdentifier("markdown.code.download")
    .textExporter($export)
  }
}

/// Text to save through the system's save panel (macOS) or file exporter (iOS).
struct TextExport: Identifiable {
  let text: String
  let name: String
  let type: UTType
  var id: String { name + String(text.hashValue) }
}

struct TextExportDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.plainText] }
  static var writableContentTypes: [UTType] { [.plainText, .commaSeparatedText] }
  let text: String

  init(text: String) {
    self.text = text
  }

  init(configuration: ReadConfiguration) throws {
    guard configuration.file.isRegularFile, let data = configuration.file.regularFileContents,
      let text = String(bytes: data, encoding: .utf8)
    else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.text = text
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: Data(text.utf8))
  }
}

/// Saves an export when it is set, then clears it; a failure is shown in an alert.
struct TextExporter: ViewModifier {
  @Binding var export: TextExport?
  @State private var failure: String?

  init(export: Binding<TextExport?>, failure: String? = nil) {
    _export = export
    _failure = State(initialValue: failure)
  }

  /// What the alert says about a finished save; `nil` when it went through.
  static func failureMessage(for result: Result<URL, any Error>) -> String? {
    guard case .failure(let error) = result else { return nil }
    return error.localizedDescription
  }

  func body(content: Content) -> some View {
    content
      .fileExporter(
        isPresented: Binding(
          get: { export != nil }, set: { if !$0, export != nil { export = nil } }),
        document: export.map { TextExportDocument(text: $0.text) },
        contentType: export?.type ?? .plainText,
        defaultFilename: export?.name
      ) { failure = Self.failureMessage(for: $0) }
      .alert(
        "Could Not Save",
        isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
      ) {
        Button("OK", role: .cancel) { failure = nil }
      } message: {
        Text(failure ?? "")
      }
  }
}

extension View {
  /// Saves `export` when it is set, then clears it.
  fileprivate func textExporter(_ export: Binding<TextExport?>) -> some View {
    modifier(TextExporter(export: export))
  }

  /// A sheet on macOS and a full-screen cover on iPhone and iPad.
  fileprivate func expandedPresentation<Content: View>(
    isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    #if os(iOS)
      fullScreenCover(isPresented: isPresented, content: content)
    #else
      sheet(isPresented: isPresented, content: content)
    #endif
  }
}
