import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Stateful sample triage with a switch to simulate a failed response.
struct InboxTriagePlayground {
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    PlaygroundInbox(context)
  }
}

private final class PlaygroundInbox: NativeLayoutView {
  private let toggle = NativeValue.local(false)
  private let list = NativeSlot(frame: .zero)
  private let root = NativeStack()
  private var state = InboxTriageSamples.state
  private var context: NativeViewContext

  init(_ context: NativeViewContext) {
    self.context = context
    super.init(frame: .zero)
    self.context.presentationAnchor = self
    addSubview(root)
    let option = SidebarOption(
      "Fail next response", value: toggle, id: "inbox-sample-fail-next",
      in: context)
    root.append(NativeStack(insets: .init(Theme.Spacing.small), alignment: .end, views: [option]))
    root.append(list, share: 1)
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refresh() {
    let model = InboxView(
      state: state,
      actions: InboxActions(
        open: { [weak self] item in self?.open(item) },
        markRead: { [weak self] item in
          guard let self, let index = self.state.items.firstIndex(where: { $0.id == item.id })
          else { return }
          self.state.items[index].isUnread = false
          self.refresh()
        },
        respond: { [weak self] card, response in self?.answer(card, response) }))
    if let content = list.content {
      model.update(content, in: context)
    } else {
      list.content = model.makeView(in: context)
    }
  }

  private func answer(_ card: DecisionCard, _ response: DecisionResponse) {
    guard let index = state.items.firstIndex(where: { $0.decision?.id == card.id }) else { return }
    if toggle.value {
      state.items[index].phase = .failed(message: "The host is offline. Reconnect and try again.")
      toggle.value = false
    } else {
      state.items[index].phase = .answered(summary: response.summary)
      state.items[index].isUnread = false
      state.needsYouCount = InboxTriageSamples.sessionsNeedingYou(state.items)
    }
    refresh()
  }

  private func open(_ item: InboxItem) {
    context.presentSheet(item.sessionTitle, showsDone: false) { sheet in
      let column = NativeStack(
        spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.extraLarge),
        alignment: .center)
      column.append(contentLabel(item.sessionTitle, font: sheet.font(.title2)))
      column.append(contentLabel(item.preview, font: sheet.font(.body)))
      column.append(
        ContentAction("Back to Inbox", in: sheet, action: sheet.dismiss)
          .named("inbox-sample-back"))
      return column
    }
  }
}

enum InboxTriageSamples {
  static var state: InboxViewState {
    var state = PreviewData.inbox
    for index in state.items.indices {
      state.items[index].agentName = index.isMultiple(of: 2) ? "Codex" : "Claude Code"
      state.items[index].executionContext = "Mac Studio · omnigent / auth-refresh"
      if state.items[index].decision != nil {
        state.items[index].waitingSince = state.items[index].date
      }
    }
    state.items[0].preview =
      PreviewData.codexCommand.permissions.command?.command ?? state.items[0].preview
    state.items[1].isUnread = false
    state.items[3].isPinned = true
    // A second request in the first request's session: three requests, two sessions.
    var question = InboxItem(
      id: "in5", kind: .question, sessionId: "sess_a2",
      sessionTitle: "Fix flaky SSE reconnect test",
      preview: "Should the reconnect test keep the last server between runs?",
      date: PreviewData.now.addingTimeInterval(-180),
      decision: DecisionCard(
        id: "triage-question", carryingSessionId: "sess_a2", title: "Keep the server?",
        detail: "Should the reconnect test keep the last server between runs?",
        kind: .choice(answerKey: "answer", options: ["Keep it between runs", "Start fresh"])))
    question.agentName = "Claude Code"
    question.executionContext = "Build Mac · omnigent / sign-in"
    question.waitingSince = question.date
    state.items.insert(question, at: 2)
    state.needsYouCount = sessionsNeedingYou(state.items)
    return state
  }

  /// Sessions with an unresolved request, as the shared attention model counts them (sessions,
  /// not requests).
  static func sessionsNeedingYou(_ items: [InboxItem]) -> Int {
    Set(items.filter { $0.decision != nil && $0.isUnresolved }.map(\.sessionId)).count
  }
}
