import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A local review comment attached to the draft, as the web's `ComposerLocalReviewChips` shows
/// it.
nonisolated public struct ComposerReviewComment: Hashable, Sendable, Identifiable {
  /// The comment's id.
  public var id: String
  /// "src/a.rs:3–5 (new)".
  public var label: String
  /// "src/a.rs · New line 3–5".
  public var detail: String
  /// The comment.
  public var body: String

  /// Creates a chip.
  public init(id: String, label: String, detail: String, body: String) {
    self.id = id
    self.label = label
    self.detail = detail
    self.body = body
  }

  /// A chip for a comment on `lines` of one side of `path`.
  /// - Parameters:
  ///   - id: The comment.
  ///   - path: The file.
  ///   - old: On the old side.
  ///   - lines: The lines; one line reads as a single number.
  ///   - body: The comment.
  /// - Returns: The chip.
  public static func make(
    id: String, path: String, old: Bool, lines: ClosedRange<UInt64>, body: String
  ) -> Self {
    let line =
      lines.lowerBound == lines.upperBound
      ? "\(lines.upperBound)" : "\(lines.lowerBound)\u{2013}\(lines.upperBound)"
    return Self(
      id: id, label: "\(path):\(line) (\(old ? "old" : "new"))",
      detail: "\(path) \u{00B7} \(old ? "Old" : "New") line \(line)", body: body)
  }
}

/// The attached local review comments: each opens its comment in the pull request's Changes
/// tab, shows the comment on hover, and deletes it with its ×.
struct ComposerReviewChips {
  let comments: [ComposerReviewComment]
  let open: (@MainActor (String) -> Void)?
  let delete: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let list = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.tiny))
    for comment in comments {
      let chip = NativeStack(
        .horizontal, spacing: Theme.Spacing.extraSmall,
        insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall))
      chip.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
      let button = ContentAction(comment.label, symbol: "text.bubble", in: context) {
        open?(comment.id)
      }
      button.explain("\(comment.detail)\n\(comment.body)")
      button.describeContent("Open local review comment \(comment.label)")
      chip.append(button, fixed: min(214, button.contentSizeThatFits().width))
      if let delete {
        let remove = ContentAction(
          "Delete local review comment \(comment.label)", symbol: "xmark.circle.fill",
          iconOnly: true, in: context
        ) { delete(comment.id) }
        remove.explain("Delete comment")
        chip.append(remove)
      }
      list.append(chip.named("composer-review-comment-\(comment.id)"))
    }
    return NativeScrollPane(content: list, axis: .horizontal)
  }
}
