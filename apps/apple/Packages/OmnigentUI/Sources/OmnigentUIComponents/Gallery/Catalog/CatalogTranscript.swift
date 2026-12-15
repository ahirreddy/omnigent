import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Transcript: messages, tools, activity rows, banners, turn chrome and sub-agents.
enum TranscriptCatalog {
  static var entries: [CatalogEntry] {
    [
      .component(
        .transcript, "message", "Message Row",
        summary: "A user or assistant message with its actions, attachments and author.",
        systemImage: "text.bubble", canvas: .column(width: 820),
        keywords: ["bubble", "user", "assistant"],
        states: [
          message("user", "User", Row(id: "u", role: .user, text: "Looks good, ship it.")),
          message("assistant", "Assistant", PreviewData.rows[0].assistantSample),
          message(
            "streaming", "Streaming",
            Row(
              id: "s", role: .assistant, text: "Re-running the expiry test with the shared",
              isStreaming: true)),
          message(
            "interrupted", "Interrupted",
            Row(id: "i", role: .assistant, text: "Stopped.", interrupted: true)),
          message("attachments", "With attachments", PreviewData.rows[0]),
          message("long", "Long text", Row(id: "l", role: .user, text: CatalogSamples.longText)),
          message(
            "shared", "Shared session author",
            Row(id: "a", role: .user, text: "Can you also check the CI logs?", author: "Priya")),
        ]),
      .component(
        .transcript, "tools", "Tool Group",
        summary: "Consecutive tool calls folded into one group, with a diff when there is one.",
        systemImage: "wrench.and.screwdriver", canvas: .column(width: 820),
        keywords: ["tool call", "diff"],
        states: [
          CatalogState("group", "Completed group") {
            TranscriptSample(items: TranscriptSamples.tools).makeView(in: $0.environment)
          },
          CatalogState("running", "Running", note: "The last call has no result yet.") {
            TranscriptSample(items: TranscriptSamples.runningTools).makeView(in: $0.environment)
          },
          CatalogState("diff", "Diff") {
            DiffSample().makeView(in: $0.environment)
          },
        ]),
      .component(
        .transcript, "activity", "Activity Rows",
        summary:
          "Reasoning, terminal output, errors, retries, compaction, side chats and unknowns.",
        systemImage: "list.bullet.rectangle", canvas: .column(width: 820),
        keywords: ["reasoning", "error", "retry", "compaction", "unknown"],
        states: TranscriptSamples.activities.map { sample in
          CatalogState(sample.id, sample.title) {
            TranscriptSample(items: [.activity(sample.value)]).makeView(in: $0.environment)
          }
        }),
      .component(
        .transcript, "turn", "Turn Chrome",
        summary: "The worked fold, the working indicator and the plan card.",
        systemImage: "clock.arrow.circlepath", canvas: .column(width: 820),
        keywords: ["worked", "plan", "working"],
        states: [
          CatalogState("worked", "Worked fold") { context in
            catalogStack([fold(live: false, in: context.environment)])
          },
          CatalogState("live", "Working, live") { context in
            let working = WorkingIndicator(
              isBlocked: false, startedAt: Date().addingTimeInterval(-12))
            return catalogStack([
              fold(live: true, in: context.environment), working.makeView(in: context.environment),
            ])
          },
          CatalogState("answered", "Settled answer") { context in
            let answer = MessageRowView(
              row: Row(
                id: "answer", role: .assistant, text: "Fixed: the refresh now coalesces.",
                responseId: "resp_1"),
              decoration: MessageDecoration(timestamp: Date(), workedFor: 106))
            return catalogStack([
              fold(live: false, in: context.environment), answer.makeView(in: context.environment),
            ])
          },
          CatalogState("blocked", "Waiting on you") {
            catalogStack([WorkingIndicator(isBlocked: true).makeView(in: $0.environment)])
          },
          CatalogState("plan", "Plan card") { context in
            let card = PreviewData.shellConversation.section("todos").map {
              PlanCard(section: $0).makeView(in: context.environment)
            }
            return catalogStack([card].compactMap { $0 })
          },
        ]),
      .component(
        .transcript, "banners", "Banners",
        summary: "Connection errors, failed turns, superseded sessions and the empty transcript.",
        systemImage: "exclamationmark.bubble", canvas: .column(width: 820),
        keywords: ["error", "empty", "failure"],
        states: [
          CatalogState("error", "Connection error") { context in
            let error = ErrorBanner(
              message: "Lost connection to the server. Reconnecting in 4 seconds.",
              dismiss: {}, retry: {})
            return catalogStack([error.makeView(in: context.environment)])
          },
          CatalogState("failure", "Failed turn") { context in
            let error = FailureBanner(
              message: "The provider rejected the request: Invalid API key.", resume: {})
            return catalogStack([error.makeView(in: context.environment)])
          },
          CatalogState("failure-long", "Failed turn, long message") { context in
            let error = FailureBanner(message: CatalogSamples.longText, resume: nil)
            return catalogStack([error.makeView(in: context.environment)])
          },
          CatalogState("empty", "Empty transcript") {
            SizedContent(
              EmptyTranscriptView(state: PreviewData.emptyConversation).makeView(
                in: $0.environment), height: 360)
          },
        ]),
      .component(
        .transcript, "subagents", "Sub-agents",
        summary: "The composer's count of sub-agents in play, its list, and a child's route back.",
        systemImage: "arrow.triangle.branch", canvas: .column(width: 820),
        keywords: ["child", "agents", "tally"],
        states: [
          CatalogState("tally", "Counts", note: "Background tasks and sub-agents still in play.") {
            let view = ComposerIndicatorsView(
              indicators: SubagentTallySample.indicators,
              actions: ComposerIndicatorActions(openSubagent: { _ in }))
            return catalogStack([view.makeView(in: $0.environment)])
          },
          CatalogState(
            "list", "Sub-agent list", note: "Finished agents drop out of it."
          ) { context in
            let list = SubagentRows(
              children: SubagentTallySample.indicators.subagents, open: { _ in })
            return catalogCard(
              SizedContent(list.makeView(in: context.environment), width: 360),
              in: context.environment)
          },
          CatalogState("parent", "Route back to the parent") { context in
            let origin = CreatingSession(id: PreviewData.sessionID, title: "Plan the release")
            let link = SessionOriginBar(relation: .subagentOf, origin: origin) { _ in }
            return catalogStack([link.makeView(in: context.environment)])
          },
        ],
        live: { SubagentPlayground().makeView(in: $0.environment) }),
      .component(
        .transcript, "terminal", "Terminal Pane",
        summary: "Terminal mode's states: starting, offline, harness stopped and resuming.",
        systemImage: "apple.terminal", canvas: .column(width: 720),
        keywords: ["sandbox", "resume"],
        states: [
          terminal("starting", "Starting", .startingUp(stage: "Provisioning sandbox")),
          terminal("offline", "Sandbox offline", .sandboxOffline),
          terminal("stopped", "Harness not running", .harnessNotRunning),
          terminal("resuming", "Resuming", .resuming),
          terminal("ready", "Ready", .ready),
        ]),
      .component(
        .transcript, "transcript", "Transcript",
        summary: "The lazy transcript with folds, decisions and Jump to latest.",
        systemImage: "text.alignleft", canvas: .fixed(width: 820, height: 860),
        keywords: ["conversation", "scroll"],
        states: [
          CatalogState("streaming", "Streaming") {
            TranscriptView(
              state: PreviewData.shellConversation, actions: GalleryActions.conversation
            ).makeView(in: $0.environment)
          },
          CatalogState("approvals", "Inline approvals") {
            TranscriptView(state: TranscriptSamples.approvals, actions: GalleryActions.conversation)
              .makeView(in: $0.environment)
          },
          CatalogState("failed", "Failed") {
            TranscriptView(
              state: PreviewData.failedConversation, actions: GalleryActions.conversation
            ).makeView(in: $0.environment)
          },
          CatalogState("empty", "Empty") {
            TranscriptView(
              state: PreviewData.emptyConversation, actions: GalleryActions.conversation
            ).makeView(in: $0.environment)
          },
          CatalogState("long", "3,000 rows") {
            TranscriptView(
              state: PreviewData.largeConversation(count: 3_000),
              actions: GalleryActions.conversation
            ).makeView(in: $0.environment)
          },
        ]),
    ]
  }

