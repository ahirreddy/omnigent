import SwiftUI

/// The active input and messages waiting inside the harness, in execution order.
struct HarnessInputStatus: View {
  let state: ComposerViewState
  let actions: ComposerExtraActions

  var body: some View {
    if state.activePrompt != nil || !state.harnessQueue.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Spacing.extraSmall) {
        if let active = state.activePrompt {
          line("Active", icon: "play.fill", prompt: active)
        }
        if state.harnessQueue.count > 3 {
          ScrollView { LazyVStack(alignment: .leading) { queuedRows } }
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
        prompt: row.text)
      if let action = row.action, !state.isReadOnly, let start = actions.startHarnessQueue {
        Button(
          state.harnessQueueScope == "all" && state.harnessQueue.count > 1
            ? "Submit all now" : "Submit now"
        ) {
          start(action)
        }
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
  }

  private func line(_ status: String, icon: String, prompt: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
      Label(status, systemImage: icon).fixedSize()
      Text(prompt).lineLimit(1).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
    .help(prompt)
  }
}
