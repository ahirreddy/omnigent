import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// Keeps the visible session's goal current and opens its controls.
struct SessionGoalPresenter: ViewModifier {
  let conversation: ConversationStore
  let summary: OmnigentCoreFFI.SessionSummary?
  @Binding var isPresented: Bool
  var health: ConnectionHealth?
  let report: @MainActor (String) -> Void

  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.isTabContentHidden) private var isHidden

  private struct FallbackRead: Equatable {
    var owner: ObjectIdentifier
    var active: Bool
    var reconnections: Int
    var running: Bool
  }

  private var currentSummary: OmnigentCoreFFI.SessionSummary? {
    summary?.id == conversation.sessionID ? summary : nil
  }

  private var control: GoalControl? {
    SessionToolsAdapter.goalControl(conversation, summary: currentSummary)
  }

  private var fallback: FallbackRead? {
    guard control == .managed, currentSummary?.goalObservation == nil,
      conversation.header?.goalObservation == nil, !isHidden,
      scenePhase != .background, health?.reachability.isDisrupted != true
    else { return nil }
    return FallbackRead(
      owner: ObjectIdentifier(conversation), active: scenePhase == .active,
      reconnections: health?.reconnections ?? 0, running: conversation.isRunning)
  }

  func body(content: Content) -> some View {
    let snapshot = currentSummary?.goalObservation
    let offers = control != nil
    let read = fallback
    content
      .onChange(of: snapshot, initial: true) { _, value in conversation.tools.observeGoal(value) }
      .onChange(of: ObjectIdentifier(conversation)) { _, _ in
        conversation.tools.observeGoal(snapshot)
        conversation.composer.offersGoal = offers
        isPresented = false
      }
      .onChange(of: offers, initial: true) { _, offers in
        conversation.composer.offersGoal = offers
      }
      .task(id: read) {
        guard read != nil else { return }
        var seconds = 5
        while !Task.isCancelled {
          let available = await conversation.tools.refreshGoal(quietly: true)
          seconds = available ? 5 : min(seconds * 2, 60)
          do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
        }
      }
      .sheet(isPresented: $isPresented) {
        if let state = SessionToolsAdapter.goalSheet(conversation, summary: currentSummary) {
          GoalSheet(
            state: state,
            actions: SessionToolsAdapter.goalActions(
              conversation, summary: currentSummary, dismiss: { isPresented = false },
              report: report)
          )
          .task(id: ObjectIdentifier(conversation)) {
            if control == .managed { await conversation.tools.refreshGoal(quietly: false) }
          }
        }
      }
  }
}
