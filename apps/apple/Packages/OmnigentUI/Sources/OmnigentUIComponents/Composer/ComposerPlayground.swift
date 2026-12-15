import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ComposerPlayground {
  enum Page: String, CaseIterable, Identifiable {
    case idle, running, modes, context, newSession, touch
    var id: Self { self }

    var title: String {
      switch self {
      case .idle: "Idle"
      case .running: "Running"
      case .modes: "Approval modes"
      case .context: "Context"
      case .newSession: "New session"
      case .touch: "iPhone bar"
      }
    }
  }

  private let initial =
    ProcessInfo.processInfo.environment["OMNIGENT_PLAYGROUND_COMPOSER"]
    .flatMap(Page.init(rawValue:)) ?? .running
  @NativeValue private var composer: ComposerViewState
  @NativeValue private var start: ComposerViewState
  @NativeValue private var draft: String
  @NativeValue private var startDraft: String
  @NativeValue private var nextID: Int

  init() {
    _composer = .local(ComposerSamples.running)
    _start = .local(ComposerSamples.start)
    _draft = .local("Use the new token cache in the refresh path")
    _startDraft = .local("")
    _nextID = .local(3)
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let page = NativeValue.local(Page.allCases.firstIndex(of: initial) ?? 0)
    let stack = NativeStack()
    stack.backdrop = ThemeBackdrop(.canvas, in: context)
    let segments = ContentSegments(
      "Page", labels: Page.allCases.map(\.title), selection: page, in: context)
    segments.identify("composer-playground-page")
    stack.append(ContentColumn(segments, maximum: 560, insets: .init(Theme.Spacing.medium)))
    stack.append(contentDivider())
    stack.append(
      ObservedContent(
        reading: { page.value },
        render: { index in
          let current = Page.allCases[index]
          load(current)
          return content(current, in: context)
        }), share: 1)
    return stack
  }

  private func appendModes(to stack: NativeStack, in context: NativeViewContext) {
    stack.append(mode("Codex", modes: ComposerSamples.codexModes(), in: context))
    stack.append(mode("Claude Code", modes: ComposerSamples.claudeModes(), in: context))
    stack.append(context.formDetail("After ⇧Tab"))
    stack.append(
      ApprovalModeHUD(option: ComposerSamples.codexModes().options[2]).makeView(in: context))
    stack.append(
      ComposerView(
        draft: .local(""), state: ComposerSamples.fullAccess,
        actions: actions
      ).makeView(in: context))
  }

  private func content(_ page: Page, in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.extraLarge, insets: .init(Theme.Spacing.medium))
    switch page {
    case .idle, .running:
      stack.append(
        ObservedContent(
          reading: { composer },
          render: { value in
            ComposerView(draft: $draft, state: value, actions: actions).makeView(in: context)
          }))
    case .modes:
      appendModes(to: stack, in: context)
    case .context:
      for info in [
        ComposerSamples.context, ComposerSamples.offline.context ?? ComposerSamples.context,
      ] {
        stack.append(ExecutionContextDetails(context: info).makeView(in: context))
      }
      stack.append(
        ComposerView(draft: $draft, state: ComposerSamples.offline, actions: actions)
          .makeView(in: context))
    case .newSession:
      return ObservedContent(
        reading: { start },
        render: { value in
          NewSessionPage(draft: $startDraft, composer: value, actions: startActions).makeView(
            in: context)
        })
    case .touch:
      var running = ComposerSamples.running
      running.queue = []
      let values = context.setting(\.layoutWidth, .compact).setting(\.composerLayoutStyle, .touch)
      let samples = [
        ("Idle", "", ComposerSamples.idle), ("Running with Stop in reach", "", running),
        ("Running with a draft", "List risks", running),
        ("Open while typing", "Summarize the questions", ComposerSamples.idle),
      ]
      for (label, text, state) in samples {
        let row = NativeStack(views: [
          values.formDetail(label),
          ComposerView(draft: .local(text), state: state, actions: actions).makeView(in: values),
        ])
        stack.append(ContentColumn(row, maximum: 390))
      }
    }
    return NativeScrollPane(content: stack)
  }

  private func mode(_ title: String, modes: ApprovalModes, in context: NativeViewContext)
    -> NativeView
  {
    let group = context.formSection(modes.title, views: [])
    for option in modes.options {
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      let symbol = option.id == modes.selectedID ? "checkmark" : option.risk.systemImage
      line.append(contentIcon(symbol, color: option.risk.tint.resolve(in: context)))
      let description = NativeStack(spacing: Theme.Spacing.tiny)
      description.append(contentLabel(option.label, font: context.font(.callout, weight: .medium)))
      if let harness = option.harnessLabel, harness != option.label {
        description.append(context.formDetail("\(title) · \(harness)"))
      }
      if let detail = option.detail { description.append(context.formDetail(detail)) }
      line.append(description, share: 1)
      group.append(line)
    }
    group.append(contentDivider())
    group.append(
      context.formDetail("Shift-Tab switches modes. The sandbox and model are separate."))
    return ContentColumn(group, maximum: 420)
  }

  private func load(_ page: Page) {
    switch page {
    case .idle: composer = ComposerSamples.idle
    case .running, .modes, .context, .touch: composer = ComposerSamples.running
    case .newSession: start = ComposerSamples.start
    }
  }

  private var actions: ComposerActions {
    ComposerActions(
      send: {
        guard !draft.isEmpty else { return }
        if !composer.isRunning { composer.isRunning = true }
        draft = ""
      },
      interrupt: { composer.isRunning = false },
      selectModel: { composer.configuration?.selectedModelId = $0 },
      selectEffort: { composer.configuration?.selectedEffort = $0 },
      selectAgent: { composer.configuration?.selectedAgentId = $0 },
      extras: ComposerExtraActions(
        selectApprovalMode: { composer.approvalModes?.selectedID = $0.id },
        editQueued: { message, text in
          guard let index = composer.queue.firstIndex(where: { $0.id == message.id }) else {
            return
          }
          composer.queue[index].text = text
          composer.queue[index].state = .queued
        },
        sendQueuedNow: { message in composer.queue.removeAll { $0.id == message.id } },
        removeQueued: { message in composer.queue.removeAll { $0.id == message.id } },
        queueDraft: {
          composer.queue.append(QueuedMessage(id: "q\(nextID)", text: draft))
          nextID += 1
          draft = ""
        }))
  }

  private var startActions: ComposerActions {
    ComposerActions(
      send: { startDraft = "" },
      selectModel: { start.configuration?.selectedModelId = $0 },
      selectAgent: { start.configuration?.selectedAgentId = $0 },
      extras: ComposerExtraActions(
        selectHost: { host in
          start = host.isOnline ? ComposerSamples.start : ComposerSamples.startUnavailable
          start.hosts?.selectedID = host.id
        }))
  }
}
