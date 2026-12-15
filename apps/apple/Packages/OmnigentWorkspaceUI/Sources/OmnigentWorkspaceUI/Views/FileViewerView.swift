public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A file: monospaced text with line numbers and light syntax highlighting, an image with its
/// size, a PDF's pages, a video player, or a note for binary files. Notices say when the core clipped the text or the server
/// truncated the file. `line` scrolls to and marks a 1-based line, for search results. With an
/// editor the text can be edited (the Edit mode), and with a review context lines and
/// selections offer comments and agent actions.
public struct FileViewerView: WorkspaceScreen {
  let file: WorkspaceFile
  let line: UInt64?
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  let editor: FileEditor?
  let review: FileReviewContext?
  let linkedCommentID: String?
  var browser: WorkspaceBrowserModel?
  var defaults = UserDefaults.standard

  /// The chosen mode, kept across files and launches.
  static let viewModeKey = "workspace.fileViewMode"
  /// Whether the comments panel shows, kept across files and launches.
  static let showsCommentsKey = "workspace.showsComments"

  /// A viewer.
  /// - Parameters:
  ///   - file: The file and its preview.
  ///   - line: A 1-based line to scroll to and mark.
  ///   - source: Used for absolute paths.
  ///   - actions: Host hooks for reveal and open.
  ///   - editor: Edits the file's text; `nil` keeps it read-only.
  ///   - review: Comments and agent actions; `nil` hides them.
  ///   - linkedCommentID: A comment requested when opening the document.
  public init(
    file: WorkspaceFile, line: UInt64? = nil, source: any WorkspaceDataSource,
    actions: WorkspaceActions = .none, editor: FileEditor? = nil,
    review: FileReviewContext? = nil, linkedCommentID: String? = nil
  ) {
    self.file = file
    self.line = line
    self.source = source
    self.actions = actions
    self.editor = editor
    self.review = review
    self.linkedCommentID = linkedCommentID
  }

  /// The view.
  public func makeView() -> NativeView { create(context: nil) }

  /// Creates the file viewer with the supplied renderers and appearance.
  public func makeView(in context: NativeViewContext) -> NativeView { create(context: context) }

  private func create(context: NativeViewContext?) -> NativeView {
    let pane = FileViewerPane(defaults: defaults)
    update(pane, context: context)
    return pane
  }

  /// Updates an existing file viewer in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? FileViewerPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }

  var modes: [FileViewMode] {
    let markdownModes = routing.modes
    if !markdownModes.isEmpty { return markdownModes }
    var modes: [FileViewMode] = previewKind == nil ? [] : [.preview]
    if case .text = file.preview {
      modes.append(.source)
    } else if previewKind == .dataTable {
      modes.append(.source)
    }
    if editor != nil, actions.canEdit { modes.append(.edit) }
    return modes
  }

  /// The chosen mode when this file offers it, else the first it offers.
  var routing: WorkspaceMarkdownFileRouting {
    WorkspaceMarkdownFileRouting(file: file, editor: actions.canEdit ? editor : nil)
  }

  func edited(_ preview: TextPreview, _ text: String) -> TextPreview {
    var preview = preview
    preview.text = text
    return preview
  }

  var previewKind: FilePreviewKind? {
    let kind = FilePreviewKind.of(path: file.path)
    if kind == .dataTable, file.dataTable != nil { return kind }
    guard case .text = file.preview else { return nil }
    return kind
  }

  /// The viewer shows a data file's table rather than its text.
  var shownTable: DataTablePreview? {
    guard let editor, editor.isDirty else { return file.dataTable }
    _ = editor.textRevision
    return source.dataTable(editor.text, path: file.path) ?? file.dataTable
  }

  func editedText(_ text: TextPreview) -> String {
    guard let editor else { return text.text }
    _ = editor.textRevision
    return editor.isDirty ? editor.text : text.text
  }

  /// The comments panel beside the text when the viewer is wide, else below it, as the web
  /// stacks it on narrow screens.
  func notice(showsTable: Bool) -> String? {
    switch file.preview {
    case .text(let text):
      let clipped = text.clipped && !showsTable
      guard text.serverTruncated || clipped else { return nil }
      return notice(for: text, clipped: clipped)
    case .binary where showsTable && file.dataTable?.truncated == true:
      return serverNotice
    default: return nil
    }
  }

  private func notice(for text: TextPreview, clipped: Bool) -> String {
    let lines = text.lineCount.formatted()
    if clipped {
      return "Showing the first \(lines) lines. Open the file to see all of it."
    }
    return serverNotice
  }

  /// Downloads the whole file, where the host can.
  var downloadFile: (() -> Void)? {
    guard let download = actions.download else { return nil }
    let path = file.path
    return { download(path) }
  }

  var serverNotice: String {
    "The server returned the first \(file.byteCount.formatted(.byteCount(style: .file)))."
  }
  var details: String {
    var parts: [String] = []
    if case .text(let text) = file.preview {
      if let language = text.language { parts.append(language.displayName) }
      parts.append("\(text.lineCount.formatted()) lines")
      parts.append(text.lineEnding.rawValue)
    } else if case .image(let format, _) = file.preview {
      parts.append(format.rawValue)
    } else if case .pdf = file.preview {
      parts.append("PDF")
    } else if case .model = file.preview {
      parts.append("3D model")
    } else if case .spreadsheet(let format, _) = file.preview {
      parts.append(format.title)
    } else if case .video = file.preview {
      // A video is streamed, not read, so its size is not known here.
      return "Video"
    }
    parts.append(file.byteCount.formatted(.byteCount(style: .file)))
    return parts.joined(separator: "  ")
  }
}
