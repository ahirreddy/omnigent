import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The files the viewer can render as well as show as source, as the web's file viewer: Markdown,
/// HTML and SVG (in WebKit), Jupyter notebooks, and CSV and TSV files as a table.
nonisolated public enum FilePreviewKind: Hashable, Sendable {
  case markdown
  case html
  case notebook
  case dataTable

  /// The kind `path` previews as, by its extension; `nil` shows only the source.
  public static func of(path: String) -> Self? {
    let name = WorkspacePaths.name(of: path).lowercased()
    guard let dot = name.lastIndex(of: ".") else { return nil }
    switch name[name.index(after: dot)...] {
    case "md", "markdown", "mdx": return .markdown
    case "html", "htm", "svg": return .html
    case "ipynb": return .notebook
    case "csv", "tsv": return dot > name.startIndex ? .dataTable : nil
    default: return nil
    }
  }
}

/// Whether a file opens rendered, as its source, or in the editor; kept across files, as the
/// web.
public enum FileViewMode: String, CaseIterable, Identifiable, Sendable {
  case preview
  case source
  case edit

  /// The mode itself.
  public var id: Self { self }

  var title: String {
    switch self {
    case .preview: "Preview"
    case .source: "Source"
    case .edit: "Edit"
    }
  }
}

/// A previewable file rendered.
struct FilePreviewView: WorkspaceScreen {
  let kind: FilePreviewKind
  let text: String
  /// A data file's table, which the core parsed.
  var table: DataTablePreview?
  /// Comments on an HTML file's rendered text.
  var htmlReview: HTMLPreviewReview?

  func makeView() -> NativeView { makeView(in: NativeViewContext()) }

  func makeView(in context: NativeViewContext) -> NativeView {
    let pane = FilePreviewPane(frame: .zero)
    update(pane, context: context)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? FilePreviewPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }

  /// `text` with its inline Markdown applied; text that doesn't parse still reads as plain text.
  static func inlineMarkdown(
    _ text: String,
    parse: (String) throws -> AttributedString = {
      try AttributedString(
        markdown: $0,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    }
  ) -> AttributedString {
    do {
      return try parse(text)
    } catch {
      return AttributedString(text)
    }
  }
}

private final class FilePreviewPane: WorkspaceSurface {
  private var child: NativeView?
  private var kind: FilePreviewKind?
  private var previous: Source?

  private struct Source: Equatable {
    let data: Data
    let renderer: String?
    let dark: Bool
    let size: InterfaceTextSize
    let rtl: Bool
    let enabled: Bool
    let scale: CGFloat
  }

  func show(_ preview: FilePreviewView) {
    if kind != preview.kind {
      child?.removeFromSuperview()
      child = nil
      kind = preview.kind
      previous = nil
    }
    switch preview.kind {
    case .dataTable:
      if let table = preview.table {
        let pane = child as? DataTablePane ?? DataTablePane(frame: .zero)
        install(pane)
        DataTableView(table: table).update(pane, context: context)
      } else {
        unavailable(
          "No Rows", symbol: "tablecells",
          message: "This file has no rows. Switch to Source to see the raw file.")
      }
    case .html:
      let page = HTMLPreviewPane(html: preview.text, comments: preview.htmlReview)
      if let child {
        page.update(child, context: context)
      } else {
        install(page.makeView(in: context))
      }
    case .markdown, .notebook:
      let next = Source(
        data: Data(preview.text.utf8), renderer: context.workspaceMarkdownRenderer?.id,
        dark: context.isDark, size: context.dynamicTypeSize, rtl: rtl, enabled: context.isEnabled,
        scale: CodeTypography.shared.scale)
      guard next != previous else { return }
      previous = next
      if preview.kind == .markdown {
        let pane = child as? MarkdownPreviewPane ?? MarkdownPreviewPane(frame: .zero)
        install(pane)
        pane.show(preview.text, context: context)
      } else {
        showNotebook(preview.text)
      }
    }
  }

  private func install(_ next: NativeView) {
    guard child !== next else { return }
    child?.removeFromSuperview()
    child = next
    addSubview(next)
    requestLayout()
  }

  private func unavailable(_ title: String, symbol: String, message: String) {
    let status = child as? WorkspaceStatus ?? WorkspaceStatus(frame: .zero)
    install(status)
    status.use(context)
    status.show(title, symbol: symbol, detail: message)
  }

