import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Review actions bound to one rendered pull request.
struct PendingReviewMenu {
  let panel: SessionPanelStore
  let canEdit: Bool
  private let discarding = NativeValue.local(false)

  var busy: Bool { panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite }
  private var title: String {
    if discarding.value { return "Discarding review…" }
    if panel.hasUnconfirmedPullRequestWrite { return "Review unconfirmed" }
    if let review = panel.pendingReview.value?.review {
      return "Finish review · \(review.commentCount)"
    }
    return "Review"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let button = ContentAction(title, in: context) {}
    button.identify("pr-pending-review")
    var environment = context
    environment.presentationAnchor = button
    button.invoke = {
      environment.presentSheet("Review changes", size: .init(width: 460, height: 560)) {
        PendingReviewSheet(menu: self, context: $0)
      }
    }
    let command: ReviewMenuCommand?
    if let review = panel.pendingReview.value?.review, canEdit, !busy {
      var source = environment
      source.reviewMenuSources = nil
      let prompt = source
      command = ReviewMenuCommand(
        owner: ObjectIdentifier(panel), reviewID: review.id, count: review.commentCount,
        canFinish: panel.servesPullRequestMethod("SubmitPendingReview"),
        canDiscard: panel.servesPullRequestMethod("DiscardPendingReview"),
        show: { [weak button] in
          guard !busy, panel.pendingReview.value?.review == review,
            button?.contentIsAttached == true
          else { return }
          button?.invoke()
        },
        discard: {
          guard !busy, panel.pendingReview.value?.review == review else { return }
          discard(review, in: prompt)
        })
    } else {
      command = nil
    }
    return ReviewMenuAnchor(button, review: command, in: environment)
  }

  func discard(_ review: PendingReviewSummary, in context: NativeViewContext, close: Bool = false) {
    context.confirm(
      "Discard your pending review?",
      message: "This will delete the pending review and its \(review.commentCount) draft comments.",
      accept: "Discard Review", destructive: true
    ) {
      discarding.value = true
      Task {
        if await panel.discardPendingReview(review), close { context.dismiss() }
        discarding.value = false
      }
    }
  }
}

final class PendingReviewSheet: NativeSlot {
  private let menuModel: PendingReviewMenu
  private var panel: SessionPanelStore { menuModel.panel }
  private let context: NativeViewContext
  private let observation = NativeObservation()
  private let column = NativeStack(spacing: 12, insets: .init(horizontal: 16, vertical: 16))
  private let summary = NativeValue.local("")
  private let event = NativeValue.local(PendingReviewEvent.comment)
  private let field: PullRequestMarkdownField
  private let drafts = NativeStack(spacing: 8)
  private lazy var draftList = NativeScrollPane(content: drafts, maximumHeight: 230)
  private var currentDrafts: [PendingReviewDraft] = []
  private var rows: [String: PendingDraftRow] = [:]
  private var seeded: String?
  private var reviewedHead: String?
  private var reviewedURL: String?
  private var choices: [PendingReviewEvent] = []
  private var decision: ContentSegments?

