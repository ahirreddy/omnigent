import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// Review actions bound to one rendered pull request.
struct PendingReviewMenu: View {
  let panel: SessionPanelStore
  let canEdit: Bool
  @State private var presented = false
  @State private var discard: PendingReviewSummary?
  @State private var discarding = false
  @Environment(\.reviewTabID) private var tabID

  private var busy: Bool { panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite }
  private var title: String {
    if discarding { return "Discarding review…" }
    if panel.hasUnconfirmedPullRequestWrite { return "Review unconfirmed" }
    if let review = panel.pendingReview.value?.review {
      return "Finish review · \(review.commentCount)"
    }
    return "Review"
  }

  var body: some View {
    Button(title) { presented = true }
      .accessibilityIdentifier("pr-pending-review")
      .sheet(isPresented: $presented) {
        PendingReviewSheet(
          panel: panel, canEdit: canEdit,
          discard: {
            presented = false
            discard = $0
          })
      }
      .alert(
        "Discard your pending review?",
        isPresented: Binding(
          get: { discard != nil }, set: { if !$0 { discard = nil } }), presenting: discard
      ) { review in
        Button("Cancel", role: .cancel) {}
        Button("Discard Review", role: .destructive) {
          discarding = true
          Task {
            if await panel.discardPendingReview(review) { presented = false }
            discarding = false
          }
        }
      } message: { review in
        Text("This will delete the pending review and its \(review.commentCount) draft comments.")
      }
      .preference(key: ReviewMenuPreference.self, value: actions)
  }

  private var actions: [String: ReviewMenuCommand] {
    guard let tabID, let review = panel.pendingReview.value?.review, canEdit, !busy else {
      return [:]
    }
    return [
      tabID: ReviewMenuCommand(
        owner: ObjectIdentifier(panel), reviewID: review.id, count: review.commentCount,
        canFinish: panel.servesPullRequestMethod("SubmitPendingReview"),
        canDiscard: panel.servesPullRequestMethod("DiscardPendingReview"),
        show: { presented = true },
        discard: { discard = review })
    ]
  }
}

