import SwiftUI

/// The tray's pull request link, as the web's composer shows it: "#123" or "N PRs" in the color
/// of the PR that most needs the user, opening the Pull Requests tab. Hovering shows each linked
/// PR with its status; choosing one opens it there.
struct ComposerPullRequestChip: View {
  let label: String
  let status: PullRequestSummary.Status?
  let preview: [PullRequestSummary]
  let open: (@MainActor () -> Void)?
  var openOne: (@MainActor (String) -> Void)?

  @State private var hovering = false
  @State private var showsPreview = false
  @State private var insidePreview = false

  var body: some View {
    let status = status ?? .unknown
    Button {
      showsPreview = false
      open?()
    } label: {
      Label(label, systemImage: PullRequestStatusIcon.symbol(status))
        .foregroundStyle(PullRequestStatusIcon.color(status))
        .monospacedDigit()
        .contentShape(Rectangle())
    }
    .disabled(open == nil)
    .help(preview.isEmpty ? "Pull requests: \(label)" : "")
    .accessibilityLabel("Pull requests, \(label)")
    .accessibilityValue(status.title)
    .accessibilityHint("Shows the Pull Requests tab")
    .accessibilityIdentifier("composer-pull-requests")
    .onHover { hovering = $0 }
    .task(id: hovering || insidePreview) {
      guard !preview.isEmpty else { return }
      if hovering && !showsPreview {
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(350)))
        if !Task.isCancelled { showsPreview = true }
      } else if !hovering && !insidePreview && showsPreview {
        // Allow the pointer to cross the space between the chip and the popover.
        try? await Task.sleep(for: .milliseconds(220))
        if !Task.isCancelled { showsPreview = false }
      }
    }
    .popover(isPresented: $showsPreview, arrowEdge: .top) {
      ComposerPullRequestPreview(pullRequests: preview, open: selectRequest)
        .onHover { insidePreview = $0 }
        .onDisappear { insidePreview = false }
    }
  }

  private var selectRequest: (@MainActor (String) -> Void)? {
    guard openOne != nil || open != nil else { return nil }
    return { url in
      showsPreview = false
      if let openOne { openOne(url) } else { open?() }
    }
  }
}

/// The hover preview: each linked PR's repository, number, status and title, each opening its PR.
struct ComposerPullRequestPreview: View {
  let pullRequests: [PullRequestSummary]
  var open: (@MainActor (String) -> Void)?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Pull requests")
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.vertical, Theme.Spacing.small)
      Divider()
      list.frame(maxHeight: 320)
    }
    .frame(width: 360)
  }

  @ViewBuilder private var list: some View {
    #if os(macOS)
      MacComposerPullRequestList(pullRequests: pullRequests, open: open)
    #else
      MobileComposerPullRequestList(pullRequests: pullRequests, open: open)
    #endif
  }
}
