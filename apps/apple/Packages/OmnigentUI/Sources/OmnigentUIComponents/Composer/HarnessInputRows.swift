import Foundation

/// Receipts from the harness are already in execution order. Each promotion targets its receipt.
struct HarnessInputRows: Equatable {
  enum Status { case active, queued, submitted }

  struct Row: Equatable {
    let status: Status
    let text: String
    let previewID: String
    var promotion: Promotion?
  }

  struct Promotion: Equatable {
    let token: String
    let startsAll: Bool
    let interrupts: Bool
    let enabled: Bool
  }

  let active: Row?
  let queue: [HarnessQueuedPrompt]
  private let scope: String?
  private let offersPromotion: Bool
  private let canPromote: Bool

  init(_ state: ComposerViewState, hasStart: Bool) {
    active = state.activePrompt.map {
      Row(status: .active, text: $0, previewID: "harness-active-prompt")
    }
    queue = state.harnessQueue
    scope = state.harnessQueueScope
    offersPromotion = hasStart && !state.isReadOnly
    canPromote = state.isEditable && !state.startingHarnessQueue
  }

  var scrollsQueue: Bool { queue.count > 3 }

  enum QueueChange { case unchanged, availability, rows }

  func queueChange(from previous: Self) -> QueueChange {
    guard queue == previous.queue, scope == previous.scope,
      offersPromotion == previous.offersPromotion
    else { return .rows }
    return canPromote == previous.canPromote ? .unchanged : .availability
  }

  func row(for input: HarnessQueuedPrompt) -> Row {
    Row(
      status: input.isQueued ? .queued : .submitted, text: input.text,
      previewID: "harness-queue-prompt-\(input.id)",
      promotion: offersPromotion
        ? input.action.map {
          Promotion(
            token: $0, startsAll: scope == "all" && queue.count > 1,
            interrupts: scope == "first", enabled: canPromote)
        } : nil)
  }
}