  init(menu: PendingReviewMenu, context: NativeViewContext) {
    menuModel = menu
    self.context = context
    field = PullRequestMarkdownField("Review summary", text: summary, lines: 2...6, in: context)
    super.init(frame: .zero)
    content = NativeScrollPane(content: column)
    observation.observe { [weak self] in self?.refresh() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refresh() {
    var children: [NativeView] = []
    if panel.offersPendingReview {
      switch panel.pendingReview {
      case .loading, .idle:
        children.append(contentCaption("Checking pending review…", symbol: "clock", in: context))
      case .failed(let error):
        children.append(label(error.message))
        children.append(
          ContentAction("Check again", in: context) { [panel] in
            Task { await panel.refreshPendingReview() }
          })
      case .loaded(let page):
        if let review = page.review {
          children.append(contentsOf: reviewContent(page, review))
        } else {
          if menuModel.canEdit && panel.servesPullRequestMethod("StartPendingReview") {
            let start = ContentAction("Start a review", in: context) { [panel] in
              Task { await panel.startPendingReview() }
            }
            start.isEnabled = !menuModel.busy
            children.append(start)
          }
          children.append(contentsOf: immediateForm())
        }
      }
    } else {
      children.append(contentsOf: immediateForm())
    }
    if let body = panel.recoveredDraftBody { children.append(contentsOf: recovery(body)) }
    if let error = panel.editError {
      children.append(contentLabel(error.message, font: context.font(.body), color: .secondaryText))
    }
    column.setViews(children)
  }

  private func label(_ text: String) -> NativeView {
    contentLabel(text, font: context.font(.body))
  }

  private func immediateForm() -> [NativeView] {
    guard menuModel.canEdit, !panel.immediateReviewEvents.isEmpty,
      let request = panel.detail.value?.pullRequest, let head = request.headSha
    else { return [label("No pending review.")] }
    if reviewedHead == nil {
      reviewedHead = head
      reviewedURL = request.url
    }
    let events = panel.immediateReviewEvents
    var children: [NativeView] = [picker(events), field]
    let body = summary.value
    let issue = body.isEmpty ? nil : reviewCommentProblem(body: body)
    if let issue { children.append(label(issue)) }
    let changed = reviewedHead != head || reviewedURL != request.url
    if changed {
      children.append(
        ContentAction("Review current revision", in: context) { [weak self] in
          self?.reviewedHead = head
          self?.reviewedURL = request.url
          self?.refresh()
        })
    }
    let selected = events.contains(event.value) ? event.value : events[0]
    let submit = ContentAction("Submit review", in: context) { [panel, context] in
      Task {
        if await panel.submitImmediateReview(selected, on: request.url, head: head, body: body) {
          context.dismiss()
        }
      }
    }
    submit.isEnabled =
      !menuModel.busy && !changed && issue == nil
      && (selected == .approve || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    children.append(submit)
    return children
  }

  private func picker(_ events: [PendingReviewEvent]) -> ContentSegments {
    if choices == events, let decision { return decision }
    let labels = events.map { choice in
      choice == .approve ? "Approve" : choice == .requestChanges ? "Request changes" : "Comment"
    }
    let value = NativeValue<Int>(
      get: { [event] in events.firstIndex(of: event.value) ?? 0 },
      set: { [event] index in
        if events.indices.contains(index) { event.value = events[index] }
      })
    let control = ContentSegments("Review decision", labels: labels, selection: value, in: context)
    decision = control
    choices = events
    return control
  }

  private func reviewContent(_ page: PendingReviewPage, _ review: PendingReviewSummary)
    -> [NativeView]
  {
    var children: [NativeView] = [
      label(
        page.complete
          ? "\(review.commentCount) pending comments"
          : "Showing \(review.readCount) of \(review.commentCount) pending comments")
    ]
    if seeded != review.id {
      seeded = review.id
      rows.removeAll()
      currentDrafts = []
      drafts.reset()
      if menuModel.canEdit, panel.servesPullRequestMethod("SubmitPendingReview") {
        summary.value = review.body
        field.update(text: summary, in: context)
      }
    }
    updateRows(page.drafts, review: review.id)
    if !page.drafts.isEmpty {
      children.append(draftList)
    }
    if menuModel.canEdit, panel.servesPullRequestMethod("SubmitPendingReview") {
      children.append(picker([.comment, .approve, .requestChanges]))
      children.append(field)
      if review.commitOid != page.headSha {
        children.append(
          contentLabel(
            "The pull request changed since this review started.",
            font: context.font(.body), color: .secondaryText))
      }
      let submit = ContentAction("Submit review", in: context) { [panel, event, summary, context] in
        let choice = event.value
        let body = summary.value
        Task {
          if await panel.submitPendingReview(review, event: choice, body: body) {
            context.dismiss()
          }
        }
      }
      submit.isEnabled =
        !menuModel.busy && panel.canSubmitReview(review, event: event.value, body: summary.value)
      children.append(submit)
    }
    if menuModel.canEdit, panel.servesPullRequestMethod("DiscardPendingReview") {
      let discard = ContentAction("Discard Review…", in: context) { [menuModel, context] in
        menuModel.discard(review, in: context, close: true)
      }
      discard.isEnabled = !menuModel.busy
      children.append(discard)
    }
    return children
  }

  private func updateRows(_ comments: [PendingReviewDraft], review: String) {
    guard currentDrafts != comments else { return }
    currentDrafts = comments
    var next: [String: PendingDraftRow] = [:]
    for comment in comments {
      if let row = rows[comment.id], row.draft == comment {
        next[comment.id] = row
      } else {
        next[comment.id] = PendingDraftRow(
          menu: menuModel, draft: comment, review: review, in: context)
      }
    }
    rows = next
    drafts.setViews(comments.compactMap { rows[$0.id] })
  }

  private func recovery(_ text: String) -> [NativeView] {
    let message: String
    if panel.hasUnconfirmedPullRequestWrite {
      message = "Check the provider to see whether it received this comment."
    } else if panel.recoveredDraftReviewIsCurrent {
      message = "Your review was started, but this comment wasn’t added."
    } else {
      message = "A comment from an earlier review is saved on this device."
    }
    let button = ContentAction(
      panel.recoveredDraftReviewIsCurrent ? "Restore comment in Changes" : "Use for a new comment",
      in: context
    ) { [panel, context] in
      if panel.restorePendingDraft() { context.dismiss() }
    }
    return [contentDivider(), label(message), reviewText(text, font: context.font(.body)), button]
  }
}

private final class PendingDraftRow: NativeSlot {
  let draft: PendingReviewDraft
  private let menuModel: PendingReviewMenu
  private let review: String
  private let context: NativeViewContext
  private var panel: SessionPanelStore { menuModel.panel }
  private let column = NativeStack(spacing: 4)
  private let observation = NativeObservation()
  private let replacement = NativeValue.local("")
  private let editing = NativeValue.local(false)
  private lazy var field = PullRequestMarkdownField("Draft comment", text: replacement, in: context)

  init(
    menu: PendingReviewMenu, draft: PendingReviewDraft, review: String,
    in context: NativeViewContext
  ) {
    self.draft = draft
    self.review = review
    menuModel = menu
    self.context = context
    super.init(frame: .zero)
    content = column
    observation.observe { [weak self] in self?.refresh() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refresh() {
    var children: [NativeView] = []
    if let path = draft.path {
      let name = path + (draft.line.map { ":\($0)" } ?? "")
      children.append(contentLabel(name, font: context.font(.caption1), color: .secondaryText))
    }
    var environment = context
    environment.isEnabled = !menuModel.busy
    let bar = NativeStack(.horizontal, spacing: 8)
    if editing.value {
      field.editor.setEditable(environment.isEnabled)
      children.append(field)
      bar.append(ContentAction("Cancel", in: environment) { [editing] in editing.value = false })
      let save = ContentAction("Save", in: environment) { [weak self] in self?.save() }
      save.isEnabled =
        environment.isEnabled
        && !replacement.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      bar.append(save)
    } else {
      children.append(reviewText(draft.body, font: context.font(.body)))
      addDraftActions(to: bar, in: environment)
    }
    if !bar.subviews.isEmpty { children.append(bar) }
    children.append(contentDivider())
    column.setViews(children)
  }

  private func save() {
    let body = replacement.value
    Task { [draft, panel, review, editing] in
      if await panel.editPendingDraft(draft, review: review, body: body) {
        editing.value = false
      }
    }
  }

  private func addDraftActions(to bar: NativeStack, in environment: NativeViewContext) {
    if menuModel.canEdit, draft.canUpdate,
      panel.servesPullRequestMethod("UpdatePendingReviewComment")
    {
      bar.append(
        ContentAction("Edit", in: environment) { [weak self] in
          guard let self else { return }
          self.replacement.value = self.draft.body
          self.field.update(text: self.replacement, in: self.context)
          self.editing.value = true
        })
    }
    if menuModel.canEdit, draft.canDelete,
      panel.servesPullRequestMethod("DeletePendingReviewComment")
    {
      bar.append(
        ContentAction("Delete…", in: environment) { [context, panel, draft, review] in
          context.confirm(
            "Delete this draft comment?", message: "", accept: "Delete", destructive: true
          ) {
            Task { await panel.deletePendingDraft(draft, review: review) }
          }
        })
    }
  }
}
