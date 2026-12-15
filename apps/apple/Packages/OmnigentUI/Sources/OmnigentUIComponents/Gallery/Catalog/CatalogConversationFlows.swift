import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Flows inside a session: starting one, answering requests, sub-agents and steering.
enum ConversationFlowCatalog {
  static var entries: [CatalogEntry] {
    [
      .flow(
        .newSession, "new-session", "New Session to Finished",
        summary: "Start a session: pick the agent and model, send, watch it stream, see it finish.",
        systemImage: "plus.bubble", keywords: ["start", "send", "streaming", "finished"],
        script: newSession,
        live: { context in CatalogScenarioPage(.newSession, context: context).makeView() }),
      .flow(
        .decisions, "approval", "Approval",
        summary:
          "A request arrives, you review it, then approve, reject or tell the agent instead.",
        systemImage: "hand.raised", keywords: ["approve", "reject", "feedback", "dock"],
        script: approval, live: { DecisionPlayground().makeView(in: $0.environment) }),
      .flow(
        .transcript, "subagent", "Sub-agent Blocks",
        summary: "A child agent needs approval; you answer from the parent and open the child.",
        systemImage: "arrow.triangle.branch", keywords: ["child", "parent", "blocked"],
        script: subagent, live: { SubagentPlayground().makeView(in: $0.environment) }),
      .flow(
        .composer, "queue-steer-stop", "Queue, Steer and Stop",
        summary: "Typing while the agent works: steer now, queue for later, or stop the turn.",
        systemImage: "list.number", keywords: ["queue", "steer", "stop", "interrupt"],
        script: steering, live: { ComposerPlayground().makeView(in: $0.environment) }),
    ]
  }

  // MARK: New session

  typealias Step<Model> = CatalogFlowScript<Model>.Step

  static var newSession: CatalogFlowScript<PlaygroundModel> {
    CatalogFlowScript(
      initial: { context in PlaygroundModel(scenario: .newSession, preferences: context.preferences)
      },
      steps: [
        Step("page", "New session page", note: "Command-N or New Session opens the start page."),
        Step("agent", "Pick the agent", note: "The agent menu in the start composer.") { model in
          let agents = model.startComposer.configuration?.harnessChoices ?? []
          model.startComposer.configuration?.selectedAgentId = agents.last?.id
        },
        Step("model", "Pick the model", note: "The model menu sits beside the agent.") { model in
          let models = model.startComposer.configuration?.modelOptions ?? []
          model.startActions.selectModel?(models.last?.id)
        },
        Step(
          "draft", "Type the first message", note: "Return sends; Shift-Return adds a line."
        ) { model in
          model.startDraft = "Add a retry budget to the SSE reconnect and test it"
        },
        Step("send", "Send", note: "The session opens and the first turn starts.") { model in
          model.startActions.send()
        },
        Step("streaming", "Streaming", note: "Output streams in; Stop is in reach.") { model in
          FlowSamples.stream(model, text: FlowSamples.partialReply)
        },
        Step("finished", "Finished", note: "The turn ends; the composer is ready again.") { model in
          FlowSamples.stream(model, text: FlowSamples.fullReply)
          PageSamples.finish(model)
        },
      ],
      render: { model, context in
        CatalogShell(model: model.wrappedValue, screen: context.screen).makeView(
          in: context.environment)
      })
  }

  // MARK: Approval

  static var approval: CatalogFlowScript<DecisionFlowModel> {
    let card = PreviewData.claudeBash
    return CatalogFlowScript(
      initial: { _ in DecisionFlowModel() },
      steps: [
        Step("working", "The agent is working", note: "A normal running turn."),
        Step(
          "arrives", "A request arrives",
          note:
            "The card shows in the transcript; the dock names it in one line while it is on screen."
        ) { model in model.receive(card) },
        Step(
          "review", "Review",
          note: "Scrolled away, the dock answers it; Review (or Return) opens the whole request."
        ) { model in
          model.isDockExpanded = true
        },
        Step(
          "approve", "Approve", note: "Command-Return approves; the turn continues.",
          branchesFrom: "review"
        ) { model in model.respond(card, .approve) },
        Step(
          "reject", "Reject", note: "The agent is told no and stops this action.",
          branchesFrom: "review"
        ) { model in model.respond(card, .decline) },
        Step(
          "tell", "Tell the agent instead", note: "The reply goes to the agent with the rejection.",
          branchesFrom: "review"
        ) { model in model.drafts.drafts[card.id] = DecisionSamples.feedbackDraft },
        Step("tell-sent", "Reply sent", note: "The agent reads the reply and adjusts.") { model in
          model.respond(
            card, .declineWithFeedback(feedback: DecisionSamples.feedbackDraft.feedback))
        },
      ],
      render: { model, context in DecisionFlowScreen(model: model).makeView(in: context.environment)
      })
  }

