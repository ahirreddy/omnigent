import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class FileViewerPane: WorkspaceSurface {
  private let mode: StoredPreference<FileViewMode>
  private let comments: StoredPreference<Bool>
  private let header = FileHeader(frame: .zero)
  private let notice = WorkspaceNotice(frame: .zero)
  private let divider = WorkspaceRule()
  private let commentDivider = WorkspaceRule()
  private var content: NativeView?
  private var contentType: ObjectIdentifier?
  private var commentPanel: NativeView?
  private var selectedID: String?
  private var showsLinkedComment = false
  private var dismissedLine: UInt64?
  private var largeFileMode: FileViewMode?
  private var model: FileViewerView?
  private var hasNotice = false
  private var shownMode: FileViewMode = .preview

  init(defaults: UserDefaults) {
    mode = StoredPreference(FileViewerView.viewModeKey, default: .preview, store: defaults)
    comments = StoredPreference(FileViewerView.showsCommentsKey, default: false, store: defaults)
    super.init(frame: .zero)
    addSubview(header)
    addSubview(divider)
    header.choose = { [weak self] in self?.request($0) }
    header.toggle = { [weak self] in
      guard let self else { return }
      self.setComments(!self.commentsVisible)
    }
    identify("workspace.viewer")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ next: FileViewerView) {
    let changed = model?.file.path != next.file.path || model?.source !== next.source
    if changed {
      largeFileMode = nil
      contentType = nil
      commentPanel?.removeFromSuperview()
      commentPanel = nil
    }
    if changed || model?.line != next.line {
      dismissedLine = nil
      if next.line != nil, next.routing.usesSourceEditor { largeFileMode = .edit }
    }
    if changed || model?.linkedCommentID != next.linkedCommentID {
      selectedID = next.linkedCommentID
      showsLinkedComment = selectedID != nil
    }
    model = next
    shownMode = resolveMode(next)
    let table = next.previewKind == .dataTable && shownMode == .preview
    header.show(
      next, mode: shownMode, commentsVisible: commentsVisible, table: table, context: context)
    let warning = next.notice(showsTable: table)
    hasNotice = warning != nil
    display(notice, when: hasNotice)
    if let warning { notice.show(warning, symbol: "scissors") }
    showContent(next, table: table)
    showComments(next.file.takesComments && !table && commentsVisible ? next.review : nil)
  }

  private func resolveMode(_ next: FileViewerView) -> FileViewMode {
    let modes = next.modes
    if let line = next.line, line != dismissedLine {
      let source: FileViewMode = next.routing.usesSourceEditor ? .edit : .source
      if modes.contains(source) { return source }
    }
    let preferred = next.routing.mode(preference: mode.value, visit: largeFileMode)
    return modes.contains(preferred) ? preferred : (modes.first ?? .source)
  }

  private func request(_ choice: FileViewMode) {
    guard choice != shownMode, let model else { return }
    if shownMode == .edit, let editor = model.editor, editor.isDirty {
      header.resetMode(shownMode)
      confirmLeaving(editor) { [weak self] in
        guard let self, self.model?.editor === editor else { return }
        self.select(choice)
      }
    } else {
      select(choice)
    }
  }

  private func select(_ choice: FileViewMode) {
    guard let model else { return }
    dismissedLine = model.line
    if model.routing.isLarge { largeFileMode = choice } else { mode.value = choice }
    refresh()
  }

  private func showContent(_ next: FileViewerView, table: Bool) {
    let file = next.file
    switch file.preview {
    case .text(let text):
      showText(text, next)
    case .binary where table:
      install(FilePreviewView(kind: .dataTable, text: "", table: file.dataTable))
    case .image(let format, let data):
      install(ImagePreview(format: format, data: data, byteCount: file.byteCount))
    case .pdf(let data, let truncated):
      install(
        PDFPreviewView(
          data: data, truncated: truncated, path: file.path, review: next.review,
          selectedCommentID: selection, comment: { [weak self] in self?.compose($0) }))
    case .model(let format, let data, let truncated):
      install(ModelPreviewView(format: format, data: data, truncated: truncated))
    case .spreadsheet(_, let preview):
      install(SpreadsheetView(preview: preview, download: next.downloadFile))
    case .video:
      let card = WorkspaceVideoView(
        path: file.path, source: next.source, download: next.actions.download)
      let container =
        (contentType == ObjectIdentifier(WorkspaceVideoView.self)
          ? content as? WorkspaceScroll : nil) ?? WorkspaceScroll(VideoCard(frame: .zero))
      container.insets = ContentInsets(16)
      container.centersShortContent = true
      container.use(context)
      card.update(container.document, context: context)
      replace(with: container, type: WorkspaceVideoView.self)
    case .binary(let reason):
      let status = content as? WorkspaceStatus ?? WorkspaceStatus(frame: .zero)
      status.use(context)
      status.show(
        "No Preview", symbol: "doc.questionmark",
        detail: "\(reason.explanation) \(file.byteCount.formatted(.byteCount(style: .file))).")
      replace(with: status, type: WorkspaceStatus.self)
    }
  }

  private func showText(_ text: TextPreview, _ next: FileViewerView) {
    let comment: (FileTextSpan) -> Void = { [weak self] in self?.compose($0) }
    let show: (String) -> Void = { [weak self] identifier in
      self?.selectedID = identifier
      self?.setComments(true)
    }
    if let editor = next.editor, shownMode == .edit, next.actions.canEdit {
      install(
        FileEditorView(
          editor: editor, language: text.skipHighlighting ? nil : text.language,
          isMarkdown: next.previewKind == .markdown && !next.routing.usesSourceEditor,
          review: next.review,
          citedLine: next.line != dismissedLine ? next.line : nil,
          focusedComment: next.review?.comments.first { $0.id == selectedID }, comment: comment))
    } else if let kind = next.previewKind, shownMode == .preview {
      let htmlReview =
        kind == .html
        ? next.review.map {
          HTMLPreviewReview(
            path: next.file.path, review: $0, source: next.source,
            isDirty: next.editor?.isDirty == true, selectedCommentID: selection,
            comment: comment, show: show)
        } : nil
      install(
        FilePreviewView(
          kind: kind, text: next.editedText(text),
          table: next.shownTable, htmlReview: htmlReview))
    } else if next.editor?.isDirty == true {
      install(
        CodeTextView(preview: next.edited(text, next.editedText(text)), markedLine: next.line))
    } else {
      install(
        CodeTextView(
          preview: text, markedLine: next.line, path: next.file.path,
          review: next.review, selectedCommentID: selectedID, comment: comment, showComment: show))
    }
  }

  private func install<Page: WorkspaceScreen>(_ page: Page) {
    if let content, contentType == ObjectIdentifier(Page.self) {
      page.update(content, context: context)
    } else {
      replace(with: page.makeView(in: context), type: Page.self)
    }
  }

  private func replace(with child: NativeView, type: Any.Type) {
    guard child !== content else { return }
    content?.removeFromSuperview()
    contentType = ObjectIdentifier(type)
    content = child
    addSubview(child)
  }

  private var commentsVisible: Bool { showsLinkedComment || comments.value }

  private func setComments(_ visible: Bool) {
    showsLinkedComment = false
    comments.value = visible
    refresh()
  }

  private var selection: NativeValue<String?> {
    NativeValue(
      get: { [weak self] in self?.selectedID },
      set: { [weak self] identifier in
        guard let self, self.selectedID != identifier else { return }
        self.selectedID = identifier
        self.refresh()
      })
  }

  private func compose(_ span: FileTextSpan) {
    guard let review = model?.review else { return }
    var sheet = context
    sheet.presentationAnchor = self
    CommentComposer(span: span, add: review.add).present(in: sheet)
  }

  private func showComments(_ review: FileReviewContext?) {
    display(commentDivider, when: review != nil)
    guard let review else {
      commentPanel?.removeFromSuperview()
      commentPanel = nil
      return
    }
    let panel = FileCommentsPanel(review: review, selectedID: selection) { [weak self] in
      self?.setComments(false)
    }
    if let commentPanel {
      panel.update(commentPanel, context: context)
    } else {
      let child = panel.makeView(in: context)
      addSubview(child)
      commentPanel = child
    }
  }

  override func placeContents() {
    let width = bounds.width
    let title = header.arrange(width: width, place: false)
    header.place(x: 0, y: 0, width: width, height: title)
    divider.place(x: 0, y: title, width: width, height: 1)
    let warning = hasNotice ? notice.height(for: width) : 0
    notice.place(x: 0, y: title + 1, width: width, height: warning)
    let top = title + 1 + warning
    let height = max(0, bounds.height - top)
    var size = CGSize(width: width, height: height)
    if let commentPanel {
      if width >= 640 {
        size.width -= 301
        position(commentDivider, leading: size.width, top: top, width: 1, height: height)
        position(commentPanel, leading: size.width + 1, top: top, width: 300, height: height)
      } else {
        let panel = min(300, floor(height * 0.6))
        size.height = max(0, height - panel - 1)
        commentDivider.place(x: 0, y: top + size.height, width: width, height: 1)
        commentPanel.place(x: 0, y: top + size.height + 1, width: width, height: panel)
      }
    }
    if let content {
      position(content, leading: 0, top: top, width: size.width, height: size.height)
    }
  }
}

extension FileViewerPane {
  fileprivate func confirmLeaving(_ editor: FileEditor, select: @escaping @MainActor () -> Void) {
    askToSave("Save changes before switching views?") { choice in
      switch choice {
      case .save:
        Task {
          await editor.save()
          if !editor.isDirty { select() }
        }
      case .discard:
        editor.revert()
        select()
      case .cancel: break
      }
    }
  }
}
