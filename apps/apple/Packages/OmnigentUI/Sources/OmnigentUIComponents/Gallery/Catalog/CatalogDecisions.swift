import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Decisions: every card kind, every phase, the dock, the iPhone sheet and summary rows.
enum DecisionCatalog {
  static var entries: [CatalogEntry] {
    [
      .component(
        .decisions, "card-kinds", "Decision Card",
        summary: "Every request kind the agent can raise, pending and answerable.",
        systemImage: "hand.raised", canvas: .column(width: 640),
        keywords: ["approval", "permission", "question", "form", "plan", "command"],
        states: kinds.map { kind in
          CatalogState(kind.id, kind.title) {
            DecisionSample(card: kind.value).makeView(in: $0.environment)
          }
        },
        live: { DecisionPlayground().makeView(in: $0.environment) }),
      .component(
        .decisions, "card-phases", "Decision Card Phases",
        summary:
          "One request through its lifecycle: pending, sending, failed, answered, read only.",
        systemImage: "checklist", canvas: .column(width: 640),
        keywords: ["sending", "failed", "answered", "read only", "disabled"],
        states: [
          CatalogState("pending", "Pending") {
            DecisionSample(card: PreviewData.approval).makeView(in: $0.environment)
          },
          CatalogState("feedback", "Tell the agent instead", note: "The reply field is open.") {
            DecisionSample(card: PreviewData.claudeBash, draft: DecisionSamples.feedbackDraft)
              .makeView(in: $0.environment)
          },
          CatalogState("resolving", "Sending") {
            DecisionSample(card: PreviewData.approval, phase: .resolving).makeView(
              in: $0.environment)
          },
          CatalogState("failed", "Send failed") {
            DecisionSample(
              card: PreviewData.approval,
              phase: .failed(message: "Could not send your response: the server returned 503.")
            ).makeView(in: $0.environment)
          },
          CatalogState("answered", "Answered") {
            DecisionSample(card: PreviewData.approval, phase: .answered(summary: "Approved"))
              .makeView(in: $0.environment)
          },
          CatalogState("read-only", "Read only", note: "A viewer of a shared session.") {
            DecisionSample(card: PreviewData.codexCommand, isReadOnly: true).makeView(
              in: $0.environment)
          },
          CatalogState("compact", "Compact rows") { context in
            let rows = [PreviewData.claudeBash, PreviewData.codexCommand, PreviewData.choice]
            return catalogStack(
              rows.map { card in
                DecisionCardView(card: card, style: .compact, context: "Codex", respond: { _ in })
                  .makeView(in: context.environment)
              }, spacing: Theme.Spacing.medium)
          },
        ]),
      .component(
        .decisions, "dock", "Decision Dock",
        summary: "Requests docked above the composer, compact and expanded.",
        systemImage: "rectangle.bottomthird.inset.filled", canvas: .fixed(width: 660, height: 620),
        keywords: ["dock", "queue", "pending"],
        states: [
          dock("one", "One request", decisions: [PreviewData.singleEdit], expanded: false),
          dock(
            "compact", "Several, compact", decisions: PreviewData.dockDecisions, expanded: false),
          dock(
            "expanded", "Several, expanded", decisions: PreviewData.dockDecisions, expanded: true),
        ]),
      .component(
        .decisions, "sheet", "Decision Sheet",
        summary: "The iPhone sheet a substantial request opens from the dock.",
        systemImage: "rectangle.portrait.bottomhalf.inset.filled",
        canvas: .fixed(width: 390, height: 760), keywords: ["iphone", "sheet"],
        states: [
          sheet("list", "Request list", path: []),
          sheet("form", "Form request", path: [PreviewData.form.id]),
          sheet("command", "Command request", path: [PreviewData.codexCommand.id]),
          CatalogState(
            "review", "Full-screen review",
            note: "A large payload on a phone: basename first, 13 pt code, Wrap lines."
          ) { DecisionReviewSample().makeView(in: $0.environment) },
        ]),
      .component(
        .decisions, "summary-row", "Summary Row",
        summary: "One request in one line, answerable in place when the payload fits.",
        systemImage: "text.line.first.and.arrowtriangle.forward", canvas: .column(width: 640),
        keywords: ["row", "review"],
        states: [
          CatalogState("answerable", "Answerable") {
            SummaryRowSample(showsActions: true).makeView(in: $0.environment)
          },
          CatalogState("review", "Review only") {
            SummaryRowSample(showsActions: false).makeView(in: $0.environment)
          },
        ]),
    ]
  }