  // MARK: Sub-agent

  static var subagent: CatalogFlowScript<SubagentFlowModel> {
    let card = PreviewData.subagentCommand
    return CatalogFlowScript(
      initial: { _ in SubagentFlowModel() },
      steps: [
        Step("running", "Children running", note: "Three sub-agents work for the parent."),
        Step(
          "blocked", "A child blocks",
          note: "The migration check needs approval; the composer's count shows Needs you."
        ) { model in model.parent = PreviewData.subagentConversation },
        Step("answer", "Answer from the parent", note: "Approve in the parent's chat.") { model in
          model.respond(card, .approve)
        },
        Step("open-child", "Open the child", note: "The child's transcript routes back.") { model in
          model.open("sess_c1")
        },
        Step("back", "Back to the parent", note: "The banner returns to the parent.") { model in
          model.open(PreviewData.sessionID)
        },
      ],
      render: { model, context in SubagentFlowScreen(model: model).makeView(in: context.environment)
      })
  }

  // MARK: Queue, steer and stop

  static var steering: CatalogFlowScript<SteeringFlowModel> {
    CatalogFlowScript(
      initial: { _ in SteeringFlowModel() },
      steps: [
        Step("running", "The agent is working", note: "Stop is always in reach while it runs."),
        Step(
          "typed", "Type while it works",
          note: "The placeholder and Send say what a send does: steer now."
        ) { model in model.draft = "Also cover the expiry edge case" },
        Step("steer", "Send steers", note: "Return sends into the running turn.") { model in
          model.steer()
        },
        Step(
          "queue", "Queue instead",
          note: "Option-Command-Return (or Send's menu) queues it after this turn."
        ) { model in
          model.draft = "Then update the changelog"
          model.queueDraft()
        },
        Step("queue-more", "Queue another", note: "Queued messages keep their order.") { model in
          model.draft = "And open a pull request"
          model.queueDraft()
        },
        Step("stop", "Stop", note: "Esc or Stop ends the turn; the queue waits.") { model in
          model.stop()
        },
        Step("send-queued", "Send a queued message now", note: "From the queue's menu.") { model in
          if let first = model.composer.queue.first { model.sendNow(first) }
        },
      ],
      render: { model, context in SteeringFlowScreen(model: model).makeView(in: context.environment)
      })
  }
}

/// The approval flow's state: the conversation, the composer and the dock's drafts.
struct DecisionFlowModel {
  var conversation = FlowSamples.working
  var composer = PreviewData.sessionComposer
  var isDockExpanded = false
  /// Shared with the dock, so a step can open the reply field.
  let drafts = DecisionDrafts()

  mutating func receive(_ card: DecisionCard) {
    conversation.decisions = [card]
    conversation.header.status = .needsResponse
    conversation.revision += 1
    composer = DecisionSamples.composer
  }

  mutating func respond(_ card: DecisionCard, _ response: DecisionResponse) {
    conversation.decisionPhases[card.id] = .answered(summary: response.summary)
    conversation.header.status = .running
    conversation.revision += 1
    composer = PreviewData.sessionComposer
  }
}

/// The conversation as the session page lays it out: transcript, dock and composer, sharing
/// the flow's drafts.
private struct DecisionFlowScreen {
  @NativeValue var model: DecisionFlowModel
  func makeView(in context: NativeViewContext) -> NativeView {
    var values = context
    values.decisionDrafts = model.drafts
    values.decisionSurfaces = DecisionSurfaces()
    values.decisionDockStartsExpanded = model.isDockExpanded
    let column = NativeStack()
    let draft = NativeValue.local("")
    column.append(
      CatalogRegion { current in
        let view = TranscriptView(state: model.conversation, actions: actions)
        if let current {
          view.update(current, in: values)
          return current
        }
        return view.makeView(in: values)
      }, share: 1)
    column.append(
      CatalogRegion { current in
        let dock = DecisionDock(state: model.conversation, actions: actions)
        if let current {
          dock.update(current, in: values)
          return current
        }
        return dock.makeView(in: values)
      })
    column.append(
      CatalogRegion { current in
        let composer = ComposerView(
          draft: draft, state: model.composer, actions: GalleryActions.composer)
        if let current {
          composer.update(current, in: values)
          return current
        }
        return composer.makeView(in: values)
      })
    return column.catalogNavigationBar(model.conversation.header.title, in: values)
  }

