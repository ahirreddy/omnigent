import CoreGraphics
import Foundation
public import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Pending Review Menu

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

// MARK: - Published Comment Control

/// The published comment’s counts and actions authorized by the host.
struct PublishedCommentControl {
  let panel: SessionPanelStore
  let target: PublishedCommentTarget
  let id: String
  let canEdit: Bool
  static func view(
    _ panel: SessionPanelStore, canEdit: Bool, thread: String?, id: String,
    in context: NativeViewContext = .init()
  )
    -> NativeView?
  {
    guard let target = panel.publishedComment(thread: thread, id: id) else { return nil }
    return Self(panel: panel, target: target, id: id, canEdit: canEdit).makeView(in: context)
  }

  private static let choices = [
    ("THUMBS_UP", "👍", "Thumbs up"), ("THUMBS_DOWN", "👎", "Thumbs down"),
    ("LAUGH", "😄", "Laugh"), ("HOORAY", "🎉", "Hooray"), ("CONFUSED", "😕", "Confused"),
    ("HEART", "❤️", "Heart"), ("ROCKET", "🚀", "Rocket"), ("EYES", "👀", "Eyes"),
  ]

  private var busy: Bool { panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite }

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 6)
    var environment = context
    environment.presentationAnchor = line
    environment.isEnabled = context.isEnabled && !busy
    for item in target.rights.reactions {
      guard let choice = Self.choices.first(where: { $0.0 == item.content }) else { continue }
      let label = contentLabel("\(choice.1) \(item.count)", font: context.font(.caption1))
      label.explain(choice.2)
      label.describeContent("\(choice.2), \(item.count)")
      line.append(label)
    }
    if canEdit && target.rights.canReact
      && (panel.servesPullRequestMethod("AddReaction")
        || panel.servesPullRequestMethod("RemoveReaction"))
    {
      line.append(contentMenu("React", symbol: "face.smiling", in: environment) { reactions })
    }
    if canEdit, target.rights.canEdit, panel.servesPullRequestMethod("EditComment") {
      line.append(
        ContentAction("Edit", in: environment) {
          environment.presentSheet(
            "Edit comment", size: CGSize(width: 460, height: 340), showsDone: false, content: editor
          )
        })
    }
    if canEdit, target.rights.canDelete, panel.servesPullRequestMethod("DeleteComment") {
      line.append(
        ContentAction("Delete", in: environment) {
          environment.confirm(
            "Delete this comment?",
            message: "This removes the published comment from the pull request.",
            accept: "Delete comment", destructive: true
          ) {
            Task { await panel.deletePublishedComment(target, id: id) }
          }
        })
    }
    return line
  }

  private var reactions: [TabMenuEntry] {
    Self.choices.compactMap { choice in
      let reacted = target.rights.reactions.first { $0.content == choice.0 }?.viewerReacted == true
      guard panel.servesPullRequestMethod(reacted ? "RemoveReaction" : "AddReaction") else {
        return nil
      }
      return .action(
        .init(title: "\(reacted ? "Remove" : "Add") \(choice.1) \(choice.2)") {
          Task {
            await panel.reactToPublishedComment(target, id: id, content: choice.0, add: !reacted)
          }
        })
    }
  }

  func editor(in context: NativeViewContext) -> NativeView {
    let draft = NativeValue.local(target.body)
    let field = PullRequestMarkdownField("Edit comment", text: draft, lines: 5...12, in: context)
    let controls = ObservedContent {
      let column = NativeStack(spacing: 12)
      let problem = reviewCommentProblem(body: draft.value)
      if let issue = problem ?? panel.editError?.message {
        column.append(contentLabel(issue, font: context.font(.body), color: .secondaryText))
      }
      let cancel = ContentAction("Cancel", in: context, action: context.dismiss)
      let save = ContentAction("Save changes", in: context) {
        let body = draft.value
        Task {
          if await panel.editPublishedComment(target, id: id, body: body) { context.dismiss() }
        }
      }
      save.isEnabled =
        !busy && problem == nil
        && !draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      column.append(NativeStack(.horizontal, spacing: 8, views: [cancel, save]))
      return column
    }
    return NativeScrollPane(
      content: NativeStack(
        spacing: 12, insets: .init(horizontal: 16, vertical: 16), views: [field, controls]))
  }
}

// MARK: - Review Menu Preference