  static let kinds: [CatalogSampleItem<DecisionCard>] = [
    CatalogSampleItem("codex-command", "Codex command", PreviewData.codexCommand),
    CatalogSampleItem("approval", "File edits", PreviewData.approval),
    CatalogSampleItem("claude-tool", "Claude tool", PreviewData.claudeBash),
    CatalogSampleItem("single-edit", "Single edit", PreviewData.singleEdit),
    CatalogSampleItem("long-edit", "Long edit", PreviewData.longEdit),
    CatalogSampleItem("antigravity", "Antigravity", PreviewData.antigravity),
    CatalogSampleItem("plan", "Plan review", PreviewData.planReview),
    CatalogSampleItem("plan-modes", "Plan review with modes", PreviewData.planReviewModes),
    CatalogSampleItem("claude-question", "Claude questions", PreviewData.claudeQuestion),
    CatalogSampleItem("claude-suggestion", "Claude suggestion", PreviewData.claudeSuggestion),
    CatalogSampleItem("choice", "Choice", PreviewData.choice),
    CatalogSampleItem("form", "Form", PreviewData.form),
    CatalogSampleItem("external-page", "Page to complete", PreviewData.externalPage),
    CatalogSampleItem("unsupported", "Unsupported", PreviewData.unsupported),
  ]

  private static func dock(
    _ id: String, _ title: String, decisions: [DecisionCard], expanded: Bool
  ) -> CatalogState {
    CatalogState(id, title) {
      DockSample(decisions: decisions).makeView(
        in: $0.environment.setting(\.decisionDockStartsExpanded, expanded))
    }
  }

  private static func sheet(_ id: String, _ title: String, path: [String]) -> CatalogState {
    CatalogState(id, title) {
      DecisionSheet(
        state: DecisionSamples.conversation(PreviewData.dockDecisions),
        actions: GalleryActions.conversation, path: .local(path), close: {}
      ).makeView(in: $0.environment)
    }
  }
}

enum DecisionSamples {
  static var feedbackDraft: FormDraft {
    var draft = FormDraft()
    draft.feedback = "Run only the auth tests, without cleaning."
    draft.isComposingFeedback = true
    return draft
  }

  /// The sample conversation waiting on `decisions`.
  static func conversation(_ decisions: [DecisionCard]) -> ConversationViewState {
    var state = PreviewData.shellConversation
    state.header.status = .needsResponse
    state.decisions = decisions
    return state
  }

  static var composer: ComposerViewState {
    var composer = PreviewData.idleSessionComposer
    composer.placeholder = "Respond to the pending request above to continue"
    return composer
  }
}

/// A card with its own draft, so the reply field and form fields can be typed into.
private struct DecisionSample {
  let card: DecisionCard
  var phase: DecisionPhase = .pending
  var isReadOnly = false
  var draft = FormDraft()

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = DecisionCardView(
      card: card, phase: phase, isReadOnly: isReadOnly,
      context: card.permissions.command == nil ? "Claude Code" : "Codex",
      respond: isReadOnly ? nil : { _ in }, validate: { PreviewData.validate(card, $0) },
      draft: .local(draft))
    return catalogStack([view.makeView(in: context)])
  }
}

private struct DockSample {
  let decisions: [DecisionCard]

  func makeView(in context: NativeViewContext) -> NativeView {
    let column = NativeStack()
    column.appendSpace()
    let dock = DecisionDock(
      state: DecisionSamples.conversation(decisions), actions: GalleryActions.conversation)
    column.append(dock.makeView(in: context))
    let composer = ComposerView(
      draft: .local(""), state: DecisionSamples.composer, actions: GalleryActions.composer)
    column.append(composer.makeView(in: context))
    return column
  }
}

private struct DecisionReviewSample {
  func makeView(in context: NativeViewContext) -> NativeView {
    DecisionReviewScreen(
      card: PreviewData.longEdit, phase: .pending, isReadOnly: false, context: "Claude Code",
      respond: { _ in }, validate: nil, draft: .local(FormDraft()), close: {}
    )
    .makeView(in: context.setting(\.layoutWidth, .compact))
  }
}

private struct SummaryRowSample {
  let showsActions: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    catalogStack(
      PreviewData.dockDecisions.map { card in
        DecisionSummaryRow(
          card: card, phase: .pending, context: "Codex · Auth refresh", canRespond: true,
          showsActions: showsActions, act: { _ in }, open: {}
        ).makeView(in: context)
      }, spacing: Theme.Spacing.small)
  }
}
