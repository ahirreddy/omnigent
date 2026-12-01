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
      VStack(alignment: .leading, spacing: Theme.Spacing.extraSmall) {
        if let active = rows.active {
          HarnessInputLine(row: active, start: start)
        }
        if rows.scrollsQueue {
          HarnessInputQueue(rows: rows, start: start).frame(height: 100)
        } else {
          ForEach(rows.queue) { input in
            HarnessInputLine(row: rows.row(for: input), start: start)
          }
        }
      }
      .padding(.horizontal, Theme.Spacing.medium)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("harness-input-status")
    }
  }
}

struct HarnessInputLine {
  let row: HarnessInputRows.Row
  let start: (@MainActor (String) -> Void)?
}

struct HarnessInputQueue {
  let rows: HarnessInputRows
  let start: (@MainActor (String) -> Void)?
}

#if os(macOS)
  extension HarnessInputLine: NSViewRepresentable {
    func makeNSView(context: Context) -> HarnessInputRowView { HarnessInputRowView(frame: .zero) }
    func updateNSView(_ view: HarnessInputRowView, context: Context) {
      view.apply(row, style: HarnessInputStyle(context.environment), start: start)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HarnessInputRowView, context: Context)
      -> CGSize?
    {
      proposal.width.map { nsView.size(at: $0) }
    }
  }

  extension HarnessInputQueue: NSViewRepresentable {
    func makeNSView(context: Context) -> HarnessInputQueueView {
      HarnessInputQueueView(frame: .zero)
    }
    func updateNSView(_ view: HarnessInputQueueView, context: Context) {
      view.apply(rows, style: HarnessInputStyle(context.environment), start: start)
    }
  }
#else
  extension HarnessInputLine: UIViewRepresentable {
    func makeUIView(context: Context) -> HarnessInputRowView { HarnessInputRowView(frame: .zero) }
    func updateUIView(_ view: HarnessInputRowView, context: Context) {
      view.apply(row, style: HarnessInputStyle(context.environment), start: start)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: HarnessInputRowView, context: Context)
      -> CGSize?
    {
      proposal.width.map { uiView.size(at: $0) }
    }
  }

  extension HarnessInputQueue: UIViewRepresentable {
    func makeUIView(context: Context) -> HarnessInputQueueView {
      HarnessInputQueueView(frame: .zero)
    }
    func updateUIView(_ view: HarnessInputQueueView, context: Context) {
      view.apply(rows, style: HarnessInputStyle(context.environment), start: start)
    }
  }
#endif