extension NativeViewContext {
  var reviewTabID: String? {
    get { self[ReviewTabKey.self] }
    set { self[ReviewTabKey.self] = newValue }
  }

  var reviewMenuSources: ReviewMenuSources? {
    get { self[ReviewSourcesKey.self] }
    set { self[ReviewSourcesKey.self] = newValue }
  }

  private enum ReviewTabKey: NativeContextKey { static let defaultValue: String? = nil }
  private enum ReviewSourcesKey: NativeContextKey {
    static let defaultValue: ReviewMenuSources? = nil
  }
}

/// The selected tab can present its review sheet or its destructive confirmation.
struct ReviewMenuCommand: Equatable, Sendable {
  let owner: ObjectIdentifier
  let reviewID: String
  let count: UInt32
  let canFinish: Bool
  let canDiscard: Bool
  let show: @MainActor @Sendable () -> Void
  let discard: @MainActor @Sendable () -> Void

  func perform(_ target: PaletteTarget) {
    if target == .finishReview, canFinish { show() }
    if target == .discardReview, canDiscard { discard() }
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.owner == rhs.owner && lhs.reviewID == rhs.reviewID && lhs.count == rhs.count
      && lhs.canFinish == rhs.canFinish
      && lhs.canDiscard == rhs.canDiscard
  }
}

/// A window's palette sees only commands from controls actually attached to their tab.
@Observable final class ReviewMenuSources {
  private struct Entry {
    weak var owner: ReviewMenuAnchor?
    let tab: String
  }

  @ObservationIgnored private var sources: [Entry] = []
  @ObservationIgnored private var pending = false
  @ObservationIgnored private var stackRevisions: [String: [String?]] = [:]

  func needsStack(tab: String, revision: [String?]) -> Bool {
    guard stackRevisions[tab] != revision else { return false }
    stackRevisions[tab] = revision
    return true
  }

  private var reviews: [String: ReviewMenuCommand] = [:]
  private var menus: [String: PullRequestTabCommands] = [:]

  func review(_ tabID: String?) -> ReviewMenuCommand? {
    guard let tabID else { return nil }
    _ = reviews[tabID]
    return sources.last { $0.tab == tabID && $0.owner?.review != nil }?.owner?.review
  }

  func pullRequest(_ tabID: String?) -> PullRequestTabCommands? {
    guard let tabID else { return nil }
    _ = menus[tabID]
    return sources.last { $0.tab == tabID && $0.owner?.commands != nil }?.owner?.commands
  }

  fileprivate func set(_ anchor: ReviewMenuAnchor, tab: String, attached: Bool) {
    sources.removeAll { $0.owner == nil || $0.owner === anchor }
    if attached { sources.append(Entry(owner: anchor, tab: tab)) }
    guard !pending else { return }
    pending = true
    Task { @MainActor [weak self] in self?.publish() }
  }

  /// Reparenting a control can detach and attach it in the same layout pass.
  private func publish() {
    pending = false
    let visible = Set(sources.map(\.tab))
    stackRevisions = stackRevisions.filter { visible.contains($0.key) }
    var nextReviews: [String: ReviewMenuCommand] = [:]
    var nextMenus: [String: PullRequestTabCommands] = [:]
    for entry in sources {
      if let review = entry.owner?.review { nextReviews[entry.tab] = review }
      if let menu = entry.owner?.commands { nextMenus[entry.tab] = menu }
    }
    if reviews != nextReviews { reviews = nextReviews }
    if menus != nextMenus { menus = nextMenus }
  }
}

final class ReviewMenuAnchor: NativeSlot {
  var onAttach: (@MainActor () -> Void)?
  let review: ReviewMenuCommand?
  let commands: PullRequestTabCommands?

