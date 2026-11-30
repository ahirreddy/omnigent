import OmnigentPlatform
import SwiftUI

/// The checkout remote used for workspace pull request queries.
struct PullRequestBaseRemotePicker: View {
  let extras: PullRequestPanelExtras

  var body: some View {
    if let choose = extras.setBaseRemote, !extras.baseRemotes.isEmpty {
      HStack {
        Text("Workspace base").foregroundStyle(.secondary)
        Spacer()
        Menu {
          ForEach(extras.baseRemotes) { remote in
            Button {
              choose(remote.id)
            } label: {
              if let mark = remote.systemImage {
                Label(remote.title, systemImage: mark)
              } else {
                Text(remote.title)
              }
            }
          }
        } label: {
          Text(extras.baseRemotes.first { $0.systemImage != nil }?.id ?? "Automatic")
        }
        .disabled(extras.isBusy)
        .accessibilityLabel("Workspace base remote")
      }
      .font(.caption)
      .padding(.horizontal, Theme.Spacing.medium)
      .padding(.vertical, Theme.Spacing.small)
    }
  }
}