  private static func fold(live: Bool, in context: NativeViewContext) -> NativeView {
    WorkedFold(
      items: TranscriptSamples.tools, isLive: live, duration: live ? 12 : 106, decorations: [:]
    ).makeView(in: context)
  }

  private static func message(_ id: String, _ title: String, _ row: Row) -> CatalogState {
    CatalogState(id, title) { context in
      let decoration = MessageDecoration(
        timestamp: PreviewData.now, showsActions: row.role == .assistant)
      let message = MessageRowView(row: row, decoration: decoration)
      let values = context.environment.setting(\.conversationActions, GalleryActions.conversation)
      return catalogStack([message.makeView(in: values)])
    }
  }

  private static func terminal(_ id: String, _ title: String, _ status: TerminalStatus)
    -> CatalogState
  {
    CatalogState(id, title) { context in
      let pane = TerminalPane(status: status, resume: {})
      let content =
        pane.stateView(in: context.environment)
        ?? TerminalPlaceholderView(harness: "codex").makeView(in: context.environment)
      return SizedContent(content, height: 360)
    }
  }

}

extension Row {
  /// The sample assistant reply with markdown, for catalog states.
  fileprivate var assistantSample: Row {
    Row(id: "assistant", role: .assistant, text: PreviewData.assistantMarkdown, agent: "Codex")
  }
}