  init(
    _ view: NativeView, review: ReviewMenuCommand? = nil, menu: PullRequestTabCommands? = nil,
    in context: NativeViewContext
  ) {
    self.review = review
    self.commands = menu
    super.init(frame: .zero)
    content = view
    let registry = context.reviewMenuSources
    let tab = context.reviewTabID
    attachmentDidChange = { [weak self, weak registry] attached in
      guard let self else { return }
      if attached { self.onAttach?() }
      if let tab { registry?.set(self, tab: tab, attached: attached) }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

// MARK: - Import Review Presenter

/// Servers whose desktop onboarding just connected this Mac as a host, so their window reviews
/// what the host carries over (the web's `requestImportReview` after onboarding).
@MainActor
@Observable
public final class ImportReviewRequests {
  /// The app's requests.
  public static let shared = ImportReviewRequests()
  private var servers: Set<String> = []

  /// Asks `serverURL`'s window for the review.
  public func request(_ serverURL: String) { servers.insert(Self.key(serverURL)) }

  /// Whether `serverURL`'s window owes a review.
  public func isRequested(_ serverURL: String) -> Bool { servers.contains(Self.key(serverURL)) }

  /// The review was shown.
  public func done(_ serverURL: String) { servers.remove(Self.key(serverURL)) }

  private static func key(_ url: String) -> String {
    var key = url.lowercased()
    while key.hasSuffix("/") { key.removeLast() }
    return key
  }
}

/// The review's per-device memory, as the web's `omnigent:imports-reviewed:<host>`: Confirm and
/// closing both count, and a host reviewed here is never reviewed again.
enum ImportReviewMemory {
  static func key(_ hostID: String) -> String { "omnigent:imports-reviewed:\(hostID)" }

  static func isReviewed(_ hostID: String, defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: key(hostID)) != nil
  }

  static func markReviewed(_ hostID: String, defaults: UserDefaults = .standard) {
    defaults.set(Date.now.ISO8601Format(), forKey: key(hostID))
  }
}

extension ImportReviewStore.Phase {
  /// The review's view state.
  var view: ImportReviewPhase {
    switch self {
    case .connecting: .connecting
    case .checking: .checking
    case .failed(let message): .failed(message)
    case .loaded(let review):
      .loaded(
        hostName: review.hostName,
        harnesses: review.harnesses.map {
          ImportReviewHarnessState(
            id: $0.harness, label: $0.label, credential: $0.credential,
            mcpServers: $0.mcpServers, skills: $0.skills, plugins: $0.plugins,
            notices: $0.notices)
        })
    }
  }
}

/// Shows the import review over a server's window when onboarding asked for it, the server has
/// `import_review` on, and this Mac's host wasn't reviewed here before.
final class ImportReviewPresenter {
  let connection: ConnectionStore
  private let requests = NativeObservation()
  private let phase = NativeObservation()
  private var sheet: NativeSheet?
  private var load: Task<Void, Never>?
  private var store: ImportReviewStore?

  init(connection: ConnectionStore) { self.connection = connection }

  func update(in context: NativeViewContext) {
    requests.bind { [connection] () -> String? in
      guard let server = connection.connectedServer?.baseUrl,
        connection.pages?.offered?.importReview == true,
        ImportReviewRequests.shared.isRequested(server)
      else { return nil }
      return server
    } update: { [weak self] server in
      guard let self, let server, self.sheet == nil else { return }
      self.present(for: server, in: context)
    }
  }

  private func present(for server: String, in context: NativeViewContext) {
    guard let host = connection.sessionList.thisMachineHostID(),
      !ImportReviewMemory.isReviewed(host)
    else {
      ImportReviewRequests.shared.done(server)
      return
    }
    guard let review = connection.importReview(hostID: host) else { return }
    store = review
    sheet = context.presentSheet(
      "Your setup is ready", size: CGSize(width: 520, height: 520),
      showsDone: false,
      onDismiss: { [weak self, weak review] in
        guard let self, let review, self.store === review else { return }
        self.sheet = nil
        self.stopReview()
        ImportReviewMemory.markReviewed(host)
        ImportReviewRequests.shared.done(server)
      },
      content: { [phase] values in
        let slot = NativeSlot(frame: .zero)
        phase.bind {
          review.phase.view
        } update: { [weak slot] latest in
          guard let slot else { return }
          let form = ImportReviewView(
            phase: latest,
            seeMore: context.openSettingsAt.map { open in
              {
                values.dismiss()
                open(.server(url: server, pane: .harnesses))
              }
            }, confirm: values.dismiss)
          if let view = slot.content {
            form.update(view, in: values)
          } else {
            slot.content = form.makeView(in: values)
          }
        }
        return slot
      })
    if sheet != nil { load = Task { await review.load() } } else { stopReview() }
  }

  private func stopReview() {
    phase.cancel()
    load?.cancel()
    load = nil
    store = nil
  }

  func stop() {
    requests.cancel()
    stopReview()
    sheet?.dismiss()
    sheet = nil
  }

  isolated deinit { load?.cancel() }
}