private struct PendingReviewSheet: View {
  let panel: SessionPanelStore
  let canEdit: Bool
  let discard: (PendingReviewSummary) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var event = PendingReviewEvent.comment
  @State private var summary = ""
  @State private var selection: TextSelection?
  @State private var seeded: String?
  @State private var reviewedHead: String?
  @State private var reviewedURL: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Review changes").font(.headline)
        Spacer()
        Button("Done") { dismiss() }
      }
      if !panel.offersPendingReview {
        immediateForm
      } else {
        switch panel.pendingReview {
        case .loading, .idle: ProgressView("Checking pending review…")
        case .failed(let error):
          Text(error.message)
          Button("Check again") { Task { await panel.refreshPendingReview() } }
        case .loaded(let page):
          if let review = page.review {
            reviewContent(page, review)
          } else {
            if canEdit && panel.servesPullRequestMethod("StartPendingReview") {
              Button("Start a review") { Task { await panel.startPendingReview() } }.disabled(busy)
            }
            immediateForm
          }
        }
      }
      if let body = panel.recoveredDraftBody {
        Divider()
        if panel.hasUnconfirmedPullRequestWrite {
          Text("Check the provider to see whether it received this comment.")
        } else if panel.recoveredDraftReviewIsCurrent {
          Text("Your review was started, but this comment wasn’t added.")
        } else {
          Text("A comment from an earlier review is saved on this device.")
        }
        Text(body).lineLimit(3).textSelection(.enabled)
        Button(
          panel.recoveredDraftReviewIsCurrent
            ? "Restore comment in Changes" : "Use for a new comment"
        ) {
          if panel.restorePendingDraft() { dismiss() }
        }
      }
      if let error = panel.editError { Text(error.message).foregroundStyle(.secondary) }
    }
    .padding().frame(minWidth: 320, idealWidth: 460)
  }

  @ViewBuilder private var immediateForm: some View {
    if canEdit, !panel.immediateReviewEvents.isEmpty,
      let pullRequest = panel.detail.value?.pullRequest, let head = pullRequest.headSha
    {
      let choices = panel.immediateReviewEvents
      let selected = choices.contains(event) ? event : choices[0]
      Picker("Review decision", selection: Binding(get: { selected }, set: { event = $0 })) {
        ForEach(choices, id: \.self) { choice in
          Text(
            choice == .approve
              ? "Approve" : choice == .requestChanges ? "Request changes" : "Comment"
          ).tag(choice)
        }
      }
      TextField("Review summary", text: $summary, selection: $selection, axis: .vertical)
        .pullRequestCompletions(text: $summary, selection: $selection)
        .onAppear {
          if reviewedHead == nil {
            reviewedHead = head
            reviewedURL = pullRequest.url
          }
        }
      if !summary.isEmpty, let issue = reviewCommentProblem(body: summary) { Text(issue) }
      if let reviewedHead, reviewedHead != head || reviewedURL != pullRequest.url {
        Button("Review current revision") {
          self.reviewedHead = head
          reviewedURL = pullRequest.url
        }
      }
      Button("Submit review") {
        Task {
          if await panel.submitImmediateReview(
            selected, on: pullRequest.url, head: head, body: summary)
          {
            dismiss()
          }
        }
      }
      .disabled(
        busy || reviewedHead != head || reviewedURL != pullRequest.url
          || (!summary.isEmpty && reviewCommentProblem(body: summary) != nil)
          || (selected != .approve
            && summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      )
    } else {
      Text("No pending review.")
    }
  }

  private var busy: Bool { panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite }

  @ViewBuilder private func reviewContent(_ page: PendingReviewPage, _ review: PendingReviewSummary)
    -> some View
  {
    Text(
      page.complete
        ? "\(review.commentCount) pending comments"
        : "Showing \(review.readCount) of \(review.commentCount) pending comments")
    if !page.drafts.isEmpty {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(page.drafts, id: \.id) { draft in
            PendingDraftRow(panel: panel, draft: draft, review: review.id, canEdit: canEdit)
            Divider()
          }
        }
      }.frame(maxHeight: 230)
    }
    if canEdit, panel.servesPullRequestMethod("SubmitPendingReview") {
      Picker("Review decision", selection: $event) {
        Text("Comment").tag(PendingReviewEvent.comment)
        Text("Approve").tag(PendingReviewEvent.approve)
        Text("Request changes").tag(PendingReviewEvent.requestChanges)
      }
      TextField("Review summary", text: $summary, selection: $selection, axis: .vertical)
        .pullRequestCompletions(text: $summary, selection: $selection)
        .lineLimit(2...6).textFieldStyle(.roundedBorder)
        .onChange(of: review.id, initial: true) {
          if seeded != review.id {
            seeded = review.id
            summary = review.body
          }
        }
      if review.commitOid != page.headSha {
        Text("The pull request changed since this review started.").foregroundStyle(.secondary)
      }
      Button("Submit review") {
        Task {
          if await panel.submitPendingReview(review, event: event, body: summary) { dismiss() }
        }
      }.disabled(busy || !panel.canSubmitReview(review, event: event, body: summary))
    }
    if canEdit, panel.servesPullRequestMethod("DiscardPendingReview") {
      Button("Discard Review…", role: .destructive) { discard(review) }.disabled(busy)
    }
  }
}

private struct PendingDraftRow: View {
  let panel: SessionPanelStore
  let draft: PendingReviewDraft
  let review: String
  let canEdit: Bool
  @State private var editing = false
  @State private var replacement = ""
  @State private var selection: TextSelection?
  @State private var delete = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let path = draft.path {
        Text(path + (draft.line.map { ":\($0)" } ?? "")).font(.caption).foregroundStyle(.secondary)
      }
      if editing {
        TextField("Draft comment", text: $replacement, selection: $selection, axis: .vertical)
          .pullRequestCompletions(text: $replacement, selection: $selection)
          .textFieldStyle(.roundedBorder)
        HStack {
          Button("Cancel") { editing = false }
          Button("Save") {
            Task {
              if await panel.editPendingDraft(draft, review: review, body: replacement) {
                editing = false
              }
            }
          }.disabled(replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      } else {
        Text(draft.body).textSelection(.enabled)
        HStack {
          if canEdit, draft.canUpdate, panel.servesPullRequestMethod("UpdatePendingReviewComment") {
            Button("Edit") {
              replacement = draft.body
              editing = true
            }
          }
          if canEdit, draft.canDelete, panel.servesPullRequestMethod("DeletePendingReviewComment") {
            Button("Delete…", role: .destructive) { delete = true }
          }
        }
      }
    }
    .disabled(panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite)
    .alert("Delete this draft comment?", isPresented: $delete) {
      Button("Cancel", role: .cancel) {}
      Button("Delete", role: .destructive) {
        Task { await panel.deletePendingDraft(draft, review: review) }
      }
    }
  }
}