/// Transcript items picked from the sample conversation.
enum TranscriptSamples {
  static var items: [TranscriptItem] {
    TranscriptView.segments(for: PreviewData.shellConversation).flatMap { segment in
      switch segment {
      case .item(let item): [item]
      case .worked(_, _, let items, _): items
      }
    }
  }

  static var tools: [TranscriptItem] {
    Array(items.filter { if case .tools = $0 { true } else { false } }.prefix(2))
  }

  static var runningTools: [TranscriptItem] {
    [
      .tools(
        id: "running",
        entries: [
          ToolEntry(
            call: PreviewData.tool(
              "run_call", kind: .toolCall, title: "Bash", summary: "cargo test -p omnigent-core",
              details: [], callId: "call_run", status: "in_progress", isStreaming: true),
            result: nil)
        ])
    ]
  }

  static let activities: [CatalogSampleItem<Row>] = [
    CatalogSampleItem(
      "reasoning", "Reasoning",
      PreviewData.activity(
        "r", .reasoning, title: "Reasoning summary",
        summary: "Each caller starts its own refresh; a shared future fixes the race.")
    ),
    CatalogSampleItem(
      "terminal", "Terminal output",
      PreviewData.activity(
        "t", .terminal, title: "zsh",
        summary: "$ cargo test -p omnigent-core\nrunning 214 tests\ntest refresh::expiry ... ok")
    ),
    CatalogSampleItem(
      "error", "Error",
      PreviewData.activity(
        "e", .error, title: "Provider error", summary: "Invalid API key", isFailure: true)
    ),
    CatalogSampleItem(
      "retry", "Retry",
      PreviewData.activity(
        "rt", .retry, title: "Retrying", summary: "Rate limited; retrying in 8 seconds.")
    ),
    CatalogSampleItem(
      "compaction", "Compaction",
      PreviewData.activity(
        "c", .compaction, title: "Conversation compacted",
        summary: "Summarized 182 earlier messages.")
    ),
    CatalogSampleItem(
      "sidechat", "Side chat",
      PreviewData.activity(
        "sc", .sidechat, title: "Side chat", summary: "Why does the refresh test flake on CI?")
    ),
    CatalogSampleItem(
      "unknown", "Unknown item",
      PreviewData.activity(
        "u", .unknown, title: "future_item_type", summary: "{\"type\": \"future_item_type\"}")
    ),
  ]

  static var approvals: ConversationViewState {
    var state = PreviewData.shellConversation
    state.header.status = .needsResponse
    state.decisions = PreviewData.approvalRequests
    return state
  }
}

/// Transcript items laid out eagerly in a reading column.
private struct TranscriptSample {
  let items: [TranscriptItem]
  func makeView(in context: NativeViewContext) -> NativeView {
    let values = context.setting(\.conversationActions, GalleryActions.conversation)
    let rows = items.map { TranscriptItemView(item: $0, decorations: [:]).makeView(in: values) }
    return catalogStack(rows, spacing: Theme.Spacing.row)
  }
}

private struct DiffSample {
  func makeView(in context: NativeViewContext) -> NativeView {
    guard let diff = DiffSummary.find(in: PreviewData.patch) else {
      return context.formDetail("The sample patch has no diff.")
    }
    return catalogStack([
      DiffCountsView(added: diff.added, removed: diff.removed).makeView(in: context),
      DiffView(diff: diff).makeView(in: context),
    ])
  }
}

/// The sample parent's counts: a background task and each sub-agent state the list shows.
private enum SubagentTallySample {
  static var indicators: ComposerTaskIndicators {
    let children = [AgentTreeActivity.launching, .working, .needsYou, .disconnected, .failed]
      .map { status in
        SubagentChild(
          id: "child_\(status.rawValue)", title: "general-purpose:\(status.rawValue)",
          agent: "Check the \(status.title.lowercased()) path",
          goal: status == .working ? "Verify the migration on a copy of the database" : nil,
          status: status)
      }
    return ComposerTaskIndicators(
      backgroundTasks: 1,
      backgroundTaskList: [
        ComposerBackgroundTask(id: "t1", title: "Dev server", command: "npm run dev")
      ], subagents: children)
  }
}