  private func showNotebook(_ text: String) {
    switch NotebookCells.parse(text) {
    case .success(let cells):
      let sections = child as? PreviewSections ?? PreviewSections(frame: .zero)
      install(sections)
      sections.show(
        count: cells.count, spacing: 12, estimate: 120, context: context
      ) { [context] index in
        cells[index].render(context)
      }
    case .failure(let failure):
      unavailable(
        "Cannot Preview Notebook", symbol: "doc.questionmark",
        message: "\(failure.message) Show the source instead.")
    }
  }

  override func placeContents() { child?.place(in: bounds) }
}

extension NotebookCell {
  @MainActor func render(_ context: NativeViewContext) -> NativeView {
    switch kind {
    case .markdown:
      if let renderer = context.workspaceMarkdownRenderer {
        return renderer.render(source, context)
      }
      return WorkspaceLabel(inline: FilePreviewView.inlineMarkdown(source))
    case .raw: return code(source)
    case .code:
      let input = NativeStack(.vertical, insets: ContentInsets(10), views: [code(source)])
      #if os(macOS)
        input.wantsLayer = true
        input.layer?.cornerRadius = 6
        input.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.08).cgColor
      #else
        input.layer.cornerRadius = 6
        input.backgroundColor = .quaternarySystemFill
      #endif
      let body = NativeStack(.vertical, spacing: 6, views: [input])
      for output in outputs {
        body.append(
          NativeStack(
            .vertical, insets: ContentInsets(horizontal: 10, vertical: 0),
            views: [code(output, secondary: true)]))
      }
      return body
    }
  }

  @MainActor private func code(_ text: String, secondary: Bool = false) -> NativeView {
    #if os(macOS)
      let field = WorkspaceLabel(text, style: .code, secondary: secondary)
      field.isSelectable = true
    #else
      let field = NotebookText()
      field.font = WorkspaceTextStyle.code.font
      field.textContainerInset = .zero
      field.textContainer.lineFragmentPadding = 0
      field.isEditable = false
      field.isSelectable = true
      field.isScrollEnabled = false
      field.backgroundColor = .clear
      field.textColor = secondary ? .secondaryLabel : .label
      field.text = text
    #endif
    return field
  }
}

#if os(iOS)
  private final class NotebookText: UITextView, NativeMeasuring {
    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      sizeThatFits(CGSize(width: limit.width ?? 320, height: .greatestFiniteMagnitude))
    }
  }
#endif

/// One notebook cell: its kind, joined source and text outputs.
nonisolated struct NotebookCell: Identifiable, Hashable {
  enum Kind: Hashable { case markdown, code, raw }
  let id: Int
  let kind: Kind
  let source: String
  let outputs: [String]
}

/// A notebook's cells, read from its `.ipynb` JSON: sources joined, and the text of stream,
/// result and error outputs.
nonisolated enum NotebookCells {
  /// Why a notebook has no preview.
  struct Failure: Error, Hashable {
    let message: String
  }

  static func parse(_ text: String) -> Result<[NotebookCell], Failure> {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: Data(text.utf8))
    } catch {
      return .failure(Failure(message: "The notebook is not valid JSON."))
    }
    guard let cells = (object as? [String: Any])?["cells"] as? [[String: Any]] else {
      return .failure(Failure(message: "The notebook has no cells."))
    }
    return .success(
      cells.enumerated().map { index, cell in
        let kind: NotebookCell.Kind =
          switch cell["cell_type"] as? String {
          case "markdown": .markdown
          case "code": .code
          default: .raw
          }
        let outputs = (cell["outputs"] as? [[String: Any]] ?? []).compactMap(outputText)
        return NotebookCell(id: index, kind: kind, source: joined(cell["source"]), outputs: outputs)
      })
  }

  private static func outputText(_ output: [String: Any]) -> String? {
    if output["text"] != nil { return joined(output["text"]) }
    if let data = output["data"] as? [String: Any], data["text/plain"] != nil {
      return joined(data["text/plain"])
    }
    if let name = output["ename"] as? String {
      return "\(name): \(output["evalue"] as? String ?? "")"
    }
    return nil
  }

  /// A notebook string is either one string or a list of lines.
  private static func joined(_ value: Any?) -> String {
    if let lines = value as? [String] { return lines.joined() }
    return value as? String ?? ""
  }
}
