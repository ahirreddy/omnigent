import Foundation
import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct WorkedFold {
  let items: [TranscriptItem]
  let isLive: Bool
  let duration: TimeInterval?
  let decorations: [String: MessageDecoration]

  // No choice follows the turn: open while live, closed once settled.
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

  func makeView(in context: NativeViewContext) -> NativeView {
    let disclosure = RowDisclosure(context)
    let key = Self.disclosureKey(items: items)
    return ObservedContent {
      let expanded = disclosure.isExpanded(key, default: isLive)
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
      let button = ContentAction(
        Self.title(items: items), symbol: expanded ? "chevron.down" : "chevron.right", in: context
      ) {
        disclosure.choose(!expanded, for: key)
      }
      button.identify("worked-fold-\(items.first?.id ?? "empty")")
      button.explain(duration.map(TurnElapsed.worked))
      let height: CGFloat
      #if os(macOS)
        let font = NSFont.systemFont(ofSize: context.typeRamp.body)
        button.font = font
        height = TranscriptTableFoldButton.controlHeight(font: font)
        button.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
        button.imagePosition = .imageTrailing
        button.contentTintColor = .secondaryText
      #else
        height = Theme.Control.target
        button.accessibilityValue = expanded ? "Expanded" : "Collapsed"
        button.configuration?.imagePlacement = .trailing
        button.tintColor = .secondaryText
      #endif
      let header = NativeStack(.horizontal, alignment: .center, views: [button])
      header.appendSpace()
      stack.append(header, fixed: height)
      stack.append(contentDivider(), fixed: 1)
      if expanded {
        stack.append(WorkedFoldItems(items: items, decorations: decorations).makeView(in: context))
      }
      return stack
    }
  }
}

struct WorkedFoldItems {
  let items: [TranscriptItem]
  let decorations: [String: MessageDecoration]

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    for item in items {
      stack.append(TranscriptItemView(item: item, decorations: decorations).makeView(in: context))
    }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium - 1)
    row.append(contentDivider(vertical: true), fixed: 1)
    row.append(stack, share: 1)
    return row
  }
}

struct TranscriptItemView {
  let item: TranscriptItem
  let decorations: [String: MessageDecoration]

  func makeView(in context: NativeViewContext) -> NativeView {
    switch item {
    case .message(let row):
      MessageRowView(row: row, decoration: decorations[row.id] ?? MessageDecoration()).makeView(
        in: context)
    case .toolFragment(let fragment): ToolRunFragmentView(fragment: fragment).makeView(in: context)
    case .tools(_, let entries): ToolGroupView(entries: entries).makeView(in: context)
    case .activity(let row): ActivityRowView(row: row).makeView(in: context)
    }
  }
}

struct WorkingIndicator {
  static let identifier = "transcript-working"
  let isBlocked: Bool
  var startedAt: Date?

  func makeView(in context: NativeViewContext) -> NativeView {
    let row: NativeView
    if isBlocked {
      row = TurnStatusRow.make(
        glyph: contentIcon("hand.raised.fill", color: Theme.attention.resolve(in: context)),
        label: contentLabel(
          "Waiting for your response to the request below.", font: context.font(.callout),
          color: .secondaryText))
    } else {
      let timer = ElapsedTimeline(start: startedAt, font: context.font(.callout)) { now in
        TurnElapsed.label(since: startedAt, now: now)
      }
      row = TurnStatusRow.make(glyph: TypingIndicator.makeView(in: context), label: timer)
    }
    return row.named(Self.identifier)
  }
}

struct PlanCard {
  let section: EventSection
  static func disclosureKey(_ section: EventSection) -> String { "plan-\(section.id)" }
  private var disclosureKey: String { Self.disclosureKey(section) }
  #if os(macOS)
    private typealias NativeCard = MacPlanCard
  #else
    private typealias NativeCard = MobilePlanCard
  #endif

  private final class PinnedCard: NativeSlot {
    let observation = NativeObservation()
    let fallback = TranscriptDisclosures()
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let card = PinnedCard(frame: .zero)
    update(card, in: context)
    return card
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let card = view as? PinnedCard else { return }
    let store = context.transcriptDisclosures ?? card.fallback
    let disclosure = RowDisclosure(context.setting(\.transcriptDisclosures, store))
    card.observation.bind {
      disclosure.isExpanded(disclosureKey)
    } update: { [weak card] expanded in
      let model = NativeCard(section: section, expanded: expanded) {
        disclosure.choose($0, for: disclosureKey)
      }
      card?.mount(model, in: context)
    }
  }
}

struct InlineDecisions {
  let state: ConversationViewState
  let actions: ConversationActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.row)
    let drafts = context.decisionDrafts ?? DecisionDrafts()
    for card in state.decisions where !card.answered {
      let view = DecisionCardView(
        card: card, phase: state.phase(of: card), isReadOnly: state.header.readOnly,
        respond: actions.respond.map { respond in { respond(card, $0) } },
        validate: actions.validateForm.map { validate in { validate(card, $0) } },
        draft: drafts.binding(card.id)
      ).makeView(in: context)
      stack.append(
        InlineDecisionReporter(view, id: card.id, showsApprove: true, in: context).named(
          "inline-\(card.id)"))
    }
    return stack
  }
}

extension NativeViewContext {
  private enum DraftsKey: NativeContextKey {
    static let defaultValue: DecisionDrafts? = nil
  }
  var decisionDrafts: DecisionDrafts? {
    get { self[DraftsKey.self] }
    set { self[DraftsKey.self] = newValue }
  }
}

/// Form drafts per decision card, shared by the inline cards and the dock.
@Observable
final class DecisionDrafts {
  var drafts: [String: FormDraft] = [:]

  func binding(_ id: String) -> NativeValue<FormDraft> {
    NativeValue(get: { self.drafts[id, default: FormDraft()] }, set: { self.drafts[id] = $0 })
  }
}
