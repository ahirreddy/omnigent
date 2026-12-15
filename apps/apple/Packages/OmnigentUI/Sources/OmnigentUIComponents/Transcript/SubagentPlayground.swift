import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct SubagentPlayground {
  private let parentState = NativeValue.local(PreviewData.subagentConversation)
  private let childState = NativeValue<ConversationViewState?>.local(nil)
  private let draft = NativeValue.local("")
  private let showsInspector = NativeValue.local(false)

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let host = NativeSlot(frame: .zero)
    let observer = NativeObservation()
    host.attachmentDidChange = { [weak host] attached in
      guard attached else {
        observer.cancel()
        return
      }
      observer.observe { [weak host] in
        guard let host else { return }
        let input = screen(childState.value ?? parentState.value)
        if let view = host.content {
          input.update(view, in: context)
        } else {
          host.content = input.makeView(in: context)
        }
      }
    }
    return host
  }

  private func screen(_ state: ConversationViewState) -> ConversationScreen {
    var actions = ConversationActions(
      openSession: { id in open(id) },
      respond: { card, response in respond(card, response) },
      validateForm: PreviewData.validate)
    actions.openChild = { id in open(id) }
    var composerActions = ComposerActions(send: { draft.value = "" })
    composerActions.extras.indicators.openSubagent = { id in open(id) }
    return ConversationScreen(
      state: state, composer: PreviewData.composer(counting: state), draft: draft,
      showsInspector: showsInspector, actions: actions, composerActions: composerActions)
  }

  private func open(_ id: String) {
    let parent = parentState.value
    if id == parent.header.id {
      childState.value = nil
      return
    }
    guard let section = parent.sections.first(where: { $0.sessionId == id }) else { return }
    var state = PreviewData.childConversation
    state.header.id = id
    state.header.title = section.title
    childState.value = state
  }

  private func respond(_ card: DecisionCard, _ response: DecisionResponse) {
    var parent = parentState.value
    parent.decisionPhases[card.id] = .answered(summary: response.summary)
    if let index = parent.sections.firstIndex(where: { $0.sessionId == card.targetSessionId }) {
      let section = parent.sections[index]
      parent.sections[index] = PreviewData.childSection(
        card.targetSessionId, title: section.title, state: .working, agent: "Codex",
        goal: section.details.first { $0.id == "goal" }?.text,
        activity: "Running the migration check", startedAgo: 150)
    }
    parent.revision += 1
    parentState.value = parent
  }
}

struct PhoneReadingPlayground {
  private let sessions = NativeValue.local(PhoneReadingSamples.sessions)
  private let selection = NativeValue.local(PhoneReadingSamples.sessions[0].header.id)
  private let drafts = NativeValue.local(PhoneReadingSamples.drafts)
  private let streaming = NativeValue.local(true)

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let column = NativeStack(.vertical, insets: .init(10))
    let header = NativeStack(.horizontal, spacing: 8, alignment: .center)
    header.append(
      context.formChoice(
        "Session", selection: selection,
        options: sessions.value.map { ($0.header.id, $0.header.title) },
        identifier: "phone-reading-session"), share: 1)
    header.append(
      ContentToggle("Stream", isOn: streaming, identifier: "phone-reading-stream", in: context))
    column.append(header)
    column.append(
      ObservedContent {
        selection.value
      } render: { id in
        guard let initial = sessions.value.first(where: { $0.header.id == id }) else { return nil }
        let screen = ConversationScreen(
          state: initial, composer: PreviewData.sessionComposer,
          draft: NativeValue(
            get: { drafts.value[id, default: ""] }, set: { drafts.value[id] = $0 }),
          showsInspector: .local(false), mode: .constant(.chat), actions: ConversationActions(),
          composerActions: ComposerActions(send: { drafts.value[id] = "" }),
          liveRows: LiveTranscriptRows {
            let snapshot = sessions.value.first(where: { $0.header.id == id }) ?? initial
            return (snapshot.rows, snapshot.revision)
          }, terminal: { _ in NativeView(frame: .zero) })
        return screen.makeView(in: context.setting(\.layoutWidth, .compact))
      }, share: 1)
    let wrapper = ContentColumn(column, maximum: 390, insets: .init(24))
    column.backdrop = ThemeBackdrop(.card(stroke: .border), in: context, radius: 36)
    wrapper.attachmentDidChange = { [job = NativeValue<Task<Void, Never>?>.local(nil)] attached in
      job.value?.cancel()
      job.value = attached ? Task { await stream() } : nil
    }
    return wrapper
  }

  private func stream() async {
    while !Task.isCancelled {
      do { try await Task.sleep(for: .seconds(1)) } catch { return }
      guard streaming.value,
        let index = sessions.value.firstIndex(where: { $0.header.id == selection.value })
      else { continue }
      var state = sessions.value[index]
      let count = state.rows.count
      state.rows.append(
        Row(
          id: "phone-live-\(count)", role: .assistant,
          text: "Output \(count): checked \(count % 9 + 1) more files.", agent: "Codex"))
      state.revision += 1
      sessions.value[index] = state
    }
  }
}

enum PhoneReadingSamples {
  static var sessions: [ConversationViewState] {
    var running = PreviewData.largeConversation(count: 120)
    running.header = SessionHeader(id: "phone_a", title: "Refactor token refresh", status: .running)
    var other = PreviewData.conversation
    other.header = SessionHeader(id: "phone_b", title: "Release checklist")
    other.sections = []
    return [running, other]
  }

  static let drafts = ["phone_b": "Push to auth-refresh once the tests pass"]
}
