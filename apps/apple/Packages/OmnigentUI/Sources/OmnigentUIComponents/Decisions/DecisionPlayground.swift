import Foundation
import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension PreviewData {
  /// A Claude tool approval with the tool input as its payload; a decline can carry a reply.
  static let claudeBash = card(
    "elic_bash",
    detail: """
      Claude wants to call **Bash**

      Bash({"command": "rm -rf .build && swift test --parallel", "description": "Clean build, then run the tests"})
      """,
    permissions: PermissionOptions(rememberLabel: "Bash"), acceptsFeedback: true)

  /// A single-file edit, simple enough to answer from the dock's compact row.
  static let singleEdit = card(
    "elic_edit", detail: "Claude wants to edit one file.",
    permissions: PermissionOptions(
      allowAllEdits: true,
      files: [
        DecisionFileChange(
          path: "apps/apple/Packages/OmnigentUI/README.md", added: 4, removed: 1, kind: .modify)
      ]),
    acceptsFeedback: true)

  /// A Claude edit deep in the tree with long lines: basename first, 13 pt wrapped code and the
  /// full-screen review on a phone.
  static let longEdit = card(
    "elic_long_edit",
    detail: #"""
      Claude wants to call **Edit**

      Edit({"file_path": "apps/apple/Packages/OmnigentUI/Sources/OmnigentUIComponents/SessionList/SessionRow.swift", "old_string": "      Text(session.title).font(.body).lineLimit(1)\n      ProgressView().controlSize(.mini)\n      Spacer()", "new_string": "      Text(session.title).font(Theme.Typography.label).lineLimit(1).truncationMode(.middle)\n      if session.status == .running { RunningDot(isAnimating: isWindowActive) }\n      Spacer(minLength: Theme.Spacing.small)\n      NeedsYouCapsule(count: session.pendingDecisions)"})
      """#,
    permissions: PermissionOptions(rememberLabel: "Edit"), acceptsFeedback: true)

  /// The requests the decision playground and the dock captures use, in arrival order.
  static let dockDecisions = [codexCommand, approval, claudeBash, choice, planReview, form]
}

/// The decisions playground: v2 cards, the dock compact and expanded, and the iPhone layout.
/// `OMNIGENT_PLAYGROUND_DECISIONS=cards|dock|phone` picks the first page.
@Observable final class DecisionPlayground {
  enum Page: String, CaseIterable, Identifiable {
    case cards
    case dock
    case phone

    var id: Self { self }

    var title: String {
      switch self {
      case .cards: "Cards"
      case .dock: "Dock"
      case .phone: "iPhone"
      }
    }
  }

  private var page =
    ProcessInfo.processInfo.environment["OMNIGENT_PLAYGROUND_DECISIONS"].flatMap(Page.init)
    ?? .cards
  private var conversation = DecisionPlayground.conversation
  private var draft = ""
  private var drafts = DecisionPlayground.seededDrafts()

  /// The Claude tool card starts with "Tell the agent instead" open and a reply typed.
  private static func seededDrafts() -> DecisionDrafts {
    let drafts = DecisionDrafts()
    var draft = FormDraft()
    draft.feedback = "Run only the auth tests, without cleaning."
    draft.isComposingFeedback = true
    drafts.drafts["cards-\(PreviewData.claudeBash.id)"] = draft
    return drafts
  }

  private static var conversation: ConversationViewState {
    var state = PreviewData.shellConversation
    state.header.status = .needsResponse
    state.decisions = PreviewData.dockDecisions
    return state
  }

  func makeView(in values: NativeViewContext) -> NativeView {
    let context = values.setting(\.decisionDrafts, drafts)
    let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium))
    stack.backdrop = ThemeBackdrop(.canvas, in: context)
    let pages = NativeValue<Int>(
      get: { [self] in Page.allCases.firstIndex(of: page) ?? 0 },
      set: { [self] index in
        if Page.allCases.indices.contains(index) { page = Page.allCases[index] }
      })
    let picker = ContentSegments(
      "Page", labels: Page.allCases.map(\.title), selection: pages, in: context)
    stack.append(NativeStack(alignment: .center, views: [picker.named("decision-playground-page")]))
    stack.append(contentDivider())
    stack.append(
      ObservedContent { [self] in
        switch page {
        case .cards: cards(in: context)
        case .dock: dock(in: context)
        case .phone: phone(in: context.setting(\.layoutWidth, .compact))
        }
      }, share: 1)
    return stack
  }

  private var binding: NativeValue<String> {
    NativeValue(get: { [self] in draft }, set: { [self] in draft = $0 })
  }

  private var actions: ConversationActions {
    ConversationActions(
      respond: { [self] card, response in
        conversation.decisionPhases[card.id] = .answered(summary: response.summary)
        conversation.revision += 1
      }, validateForm: PreviewData.validate)
  }

  private static var composer: ComposerViewState {
    var composer = PreviewData.idleSessionComposer
    composer.placeholder = "Respond to the pending request above to continue"
    return composer
  }

  private func cards(in context: NativeViewContext) -> NativeView {
    let grid = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraLarge,
      insets: .init(Theme.Spacing.extraLarge), alignment: .start)
    let first = NativeStack(spacing: Theme.Spacing.large)
    let second = NativeStack(spacing: Theme.Spacing.large)
    func card(_ card: DecisionCard, key: String = "", phase: DecisionPhase = .pending) -> NativeView
    {
      DecisionCardView(
        card: card, phase: phase, isReadOnly: false,
        context: card.permissions.command == nil ? "Claude Code" : "Codex",
        respond: { _ in }, validate: { PreviewData.validate(card, $0) },
        draft: drafts.binding("cards-\(card.id)\(key)")
      )
      .makeView(
        in: context.decisionApproveShortcut(card.id == PreviewData.codexCommand.id ? card.id : nil))
    }
    for example in [
      PreviewData.codexCommand, PreviewData.approval, PreviewData.claudeBash,
      PreviewData.antigravity,
    ] {
      first.append(card(example))
    }
    second.append(card(PreviewData.planReview))
    second.append(card(PreviewData.choice))
    second.append(
      card(
        PreviewData.singleEdit, key: "failed",
        phase: .failed(message: "The host is offline. Reconnect and try again.")))
    second.append(
      card(PreviewData.codexCommand, key: "answered", phase: .answered(summary: "Approved")))
    for example in [PreviewData.claudeBash, PreviewData.codexCommand] {
      second.append(
        DecisionCardView(card: example, style: .compact, respond: { _ in }).makeView(in: context))
    }
    grid.append(first, share: 1)
    grid.append(second, share: 1)
    return NativeScrollPane(content: grid)
  }

  private func dock(in context: NativeViewContext) -> NativeView {
    let grid = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraLarge,
      insets: .init(Theme.Spacing.extraLarge), alignment: .fill)
    for expanded in [false, true] {
      let column = NativeStack(spacing: Theme.Spacing.small)
      column.append(
        contentLabel(
          expanded ? "Expanded" : "Compact", font: context.font(.headline), color: .secondaryText))
      column.appendSpace()
      column.append(
        DecisionDock(state: conversation, actions: actions)
          .makeView(in: context.setting(\.decisionDockStartsExpanded, expanded)))
      column.append(
        ComposerView(draft: binding, state: Self.composer, actions: ComposerActions(send: {}))
          .makeView(in: context))
      grid.append(column, share: 1)
    }
    return grid
  }

  private func phone(in context: NativeViewContext) -> NativeView {
    let grid = NativeStack(.horizontal, spacing: Theme.Spacing.extraLarge)
    let pages = [
      ConversationScreen(
        state: conversation, composer: Self.composer, draft: binding,
        showsInspector: .constant(false), actions: actions,
        composerActions: ComposerActions(send: {})
      ).makeView(in: context),
      DecisionReviewScreen(
        card: PreviewData.longEdit, phase: .pending, isReadOnly: false, context: "Claude Code",
        respond: { _ in }, validate: nil, draft: drafts.binding("review"), close: {}
      ).makeView(in: context),
      DecisionSheet(
        state: conversation, actions: actions, path: .constant([PreviewData.form.id]),
        close: {}
      ).makeView(in: context),
    ]
    for page in pages {
      let frame = NativeStack(insets: .init(8))
      frame.backdrop = ThemeBackdrop(.card(stroke: .border), in: context, radius: 36)
      frame.append(page, share: 1)
      grid.append(SizedContent(frame, width: 390, height: 820))
    }
    return NativeScrollPane(content: grid, axis: .horizontal)
  }
}
