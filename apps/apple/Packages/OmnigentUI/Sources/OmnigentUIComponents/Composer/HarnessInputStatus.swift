import SwiftUI

/// The active input stays above the queue when a longer list scrolls.
struct HarnessInputStatus: View {
  let rows: HarnessInputRows
  let start: (@MainActor (String) -> Void)?

  init(state: ComposerViewState, actions: ComposerExtraActions) {
    rows = HarnessInputRows(state, hasStart: actions.startHarnessQueue != nil)
    start = actions.startHarnessQueue
  }

  var body: some View {
    if rows.active != nil || !rows.queue.isEmpty {
      HarnessInputPanel(rows: rows, start: start)
    }
  }
}

private struct HarnessInputPanel {
  let rows: HarnessInputRows
  let start: (@MainActor (String) -> Void)?
}

#if os(macOS)
  extension HarnessInputPanel: NSViewRepresentable {
    func makeNSView(context: Context) -> HarnessInputStatusView {
      HarnessInputStatusView(frame: .zero)
    }
    func updateNSView(_ view: HarnessInputStatusView, context: Context) {
      view.apply(rows, style: HarnessInputStyle(context.environment), start: start)
    }
    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: HarnessInputStatusView, context: Context
    ) -> CGSize? {
      proposal.width.map { nsView.size(at: $0) }
    }
  }
#else
  extension HarnessInputPanel: UIViewRepresentable {
    func makeUIView(context: Context) -> HarnessInputStatusView {
      HarnessInputStatusView(frame: .zero)
    }
    func updateUIView(_ view: HarnessInputStatusView, context: Context) {
      view.apply(rows, style: HarnessInputStyle(context.environment), start: start)
    }
    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView: HarnessInputStatusView, context: Context
    ) -> CGSize? {
      proposal.width.map { uiView.size(at: $0) }
    }
  }
#endif
