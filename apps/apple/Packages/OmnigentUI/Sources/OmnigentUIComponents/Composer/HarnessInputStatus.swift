import SwiftUI

/// The active input and messages waiting inside the harness, in execution order.
struct HarnessInputStatus: View {
  let state: ComposerViewState
  let actions: ComposerExtraActions

  var body: some View {
    if state.activePrompt != nil || !state.harnessQueue.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Spacing.extraSmall) {
        if let active = state.activePrompt {
          line("Active", icon: "play.fill", prompt: active, previewID: "harness-active-prompt") {
            EmptyView()
          }
        }
        if state.harnessQueue.count > 3 {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.extraSmall) { queuedRows }
          }
          .frame(height: 100)
        } else {
          queuedRows
        }
      }
      .font(.caption)
      .padding(.horizontal, Theme.Spacing.medium)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("harness-input-status")
    }
  }

  @ViewBuilder private var queuedRows: some View {
    ForEach(state.harnessQueue) { row in
      line(
        row.isQueued ? "Queued" : "Submitted", icon: row.isQueued ? "clock" : "paperplane",
        prompt: row.text, previewID: "harness-queue-prompt-\(row.id)"
      ) { startButton(row) }
    }
  }

  @ViewBuilder private func startButton(_ row: HarnessQueuedPrompt) -> some View {
    if let action = row.action, !state.isReadOnly, let start = actions.startHarnessQueue {
      Button(
        state.harnessQueueScope == "all" && state.harnessQueue.count > 1
          ? "Submit all now" : "Submit now"
      ) { start(action) }
      .buttonStyle(.borderless)
      .disabled(state.startingHarnessQueue || !state.isEditable)
      .help(
        state.harnessQueueScope == "first"
          ? "Interrupt the current response and start this queued message."
          : "Ask the harness to start its queued input now."
      )
      .accessibilityIdentifier("harness-queue-start")
    }
  }

  private func line(
    _ status: String, icon: String, prompt: String, previewID: String,
    @ViewBuilder action: () -> some View
  ) -> some View {
    let label = Label(status, systemImage: icon)
    let preview = Text(prompt).foregroundStyle(.secondary).help(prompt)
      .accessibilityIdentifier(previewID)
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
        label
        preview.lineLimit(1)
          .frame(idealWidth: 144, maxWidth: .infinity, alignment: .leading)
        action()
      }
      VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
        FlowLayout(spacing: Theme.Spacing.small) {
          label
          action()
        }
        preview.lineLimit(2).fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
  }
}