  private var actions: ConversationActions {
    ConversationActions(
      respond: { card, response in model.respond(card, response) },
      validateForm: PreviewData.validate)
  }
}

/// The sub-agent flow's state: the parent and, when opened, a child.
struct SubagentFlowModel {
  var parent = Self.running
  var child: ConversationViewState?

  /// The parent before the child blocks: no mirrored request yet.
  static var running: ConversationViewState {
    var state = PreviewData.subagentConversation
    state.decisions = []
    return state
  }

  mutating func respond(_ card: DecisionCard, _ response: DecisionResponse) {
    parent.decisionPhases[card.id] = .answered(summary: response.summary)
    if let index = parent.sections.firstIndex(where: { $0.sessionId == card.targetSessionId }) {
      let section = parent.sections[index]
      parent.sections[index] = PreviewData.childSection(
        card.targetSessionId, title: section.title, state: .working, agent: "Codex",
        goal: section.details.first { $0.id == "goal" }?.text,
        activity: "Running the migration check", startedAgo: 150)
    }
    parent.revision += 1
  }

  mutating func open(_ id: String) {
    guard id != parent.header.id,
      let section = parent.sections.first(where: { $0.sessionId == id })
    else {
      child = nil
      return
    }
    var state = PreviewData.childConversation
    state.header.id = id
    state.header.title = section.title
    child = state
  }
}

private struct SubagentFlowScreen {
  @NativeValue var model: SubagentFlowModel
  func makeView(in context: NativeViewContext) -> NativeView {
    let draft = NativeValue.local("")
    return ObservedContent {
      let state = model.child ?? model.parent
      let screen = ConversationScreen(
        state: state, composer: PreviewData.composer(counting: state), draft: draft,
        showsInspector: .constant(false), actions: actions, composerActions: composerActions)
      return screen.makeView(in: context).catalogNavigationBar(state.header.title, in: context)
    }
  }

  /// The gallery's composer actions, with the count's rows opening a child.
  private var composerActions: ComposerActions {
    var actions = GalleryActions.composer
    actions.extras.indicators.openSubagent = { model.open($0) }
    return actions
  }

  private var actions: ConversationActions {
    var actions = ConversationActions(
      openSession: { model.open($0) }, respond: { model.respond($0, $1) },
      validateForm: PreviewData.validate)
    actions.openChild = { model.open($0) }
    return actions
  }
}

/// The steering flow's state: a running conversation, its composer and the draft.
struct SteeringFlowModel {
  var conversation = FlowSamples.working
  var composer = ComposerSamples.runningEmpty
  var draft = ""
  private var nextID = 0

  mutating func steer() {
    append(user: draft)
    draft = ""
  }

  mutating func queueDraft() {
    composer.queue.append(QueuedMessage(id: "flow-q\(nextID)", text: draft))
    nextID += 1
    draft = ""
  }

  mutating func stop() {
    if let index = conversation.rows.lastIndex(where: \.isStreaming) {
      conversation.rows[index].isStreaming = false
      conversation.rows[index].interrupted = true
    }
    conversation.header.status = .idle
    conversation.revision += 1
    composer.isRunning = false
  }

  mutating func sendNow(_ message: QueuedMessage) {
    composer.queue.removeAll { $0.id == message.id }
    append(user: message.text)
    conversation.header.status = .running
    composer.isRunning = true
  }

  private mutating func append(user text: String) {
    conversation.rows.append(Row(id: "flow-u\(nextID)", role: .user, text: text))
    conversation.sendCount += 1
    nextID += 1
    conversation.revision += 1
  }
}

private struct SteeringFlowScreen {
  @NativeValue var model: SteeringFlowModel

  func makeView(in context: NativeViewContext) -> NativeView {
    let content = CatalogRegion { current in
      let screen = ConversationScreen(
        state: model.conversation, composer: model.composer, draft: $model.draft,
        showsInspector: .constant(false), actions: GalleryActions.conversation,
        composerActions: actions)
      if let current {
        screen.update(current, in: context)
        return current
      }
      return screen.makeView(in: context)
    }
    return content.catalogNavigationBar(model.conversation.header.title, in: context)
  }

  private var actions: ComposerActions {
    ComposerActions(
      send: {
        model.composer.isRunning
          ? model.steer() : model.sendNow(QueuedMessage(id: "send", text: model.draft))
      },
      interrupt: { model.stop() },
      extras: ComposerExtraActions(
        sendQueuedNow: { model.sendNow($0) },
        removeQueued: { message in model.composer.queue.removeAll { $0.id == message.id } },
        queueDraft: { model.queueDraft() }))
  }
}
