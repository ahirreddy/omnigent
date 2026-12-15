import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Keeps the visible session's goal current and opens its controls.
struct SessionGoalPresenter {
  let conversation: ConversationStore
  let summary: OmnigentCoreFFI.SessionSummary?
  @NativeValue var isPresented: Bool
  var health: ConnectionHealth?
  let report: @MainActor (String) -> Void

  fileprivate struct FallbackRead: Equatable {
    var owner: ObjectIdentifier
    var active: Bool
    var reconnections: Int
    var running: Bool
  }

  fileprivate var currentSummary: OmnigentCoreFFI.SessionSummary? {
    summary?.id == conversation.sessionID ? summary : nil
  }

  fileprivate var control: GoalControl? {
    SessionToolsAdapter.goalControl(conversation, summary: currentSummary)
  }

  fileprivate func fallback(in context: NativeViewContext) -> FallbackRead? {
    guard control == .managed,
      !conversation.tools.acceptsGoal(currentSummary?.currentGoalObservation),
      !conversation.tools.acceptsGoal(conversation.header?.goalObservation),
      !context.isTabContentHidden, health?.reachability.isDisrupted != true
    else { return nil }
    return FallbackRead(
      owner: ObjectIdentifier(conversation), active: context.appearsActive,
      reconnections: health?.reconnections ?? 0, running: conversation.isRunning)
  }

}

extension GoalSheet: PageContent {}

/// Owns the optional fallback read separately from the sheet's live progress.
final class SessionGoalObservation {
  private let changes = NativeObservation()
  private let form = NativeObservation()
  private let activity = VisibleActivity()
  private let presentation = PageAdapterSheet()
  private var read: SessionGoalPresenter.FallbackRead?
  private var control: GoalControl?
  private weak var owner: ConversationStore?
  private var loading: Task<Void, Never>?

  deinit { loading?.cancel() }

  func update(_ input: SessionGoalPresenter, in context: NativeViewContext) {
    let conversation = input.conversation
    if let owner, owner !== conversation {
      stop()
      input.isPresented = false
    }
    owner = conversation
    changes.start {
      (input.currentSummary?.currentGoalObservation, input.control, input.fallback(in: context))
    } deliver: { [weak self] snapshot in
      guard let self else { return }
      conversation.tools.observeGoal(snapshot.0)
      let offers = snapshot.1 != nil
      if conversation.composer.offersGoal != offers { conversation.composer.offersGoal = offers }
      if control != nil, control != snapshot.1 { input.isPresented = false }
      control = snapshot.1
      guard read != snapshot.2 else { return }
      read = snapshot.2
      activity.update(nil, attached: false, in: context)
      guard read != nil else { return }
      activity.update(
        { _ in
          var seconds = 5
          while !Task.isCancelled {
            let available = await conversation.tools.refreshGoal(quietly: true)
            seconds = available ? 5 : min(seconds * 2, 60)
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
          }
        }, attached: true, in: context)
    }
    form.observe { [weak self] in self?.show(input, in: context) }
  }

  private func show(_ input: SessionGoalPresenter, in context: NativeViewContext) {
    let store = input.conversation
    let summary = input.currentSummary
    guard input.isPresented, let state = SessionToolsAdapter.goalSheet(store, summary: summary)
    else {
      loading?.cancel()
      loading = nil
      presentation.dismiss()
      return
    }
    let dismiss = { @MainActor in input.isPresented = false }
    let actions = SessionToolsAdapter.goalActions(
      store, summary: summary, dismiss: dismiss, report: input.report)
    presentation.show(
      GoalSheet(state: state, actions: actions),
      id: ObjectIdentifier(store), layout: ("Session Goal", CGSize(width: 490, height: 470)),
      in: context, onDismiss: dismiss)
    if input.control == .managed, loading == nil {
      loading = Task { await store.tools.refreshGoal(quietly: false) }
    }
  }

  func stop() {
    changes.cancel()
    form.cancel()
    presentation.dismiss()
    activity.update(nil, attached: false, in: .init())
    loading?.cancel()
    loading = nil
    read = nil
    control = nil
    owner = nil
  }
}
