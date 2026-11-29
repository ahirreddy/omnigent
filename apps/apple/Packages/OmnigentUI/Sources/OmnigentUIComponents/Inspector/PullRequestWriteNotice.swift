import SwiftUI

/// Lets someone resolve an unconfirmed provider change after checking its current state.
struct PullRequestWriteNotice: View {
  let checkAgain: (@MainActor () -> Void)?
  let acknowledge: @MainActor () -> Void
  @State private var confirming = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Waiting to confirm a change")
        .font(.headline)
      Text("Refresh to check what the provider saved before making another change.")
      HStack {
        if let checkAgain { Button("Refresh", action: checkAgain) }
        Button("I checked the provider") { confirming = true }
      }
    }
    .padding()
    .frame(maxWidth: .infinity, alignment: .leading)
    .confirmationDialog("Allow changes to this pull request again?", isPresented: $confirming) {
      Button("Allow Changes", action: acknowledge)
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Confirm that you checked the previous change on the provider.")
    }
  }
}
