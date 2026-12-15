public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The open document: a file viewer or a diff viewer, with loading and failure states.
public struct WorkspaceDocumentView: WorkspaceScreen {
  let model: WorkspaceBrowserModel
  let actions: WorkspaceActions
  private let defaults: UserDefaults

  /// A document view.
  /// - Parameters:
  ///   - model: The browser state.
  ///   - actions: Host hooks.
  ///   - defaults: Storage for the viewer's mode and comment visibility.
  public init(
    model: WorkspaceBrowserModel, actions: WorkspaceActions = .none,
    defaults: UserDefaults = .standard
  ) {
    self.model = model
    self.actions = actions
    self.defaults = defaults
  }

  /// Creates the native document browser.
  public func makeView() -> NativeView {
    let pane = WorkspaceDocumentBrowser(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing document browser in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? WorkspaceDocumentBrowser else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
  func showDocument(in page: WorkspacePage, context: NativeViewContext) {
    guard let document = model.document else {
      page.status(context).show(
        "No File Selected", symbol: "doc.text.magnifyingglass",
        detail: "Choose a file, a search result or a changed file.")
      return
    }
    if document.path.hasPrefix("/"), !model.source.canBrowseHost {
      page.status(context).show(
        "Owner access required", symbol: "lock",
        detail: "Only the session owner can view files outside the working folder.")
      return
    }
    switch document {
    case .file(_, let line):
      switch model.file {
      case .idle, .loading: page.status(context).loading("Loading file…")
      case .failed(let failure): page.status(context).failure(failure, retry: reopen)
      case .loaded(let file):
        var screen = FileViewerView(
          file: file, line: line, source: model.source, actions: actions,
          editor: actions.canEdit ? model.editors[file.path] : nil, review: review(for: file),
          linkedCommentID: model.linkedCommentID)
        screen.browser = model
        screen.defaults = defaults
        page.show(screen, path: file.path, context: context)
      }
    case .diff:
      switch model.diff {
      case .idle, .loading: page.status(context).loading("Loading changes…")
      case .failed(let failure): page.status(context).failure(failure, retry: reopen)
      case .loaded(let diff):
        page.show(
          DiffViewerView(diff: diff, source: model.source, actions: actions),
          path: diff.path, context: context)
      }
    }
  }

  private func reopen() {
    guard let document = model.document else { return }
    let commentID = model.linkedCommentID
    Task { await model.open(document, commentID: commentID) }
  }

  /// Comments, and handing spans to the agent through the host's hooks.
  private func review(for file: WorkspaceFile) -> FileReviewContext? {
    guard
      actions.canEdit || actions.mention != nil || actions.ask != nil || actions.commentLink != nil
        || model.linkedCommentID != nil
    else { return nil }
    let model = model
    let mention = actions.mention
    let ask = actions.ask
    let path = file.path
    var review = FileReviewContext(
      comments: model.comments[file.path]?.value ?? [], canComment: actions.canEdit,
      add: { body, span throws(WorkspaceFailure) in try await model.addComment(body, on: span) },
      reveal: { line in model.reveal(line: line) },
      attach: mention.map { mention in { span in mention(span.reference) } },
      ask: ask)
    if let id = model.linkedCommentID {
      switch model.comments[path] {
      case .loaded(let rows) where !rows.contains(where: { $0.id == id }):
        review.linkedCommentNotice = "This comment is no longer available."
      case .failed(let failure): review.linkedCommentNotice = failure.message
      default: break
      }
    }
    review.commentLink = actions.commentLink.map { make in { id in make(path, id) } }
    guard actions.canEdit else { return review }
    review.update = { comment, body, open throws(WorkspaceFailure) in
      try await model.updateComment(comment.id, on: path, body: body, open: open)
    }
    review.delete = { comment throws(WorkspaceFailure) in
      try await model.deleteComment(comment.id, on: path)
    }
    review.sendAll = { () throws(WorkspaceFailure) in try await model.sendOpenComments(on: path) }
    return review
  }
}
