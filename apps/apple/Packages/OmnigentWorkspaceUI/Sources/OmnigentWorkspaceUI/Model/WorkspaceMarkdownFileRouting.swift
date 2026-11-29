/// Markdown surface selection agrees with the browser's UTF-8 size limits.
struct WorkspaceMarkdownFileRouting {
  static let richLimit = 256 * 1024
  static let previewLimit = 1024 * 1024
  let isLarge: Bool
  let usesSourceEditor: Bool
  let modes: [FileViewMode]

  init(file: WorkspaceFile, editor: FileEditor?) {
    guard FilePreviewKind.of(path: file.path) == .markdown, case .text(let preview) = file.preview
    else {
      isLarge = false
      usesSourceEditor = false
      modes = []
      return
    }
    let size = editor.map { UInt64($0.initialByteCount) } ?? file.byteCount
    isLarge = size > Self.richLimit
    let full = !preview.serverTruncated && !preview.clipped
    usesSourceEditor = isLarge && full && editor != nil
    let canPreview = size <= Self.previewLimit && full
    if isLarge {
      modes = (canPreview ? [.preview] : []) + [usesSourceEditor ? .edit : .source]
    } else {
      modes = (canPreview ? [.preview] : []) + [.source] + (full && editor != nil ? [.edit] : [])
    }
  }

  func mode(preference: FileViewMode, visit: FileViewMode?) -> FileViewMode {
    guard isLarge else { return preference }
    return visit ?? (preference == .source ? (usesSourceEditor ? .edit : .source) : .preview)
  }
}
