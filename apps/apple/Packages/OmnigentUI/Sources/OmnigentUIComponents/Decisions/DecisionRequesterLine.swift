import SwiftUI

/// A mirrored request keeps its verified target link while its name is being discovered.
struct DecisionRequesterLine: View {
  let card: DecisionCard
  @Environment(\.conversationActions) private var actions
  @Environment(\.decisionIDPrefix) private var idPrefix

  var body: some View {
    if card.isMirrored {
      let label = Self.label(for: card)
      if let open = actions.openChild ?? actions.openSession {
        Button {
          open(card.targetSessionId)
        } label: {
          Text(verbatim: label)
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .foregroundStyle(.tint)
        .accessibilityAddTraits(.isLink)
        .accessibilityIdentifier("\(idPrefix)decision-requester-\(card.id)")
      } else {
        Text(verbatim: label).font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  static func label(for card: DecisionCard) -> String {
    let name = card.requesterName?.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.flatMap { $0.isEmpty ? nil : "Requested by sub-agent \($0)" }
      ?? "Requested by a sub-agent"
  }
}
