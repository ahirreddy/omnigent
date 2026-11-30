import SwiftUI

extension DecisionResponse {
  /// The card's local receipt until its confirmed transcript row arrives.
  public var answeredPhase: DecisionPhase {
    switch self {
    case .form(let values), .formWithNotes(let values, _):
      .answered(summary: summary, values: values)
    default: .answered(summary: summary)
    }
  }
}

struct SubmittedQuestionReceipt: View {
  let card: DecisionCard
  let phase: DecisionPhase
  private let fields: [FormField]
  private let values: [String: ElicitationValue]

  init?(card: DecisionCard, phase: DecisionPhase) {
    guard case .answered(_, let values) = phase, !values.isEmpty,
      case .form(let fields) = card.kind, DecisionQuestionTitle.asksQuestions(card)
    else { return nil }
    self.card = card
    self.phase = phase
    self.fields = fields.filter { !$0.isSecret }
    self.values = values
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      DecisionFooter(card: card, phase: phase, isReadOnly: true)
      DecisionRequesterLine(card: card)
      ForEach(fields) { field in
        if let value = values[field.key] {
          VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
            Text(verbatim: field.title).font(.caption).foregroundStyle(.secondary)
            SubmittedAnswerText(values: answerStrings(value))
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Theme.Spacing.medium)
    .cardSurface(cornerRadius: Theme.Radius.large)
  }

  private func answerStrings(_ value: ElicitationValue) -> [String] {
    switch value {
    case .text(let text): [text]
    case .textList(let texts): texts
    case .integer(let number): [String(number)]
    case .number(let number): [String(number)]
    case .bool(let yes): [String(yes)]
    case .null: []
    }
  }
}

/// An answer's surrounding text stays literal. Only the tagged session opens on click.
struct SubmittedAnswerText: View {
  let values: [String]
  @Environment(\.conversationActions) private var actions

  var body: some View {
    let parts = values.map(AnswerSessionTag.splitSubmitted).joined(separator: [.text(", ")])
    if parts.contains(where: { if case .session = $0 { true } else { false } }) {
      FlowLayout(spacing: 0) {
        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
          switch part {
          case .text(let text):
            Text(verbatim: text).font(.callout).textSelection(.enabled)
          case .session(let id, let title, let subagent):
            let pill = Pill(
              text: "@\(title)", systemImage: subagent ? "arrow.triangle.branch" : "bubble.left")
            if let open = actions.openSession {
              Button {
                open(id)
              } label: {
                pill
              }
              .buttonStyle(.plain)
              .help(subagent ? "Open subagent" : "Open session")
              .accessibilityIdentifier("answered-session-\(id)")
            } else {
              pill
            }
          }
        }
      }
    } else {
      Text(verbatim: values.joined(separator: ", ")).font(.callout).textSelection(.enabled)
    }
  }
}

/// "✓ Approved · Run cargo test", waiting for the server to retire the card.
struct AnsweredApprovalLine: View {
  let card: DecisionCard
  let phase: DecisionPhase
  @Environment(\.decisionIDPrefix) private var idPrefix

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      HStack(spacing: Theme.Spacing.small) {
        DecisionStateGlyph(card: card, phase: phase)
        if case .answered(let summary, _) = phase {
          Text("\(summary) \u{00B7} \(DecisionSummary(card).plain)")
            .font(.callout)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        Spacer(minLength: Theme.Spacing.small)
        Text("Waiting for the server")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("\(idPrefix)decision-status-\(card.id)")
      DecisionRequesterLine(card: card)
    }
    .padding(.horizontal, Theme.Spacing.card)
    .padding(.vertical, Theme.Spacing.medium)
    .cardSurface(cornerRadius: Theme.Radius.large)
  }
}
