import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The active input stays above the queue when a longer list scrolls.
struct HarnessInputStatus: NativeControlConfiguration {
  let rows: HarnessInputRows
  let start: (@MainActor (String) -> Void)?

  init(state: ComposerViewState, actions: ComposerExtraActions) {
    rows = HarnessInputRows(state, hasStart: actions.startHarnessQueue != nil)
    start = actions.startHarnessQueue
  }

  var isEmpty: Bool { rows.active == nil && rows.queue.isEmpty }

  typealias Control = HarnessInputStatusView
  typealias Coordinator = Void

  func makeControl(context: Context) -> HarnessInputStatusView { .init(frame: .zero) }

  func refresh(_ view: HarnessInputStatusView, context: Context) {
    view.apply(rows, style: HarnessInputStyle(context.environment), start: start)
  }

  func measure(_ limit: ControlSizeLimit, control: HarnessInputStatusView, context: Context)
    -> CGSize?
  {
    control.size(at: limit.width ?? 400)
  }
}
