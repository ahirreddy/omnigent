import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

struct SubmittedQuestionReceipt {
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

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.large)
    stack.append(DecisionFooter(card: card, phase: phase, isReadOnly: true).makeView(in: context))
    if card.isMirrored { stack.append(DecisionRequesterLine(card: card).makeView(in: context)) }
    for field in fields {
      if let value = values[field.key] {
        stack.append(
          contentLabel(field.title, font: context.font(.caption1), color: .secondaryText))
        stack.append(SubmittedAnswerText(values: answerStrings(value)).makeView(in: context))
      }
    }
    return stack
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
struct SubmittedAnswerText {
  let values: [String]

  func makeView(in context: NativeViewContext) -> NativeView {
    let parts = values.map(AnswerSessionTag.splitSubmitted).joined(separator: [.text(", ")])
    if !parts.contains(where: { if case .session = $0 { true } else { false } }) {
      return contentLabel(
        values.joined(separator: ", "), font: context.font(.callout), selectable: true)
    }
    let flow = FlowLayout(spacing: 0)
    for part in parts {
      switch part {
      case .text(let text):
        flow.addSubview(contentLabel(text, font: context.font(.callout), selectable: true))
      case .session(let id, let title, let subagent):
        let symbol = subagent ? "arrow.triangle.branch" : "bubble.left"
        if let open = context.conversationActions.openSession {
          let button = ContentAction("@\(title)", symbol: symbol, in: context) { open(id) }
          button.explain(subagent ? "Open subagent" : "Open session")
          flow.addSubview(button.named("answered-session-\(id)"))
        } else {
          flow.addSubview(contentCaption("@\(title)", symbol: symbol, in: context))
        }
      }
    }
    return flow
  }
}

struct AnsweredApprovalLine {
  let card: DecisionCard
  let phase: DecisionPhase

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.card, vertical: Theme.Spacing.medium))
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.large)
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(DecisionStateGlyph(card: card, phase: phase).makeView(in: context))
    if case .answered(let summary, _) = phase {
      let label = contentLabel(
        "\(summary) · \(DecisionSummary(card).plain)", font: context.font(.callout), lines: 1)
      label.lineBreakMode = .byTruncatingMiddle
      row.append(label, share: 1)
    }
    row.append(
      contentLabel("Waiting for the server", font: context.font(.caption1), color: .secondaryText))
    stack.append(row.named("\(context.decisionIDPrefix)decision-status-\(card.id)"))
    if card.isMirrored { stack.append(DecisionRequesterLine(card: card).makeView(in: context)) }
    return stack
  }
}
