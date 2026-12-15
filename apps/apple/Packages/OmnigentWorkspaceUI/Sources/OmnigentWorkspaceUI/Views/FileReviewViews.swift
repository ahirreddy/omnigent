public import Foundation

/// What the file viewer offers for reviewing a file: its comments, leaving new ones, and
/// handing a span to the agent.
public struct FileReviewContext {
  /// The file's comments, open and sent.
  public var comments: [FileCommentLine]
  /// A shareable web link for the given comment, including for read-only viewers.
  public var commentLink: ((String) -> URL?)?
  /// Why the linked comment could not be shown, once the read has finished.
  public var linkedCommentNotice: String?
  /// The viewer may leave, edit, resolve and send comments.
  public var canComment: Bool
  /// Leaves a comment.
  public var add: (String, FileTextSpan) async throws(WorkspaceFailure) -> Void
  /// Scrolls to and marks a line.
  public var reveal: (UInt64) -> Void
  /// Attaches a span to the agent's next message; `nil` hides it.
  public var attach: ((FileTextSpan) -> Void)?
  /// Quotes a span into the composer to ask about it; `nil` hides it.
  public var ask: ((FileTextSpan) -> Void)?
  // swiftlint:disable discouraged_optional_boolean
  /// Changes a comment's text (`body`) or state (`open`); `nil` hides Edit, Resolve, Reopen.
  public var update: ((FileCommentLine, String?, Bool?) async throws(WorkspaceFailure) -> Void)?
  // swiftlint:enable discouraged_optional_boolean
  /// Deletes a comment; `nil` hides Delete.
  public var delete: ((FileCommentLine) async throws(WorkspaceFailure) -> Void)?
  /// Sends the open comments to the agent ("Address All"); `nil` disables it.
  public var sendAll: (() async throws(WorkspaceFailure) -> Void)?

  /// A context.
  /// - Parameters:
  ///   - comments: The file's comments.
  ///   - canComment: The viewer may leave comments.
  ///   - add: Leaves a comment.
  ///   - reveal: Scrolls to a line.
  ///   - attach: Attaches a span to the agent.
  ///   - ask: Quotes a span into the composer.
  public init(
    comments: [FileCommentLine], canComment: Bool,
    add: @escaping (String, FileTextSpan) async throws(WorkspaceFailure) -> Void,
    reveal: @escaping (UInt64) -> Void, attach: ((FileTextSpan) -> Void)?,
    ask: ((FileTextSpan) -> Void)?
  ) {
    self.comments = comments
    self.canComment = canComment
    self.add = add
    self.reveal = reveal
    self.attach = attach
    self.ask = ask
  }

  /// The open comments, which the file marks.
  var openComments: [FileCommentLine] { comments.filter(\.isOpen) }

  /// The open comments by the line they start on.
  var commentsByLine: [UInt64: [FileCommentLine]] {
    Dictionary(grouping: openComments.filter { $0.line != nil }) { $0.line ?? 0 }
  }
}

extension FileTextSpan: Identifiable {
  /// The file and range.
  public var id: String { "\(path)#\(start)-\(end)" }
}

struct FileSpanCommand: Identifiable {
  let id: String
  let title: String.LocalizationValue
  let symbol: String
  let help: String.LocalizationValue
  var enabled = true
  let perform: @MainActor () -> Void
  static func available(
    for span: FileTextSpan, review: FileReviewContext, commentDisabled: Bool = false,
    comment: @escaping (FileTextSpan) -> Void
  ) -> [Self] {
    var result: [Self] = []
    if review.canComment {
      result.append(
        Self(
          id: "workspace.review.comment", title: "Comment", symbol: "text.bubble",
          help: commentDisabled ? "Save your changes to comment on a selection." : "Add a comment",
          enabled: !commentDisabled, perform: { comment(span) }))
    }
    if let attach = review.attach {
      result.append(
        Self(
          id: "workspace.review.attach", title: "Attach to Agent", symbol: "paperclip",
          help: "Attach \(span.linesTitle) to your next message", perform: { attach(span) }))
    }
    if let ask = review.ask {
      result.append(
        Self(
          id: "workspace.review.ask", title: "Ask About This", symbol: "questionmark.bubble",
          help: "Quote this in the message box", perform: { ask(span) }))
    }
    return result
  }

}

extension WorkspaceFile {
  /// Its text, or a PDF's selected text, takes review comments.
  var takesComments: Bool {
    switch preview {
    case .text: true
    case .pdf(_, let truncated): !truncated
    default: false
    }
  }
}
