import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct DecisionRequesterLine {
  let card: DecisionCard

  func makeView(in context: NativeViewContext) -> NativeView {
    guard card.isMirrored else { return NativeSlot(frame: .zero) }
    let label = Self.label(for: card)
    if let open = context.conversationActions.openChild ?? context.conversationActions.openSession {
      return ContentAction(label, in: context) { open(card.targetSessionId) }.named(
        "\(context.decisionIDPrefix)decision-requester-\(card.id)")
    }
    return contentLabel(label, font: context.font(.caption1), color: .secondaryText)
  }

  static func label(for card: DecisionCard) -> String {
    let name = card.requesterName?.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.flatMap { $0.isEmpty ? nil : "Requested by sub-agent \($0)" }
      ?? "Requested by a sub-agent"
  }
}
