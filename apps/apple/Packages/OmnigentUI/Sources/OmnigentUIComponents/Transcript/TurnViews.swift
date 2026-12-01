import SwiftUI

/// The per-turn fold of tool work, titled by its size ("4 steps"): closed in settled history,
/// open while live. How long the turn worked shows once, under its answer ("Worked for 2m"), and
/// the live turn's time in the working indicator ("Working · 12s"), so the fold never repeats
/// either; its tooltip still names the duration. The content sits behind a hairline guide.
struct WorkedFold: View {
  let items: [TranscriptItem]
  let isLive: Bool
  let duration: TimeInterval?
  let decorations: [String: MessageDecoration]

  // No choice follows the turn: open while live, closed once settled.
  @RowDisclosure private var disclosure
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.typeRamp) private var ramp

  private var disclosureKey: String { Self.disclosureKey(items: items) }
  private var isExpanded: Bool { disclosure.choice(disclosureKey) ?? isLive }

  private var title: String {
    Self.title(items: items)
  }

  /// Where the transcript's ``TranscriptDisclosures`` keeps the fold's choice: by its first
  /// item, which a fold drawn in an AppKit table cell shares.
  static func disclosureKey(items: [TranscriptItem]) -> String {
    "worked-\(items.first?.id ?? "")"
  }

  /// "4 steps": each tool call and each other item is one.
  static func title(items: [TranscriptItem]) -> String {
    let count = items.reduce(0) { total, item in
      if case .tools(_, let entries) = item { return total + max(entries.count, 1) }
      return total + 1
    }
    return count == 1 ? "1 step" : "\(count) steps"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      Button {
        disclosure.choose(!isExpanded, for: disclosureKey)
      } label: {
        HStack(spacing: Theme.Spacing.small) {
          Text(title)
          Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .accessibilityHidden(true)
        }
        .font(.system(size: ramp.body))
        .foregroundStyle(.secondary)
        .padding(.vertical, Theme.Spacing.extraSmall)
        .frame(minHeight: Theme.Control.target)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .hoverHighlight()
      .help(duration.map(TurnElapsed.worked) ?? "")
      .accessibilityLabel(title)
      .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
      .accessibilityIdentifier("worked-fold-\(items.first?.id ?? "empty")")
      // A hairline as wide as the column sets the work apart from the answer under it.
      Divider()
      if isExpanded {
        WorkedFoldItems(items: items, decorations: decorations)
          .transition(.reveal)
      }
    }
    // A fold the turn opens or closes moves the same way as one that was clicked.
    .animation(reduceMotion ? nil : Theme.Motion.disclosure, value: isExpanded)
  }
}

struct WorkedFoldItems: View {
  let items: [TranscriptItem]
  let decorations: [String: MessageDecoration]

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
      ForEach(items) { item in
        TranscriptItemView(item: item, decorations: decorations)
      }
    }
    .padding(.leading, Theme.Spacing.medium)
    .overlay(alignment: .leading) {
      Rectangle().fill(.separator).frame(width: 1)
    }
  }
}

struct TranscriptItemView: View {
  let item: TranscriptItem
  let decorations: [String: MessageDecoration]

  var body: some View {
    switch item {
    case .message(let row):
      MessageRowView(row: row, decoration: decorations[row.id] ?? MessageDecoration())
    case .toolFragment(let fragment): ToolRunFragmentView(fragment: fragment)
    case .tools(_, let entries): ToolGroupView(entries: entries)
    case .activity(let row): ActivityRowView(row: row)
    }
  }
}

/// The live turn's one working line: typing dots and "Working · 12s", or the blocked-state text.
/// Otto stays in empty states; a mascot is not a spinner.
struct WorkingIndicator: View {
  static let identifier = "transcript-working"
  let isBlocked: Bool
  /// When the turn started; `nil` shows "Working" without a time.
  var startedAt: Date?

  var body: some View {
    Group {
      if isBlocked {
        TurnStatusRow {
          Image(systemName: "hand.raised.fill").foregroundStyle(Theme.attention)
            .accessibilityHidden(true)
        } label: {
          Text("Waiting for your response to the request below.")
        }
      } else {
        TurnStatusRow {
          TypingIndicator()
        } label: {
          ElapsedTimeline(start: startedAt) { now in
            Text(TurnElapsed.label(since: startedAt, now: now)).monospacedDigit()
          }
        }
      }
    }
    .frame(minHeight: Theme.Control.target)
    .accessibilityIdentifier(Self.identifier)
  }
}

extension View {
  func transcriptPlanBar(_ section: EventSection?) -> some View {
    safeAreaBar(edge: .top, spacing: 0) {
      if let section, !section.details.isEmpty {
        PlanCard(section: section)
          .transcriptColumn()
          .padding(.top, Theme.Spacing.small)
      } else {
        // An empty conditional can consume the full available safe area.
        Color.clear.frame(height: 0)
      }
    }
  }
}

/// The plan card pinned above the transcript: "Plan (x/y)", collapsed until opened, scrolling
/// past 150pt.
struct PlanCard: View {
  let section: EventSection
  @RowDisclosure private var disclosure
  private var disclosureKey: String { "plan-\(section.id)" }
  private var isExpanded: Bool {
    get { disclosure.choice(disclosureKey) ?? false }
    nonmutating set { disclosure.choose(newValue, for: disclosureKey) }
  }

  var body: some View {
    let todos = SectionReading.todos(section)
    let done = todos.count { $0.state == .completed }
    DisclosureGroup(isExpanded: disclosure.binding(disclosureKey)) {
      BoundedScrollView(maxHeight: 150) {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
          ForEach(todos) { TodoRow(todo: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.Spacing.small)
      }
    } label: {
      Label("Plan (\(done)/\(todos.count))", systemImage: "checklist")
        .font(Theme.Typography.label)
    }
    .padding(.horizontal, Theme.Spacing.medium)
    .padding(.vertical, Theme.Spacing.small)
    .cardSurface(cornerRadius: Theme.Radius.large)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("plan-card")
  }
}

/// Pending decisions inline at the pending point of the transcript. While a card is on screen
/// it is the request's one answering surface and the dock only names it. Drafts are shared with
/// the dock.
struct InlineDecisions: View {
  let state: ConversationViewState
  let actions: ConversationActions
  @Environment(DecisionDrafts.self) private var sharedDrafts: DecisionDrafts?
  @State private var localDrafts = DecisionDrafts()

  private var drafts: DecisionDrafts { sharedDrafts ?? localDrafts }

  var body: some View {
    // Every unanswered request, a sub-agent's mirrored ones included.
    ForEach(state.decisions.filter { !$0.answered }) { card in
      DecisionCardView(
        card: card, phase: state.phase(of: card), isReadOnly: state.header.readOnly,
        respond: actions.respond.map { respond in { respond(card, $0) } },
        validate: actions.validateForm.map { validate in { validate(card, $0) } },
        draft: drafts.binding(card.id)
      )
      .reportsInlineDecision(card.id, showsApprove: true)
      .probesRowHeight("inline-\(card.id)")
      .id("inline-\(card.id)")
    }
  }
}

/// Form drafts per decision card, shared by the inline cards and the dock.
@Observable
final class DecisionDrafts {
  var drafts: [String: FormDraft] = [:]

  func binding(_ id: String) -> Binding<FormDraft> {
    Binding(get: { self.drafts[id, default: FormDraft()] }, set: { self.drafts[id] = $0 })
  }
}
