import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// "Created by <session>" under the header for an independent worker, "Sub-agent of <session>"
/// for a sub-agent, or "Side chat of <session>" for a side chat, linking to that session (the
/// web's `CreatedBySession` and breadcrumb).
struct SessionOriginBar {
  enum Relation {
    case createdBy
    case subagentOf
    case sideChatOf

    var label: String {
      switch self {
      case .createdBy: "Created by"
      case .subagentOf: "Sub-agent of"
      case .sideChatOf: "Side chat of"
      }
    }

    var help: String {
      switch self {
      case .createdBy: "Open the session that created this worker"
      case .subagentOf: "Go back to the session that started this sub-agent"
      case .sideChatOf: "Go back to the conversation this side chat is about"
      }
    }

    var identifier: String {
      switch self {
      case .createdBy: "session-created-by"
      case .subagentOf: "session-open-parent"
      case .sideChatOf: "sidechat-open-parent"
      }
    }
  }

  let relation: Relation
  let origin: CreatingSession
  let open: @MainActor (String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical)
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall,
      insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.small),
      alignment: .center)
    line.append(
      contentLabel(relation.label, font: context.font(.caption1), color: .secondaryText, lines: 1))
    let button = ContentAction(origin.title ?? "another session", in: context) { open(origin.id) }
    button.identify(relation.identifier)
    button.explain(relation.help)
    #if os(macOS)
      button.font = context.font(.caption1)
      button.lineBreakMode = .byTruncatingTail
      button.alignment = .left
    #else
      button.contentHorizontalAlignment = .leading
      button.configuration?.titleLineBreakMode = .byTruncatingTail
      button.configuration?.titleTextAttributesTransformer = .init { incoming in
        var attributes = incoming
        attributes.font = context.font(.caption1)
        return attributes
      }
    #endif
    line.append(button, share: 1)
    stack.backdrop = ThemeBackdrop(.canvas, in: context)
    stack.append(line)
    stack.append(contentDivider())
    return stack
  }
}
