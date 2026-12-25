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
struct PendingReviewMenu {
  let panel: SessionPanelStore
  let canEdit: Bool
  private let discarding = NativeValue.local(false)
  var busy: Bool { panel.isPullRequestBusy }
  func makeView(in context: NativeViewContext) -> NativeView {
    let title =
      discarding.value
      ? "Discarding review…"
      : panel.hasUnconfirmedPullRequestWrite
        ? "Review unconfirmed"
        : panel.pendingReview.value?.review.map { "Finish review · \($0.commentCount)" } ?? "Review"
    let button = ContentAction(title, in: context) {}
    button.identify("pr-pending-review")
    let env = context.setting(\.presentationAnchor, button)
    button.invoke = {
      env.presentSheet("Review changes", size: .init(width: 460, height: 560)) {
        PendingReviewSheet(menu: self, context: $0)
      }
    }
    let command: ReviewMenuCommand? =
      if let review = panel.pendingReview.value?.review, canEdit, !busy {
        ReviewMenuCommand(
          owner: ObjectIdentifier(panel), reviewID: review.id, count: review.commentCount,
          canFinish: panel.servesPullRequestMethod("SubmitPendingReview"),
          canDiscard: panel.servesPullRequestMethod("DiscardPendingReview"),
          show: { [weak button] in
            if !busy, panel.pendingReview.value?.review == review, button?.contentIsAttached == true
            {
              button?.invoke()
            }
          },
          discard: {
            if !busy, panel.pendingReview.value?.review == review {
              discard(review, in: env.setting(\.reviewMenuSources, nil))
            }
          })
      } else { nil }
    return ReviewMenuAnchor(button, review: command, in: env)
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
private final class PendingReviewSheet: NativeSlot {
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
    (menuModel, self.context) = (menu, context)
    field = PullRequestMarkdownField("Review summary", text: summary, lines: 2...6, in: context)
    super.init(frame: .zero)
    content = NativeScrollPane(content: column)
    observation.observe { [weak self] in self?.refresh() }
  }
  private func label(_ text: String) -> NativeView { contentLabel(text, font: context.font(.body)) }
  private func refresh() {
    var children: [NativeView] = []
    if panel.offersPendingReview {
      switch panel.pendingReview {
      case .loading, .idle:
        children.append(contentCaption("Checking pending review…", symbol: "clock", in: context))
      case .failed(let error):
        children += [
          label(error.message),
          ContentAction(
            "Check again", in: context, action: asyncAction(panel.refreshPendingReview)),
        ]
      case .loaded(let page):
        if let review = page.review {
          children.append(
            label(
              page.complete
                ? "\(review.commentCount) pending comments"
                : "Showing \(review.readCount) of \(review.commentCount) pending comments"))
          if seeded != review.id {
            (seeded, currentDrafts) = (review.id, [])
            rows.removeAll()
            drafts.reset()
            if menuModel.canEdit, panel.servesPullRequestMethod("SubmitPendingReview") {
              summary.value = review.body
              field.update(text: summary, in: context)
            }
          }
          if currentDrafts != page.drafts {
            currentDrafts = page.drafts
            rows = page.drafts.keyed(by: \.id) { comment in
              rows[comment.id].flatMap { $0.draft == comment ? $0 : nil }
                ?? PendingDraftRow(menu: menuModel, draft: comment, review: review.id, in: context)
            }
            drafts.setViews(page.drafts.compactMap { rows[$0.id] })
          }
          if !page.drafts.isEmpty { children.append(draftList) }
          if menuModel.canEdit, panel.servesPullRequestMethod("SubmitPendingReview") {
            children += [picker([.comment, .approve, .requestChanges]), field]
            if review.commitOid != page.headSha {
              children.append(
                contentLabel(
                  "The pull request changed since this review started.", font: context.font(.body),
                  color: .secondaryText))
            }
            children.append(
              submitButton(
                enabled: !menuModel.busy
                  && panel.canSubmitReview(review, event: event.value, body: summary.value)
              ) { [panel, event, summary] in
                await panel.submitPendingReview(review, event: event.value, body: summary.value)
              })
          }
          if menuModel.canEdit, panel.servesPullRequestMethod("DiscardPendingReview") {
            children.append(
              ContentAction("Discard Review…", in: context.enabled(!menuModel.busy)) {
                [menuModel, context] in menuModel.discard(review, in: context, close: true)
              })
          }
        } else {
          if menuModel.canEdit && panel.servesPullRequestMethod("StartPendingReview") {
            children.append(
              ContentAction(
                "Start a review", in: context.enabled(!menuModel.busy),
                action: asyncAction(panel.startPendingReview)))
          }
          children += immediateForm()
        }
      }
    } else {
      children += immediateForm()
    }
    if let body = panel.recoveredDraftBody {
      let message =
        panel.hasUnconfirmedPullRequestWrite
        ? "Check the provider to see whether it received this comment."
        : panel.recoveredDraftReviewIsCurrent
          ? "Your review was started, but this comment wasn’t added."
          : "A comment from an earlier review is saved on this device."
      children += [
        contentDivider(), label(message), reviewText(body, font: context.font(.body)),
        ContentAction(
          panel.recoveredDraftReviewIsCurrent
            ? "Restore comment in Changes" : "Use for a new comment", in: context
        ) { [panel, context] in if panel.restorePendingDraft() { context.dismiss() } },
      ]
    }
    if let error = panel.editError {
      children.append(contentLabel(error.message, font: context.font(.body), color: .secondaryText))
    }
    column.setViews(children)
  }
  private func immediateForm() -> [NativeView] {
    guard menuModel.canEdit, !panel.immediateReviewEvents.isEmpty,
      let request = panel.detail.value?.pullRequest, let head = request.headSha
    else { return [label("No pending review.")] }
    if reviewedHead == nil { (reviewedHead, reviewedURL) = (head, request.url) }
    let events = panel.immediateReviewEvents
    var children: [NativeView] = [picker(events), field]
    let body = summary.value
    let issue = body.isEmpty ? nil : reviewCommentProblem(body: body)
    if let issue { children.append(label(issue)) }
    let changed = reviewedHead != head || reviewedURL != request.url
    if changed {
      children.append(
        ContentAction("Review current revision", in: context) { [weak self] in
          guard let self else { return }
          (reviewedHead, reviewedURL) = (head, request.url)
          refresh()
        })
    }
    let selected = events.contains(event.value) ? event.value : events[0]
    let enabled =
      !menuModel.busy && !changed && issue == nil
      && (selected == .approve || !body.trimmedText.isEmpty)
    children.append(
      submitButton(enabled: enabled) { [panel] in
        await panel.submitImmediateReview(selected, on: request.url, head: head, body: body)
      })
    return children
  }
  private func submitButton(enabled: Bool, send: @escaping @MainActor () async -> Bool)
    -> NativeView
  {
    ContentAction(
      "Submit review", in: context.enabled(enabled),
      action: asyncAction { [context] in if await send() { context.dismiss() } })
  }
  private func picker(_ events: [PendingReviewEvent]) -> ContentSegments {
    if choices == events, let decision { return decision }
    let labels = events.map {
      $0 == .approve ? "Approve" : $0 == .requestChanges ? "Request changes" : "Comment"
    }
    let control = ContentSegments(
      "Review decision", labels: labels,
      selection: NativeValue<Int>(
        get: { [event] in events.firstIndex(of: event.value) ?? 0 },
        set: { [event] in if events.indices.contains($0) { event.value = events[$0] } }),
      in: context)
    (decision, choices) = (control, events)
    return control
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
    (self.draft, self.review, menuModel, self.context) = (draft, review, menu, context)
    super.init(frame: .zero)
    content = column
    observation.observe { [weak self] in self?.refresh() }
  }
  private func refresh() {
    var children: [NativeView] = []
    if let path = draft.path {
      children.append(
        contentLabel(
          path + (draft.line.map { ":\($0)" } ?? ""), font: context.font(.caption1),
          color: .secondaryText))
    }
    let env = context.enabled(!menuModel.busy)
    var barViews: [NativeView] = []
    if editing.value {
      field.editor.setEditable(env.isEnabled)
      children.append(field)
      barViews.append(ContentAction("Cancel", in: env) { [editing] in editing.value = false })
      let canSave = env.isEnabled && !replacement.value.trimmedText.isEmpty
      barViews.append(
        ContentAction("Save", in: env.enabled(canSave)) { [weak self] in
          guard let self else { return }
          let body = replacement.value
          Task { [draft, panel, review, editing] in
            if await panel.editPendingDraft(draft, review: review, body: body) {
              editing.value = false
            }
          }
        })
    } else {
      children.append(reviewText(draft.body, font: context.font(.body)))
      if menuModel.canEdit {
        if draft.canUpdate, panel.servesPullRequestMethod("UpdatePendingReviewComment") {
          barViews.append(
            ContentAction("Edit", in: env) { [weak self] in
              guard let self else { return }
              replacement.value = draft.body
              field.update(text: replacement, in: context)
              editing.value = true
            })
        }
        if draft.canDelete, panel.servesPullRequestMethod("DeletePendingReviewComment") {
          barViews.append(
            ContentAction("Delete…", in: env) { [context, panel, draft, review] in
              context.confirm(
                "Delete this draft comment?", message: "", accept: "Delete", destructive: true,
                action: asyncAction { await panel.deletePendingDraft(draft, review: review) })
            })
        }
      }
    }
    if !barViews.isEmpty { children.append(NativeStack(.horizontal, spacing: 8, views: barViews)) }
    children.append(contentDivider())
    column.setViews(children)
  }
}
struct PublishedCommentControl {
  let panel: SessionPanelStore
  let target: PublishedCommentTarget
  let id: String
  let canEdit: Bool
  static func view(
    _ panel: SessionPanelStore, canEdit: Bool, thread: String?, id: String,
    in context: NativeViewContext = .init()
  ) -> NativeView? {
    panel.publishedComment(thread: thread, id: id).map {
      Self(panel: panel, target: $0, id: id, canEdit: canEdit).makeView(in: context)
    }
  }
  private static let choices = [
    ("THUMBS_UP", "👍", "Thumbs up"), ("THUMBS_DOWN", "👎", "Thumbs down"), ("LAUGH", "😄", "Laugh"),
    ("HOORAY", "🎉", "Hooray"), ("CONFUSED", "😕", "Confused"), ("HEART", "❤️", "Heart"),
    ("ROCKET", "🚀", "Rocket"), ("EYES", "👀", "Eyes"),
  ]
  private var busy: Bool { panel.isPullRequestBusy }
  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 6)
    let env = context.setting(\.presentationAnchor, line).enabled(!busy)
    for item in target.rights.reactions {
      guard let choice = Self.choices.first(where: { $0.0 == item.content }) else { continue }
      let label = contentLabel("\(choice.1) \(item.count)", font: context.font(.caption1))
      label.explain(choice.2)
      label.describeContent("\(choice.2), \(item.count)")
      line.append(label)
    }
    guard canEdit else { return line }
    if target.rights.canReact,
      panel.servesPullRequestMethod("AddReaction")
        || panel.servesPullRequestMethod("RemoveReaction")
    {
      line.append(
        contentMenu("React", symbol: "face.smiling", in: env) {
          Self.choices.compactMap { choice in
            let reacted =
              target.rights.reactions.first { $0.content == choice.0 }?.viewerReacted == true
            guard panel.servesPullRequestMethod(reacted ? "RemoveReaction" : "AddReaction") else {
              return nil
            }
            return .item(
              "\(reacted ? "Remove" : "Add") \(choice.1) \(choice.2)",
              asyncAction {
                await panel.reactToPublishedComment(
                  target, id: id, content: choice.0, add: !reacted)
              })
          }
        })
    }
    if target.rights.canEdit, panel.servesPullRequestMethod("EditComment") {
      line.append(
        ContentAction("Edit", in: env) {
          env.presentSheet("Edit comment", size: CGSize(width: 460, height: 340), showsDone: false)
          { sheetEnv in
            let draft = NativeValue.local(target.body)
            let field = PullRequestMarkdownField(
              "Edit comment", text: draft, lines: 5...12, in: sheetEnv)
            let controls = ObservedContent {
              let (column, problem) = (
                NativeStack(spacing: 12), reviewCommentProblem(body: draft.value)
              )
              if let issue = problem ?? panel.editError?.message {
                column.append(
                  contentLabel(issue, font: sheetEnv.font(.body), color: .secondaryText))
              }
              let canSave = !busy && problem == nil && !draft.value.trimmedText.isEmpty
              column.append(
                NativeStack(
                  .horizontal, spacing: 8,
                  views: [
                    ContentAction("Cancel", in: sheetEnv, action: sheetEnv.dismiss),
                    ContentAction(
                      "Save changes", in: sheetEnv.enabled(canSave),
                      action: asyncAction {
                        if await panel.editPublishedComment(target, id: id, body: draft.value) {
                          sheetEnv.dismiss()
                        }
                      }),
                  ]))
              return column
            }
            return NativeScrollPane(
              content: NativeStack(
                spacing: 12, insets: .init(horizontal: 16, vertical: 16), views: [field, controls]))
          }
        })
    }
    if target.rights.canDelete, panel.servesPullRequestMethod("DeleteComment") {
      line.append(
        ContentAction("Delete", in: env) {
          env.confirm(
            "Delete this comment?",
            message: "This removes the published comment from the pull request.",
            accept: "Delete comment", destructive: true,
            action: asyncAction { await panel.deletePublishedComment(target, id: id) })
        })
    }
    return line
  }
}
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
      && lhs.canFinish == rhs.canFinish && lhs.canDiscard == rhs.canDiscard
  }
}
@Observable final class ReviewMenuSources {
  private struct Entry {
    weak var owner: ReviewMenuAnchor?
    let tab: String
  }
  @ObservationIgnored private var sources: [Entry] = []
  @ObservationIgnored private var pending = false
  @ObservationIgnored private var stackRevisions: [String: [String?]] = [:]
  private var reviews: [String: ReviewMenuCommand] = [:]
  private var menus: [String: PullRequestTabCommands] = [:]
  func needsStack(tab: String, revision: [String?]) -> Bool {
    guard stackRevisions[tab] != revision else { return false }
    stackRevisions[tab] = revision
    return true
  }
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
    Task { @MainActor [weak self] in
      guard let self else { return }
      pending = false
      let visible = Set(sources.map(\.tab))
      stackRevisions = stackRevisions.filter { visible.contains($0.key) }
      var (nextReviews, nextMenus) = (
        [String: ReviewMenuCommand](), [String: PullRequestTabCommands]()
      )
      for entry in sources {
        if let review = entry.owner?.review { nextReviews[entry.tab] = review }
        if let menu = entry.owner?.commands { nextMenus[entry.tab] = menu }
      }
      if reviews != nextReviews { reviews = nextReviews }
      if menus != nextMenus { menus = nextMenus }
    }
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
    (self.review, commands) = (review, menu)
    super.init(frame: .zero)
    content = view
    let (registry, tab) = (context.reviewMenuSources, context.reviewTabID)
    attachmentDidChange = { [weak self, weak registry] attached in
      guard let self else { return }
      if attached { onAttach?() }
      if let tab { registry?.set(self, tab: tab, attached: attached) }
    }
  }
}
/// Servers whose desktop onboarding just connected this Mac as a host.
@MainActor @Observable
public final class ImportReviewRequests {
  /// The app's requests.
  public static let shared = ImportReviewRequests()
  private var servers: Set<String> = []
  /// Asks `serverURL`'s window for the review.
  public func request(_ serverURL: String) { servers.insert(ServerChoice.normalizedID(serverURL)) }
  /// Whether `serverURL`'s window owes a review.
  public func isRequested(_ serverURL: String) -> Bool {
    servers.contains(ServerChoice.normalizedID(serverURL))
  }
  /// The review was shown.
  public func done(_ serverURL: String) { servers.remove(ServerChoice.normalizedID(serverURL)) }
}
final class ImportReviewPresenter {
  let connection: ConnectionStore
  private let requests = NativeObservation()
  private let phase = NativeObservation()
  private var sheet: NativeSheet?
  private var load: Task<Void, Never>?
  private var store: ImportReviewStore?
  init(connection: ConnectionStore) { self.connection = connection }
  isolated deinit { load?.cancel() }
  func update(in context: NativeViewContext) {
    requests.bind(
      { [connection] () -> String? in
        guard let server = connection.connectedServer?.baseUrl,
          connection.pages?.offered?.importReview == true,
          ImportReviewRequests.shared.isRequested(server)
        else { return nil }
        return server
      },
      update: { [weak self] server in
        guard let self, let server, sheet == nil else { return }
        guard let host = connection.sessionList.thisMachineHostID(),
          UserDefaults.standard.object(forKey: "omnigent:imports-reviewed:\(host)") == nil
        else {
          ImportReviewRequests.shared.done(server)
          return
        }
        guard let review = connection.importReview(hostID: host) else { return }
        store = review
        sheet = context.presentSheet(
          "Your setup is ready", size: CGSize(width: 520, height: 520), showsDone: false,
          onDismiss: { [weak self, weak review] in
            guard let self, let review, store === review else { return }
            sheet = nil
            stopReview()
            UserDefaults.standard.set(
              Date.now.ISO8601Format(), forKey: "omnigent:imports-reviewed:\(host)")
            ImportReviewRequests.shared.done(server)
          },
          content: { [phase] values in
            let slot = NativeSlot(content: nil)
            phase.bind { () -> ImportReviewPhase in
              switch review.phase {
              case .connecting: .connecting
              case .checking: .checking
              case .failed(let message): .failed(message)
              case .loaded(let report):
                .loaded(
                  hostName: report.hostName,
                  harnesses: report.harnesses.map {
                    ImportReviewHarnessState(
                      id: $0.harness, label: $0.label, credential: $0.credential,
                      mcpServers: $0.mcpServers, skills: $0.skills, plugins: $0.plugins,
                      notices: $0.notices)
                  })
              }
            } update: { [weak slot] latest in
              slot?.mount(
                ImportReviewView(
                  phase: latest,
                  seeMore: context.openSettingsAt.map { open in
                    {
                      values.dismiss()
                      open(.server(url: server, pane: .harnesses))
                    }
                  }, confirm: values.dismiss), in: values)
            }
            return slot
          })
        if sheet != nil { load = Task { await review.load() } } else { stopReview() }
      })
  }
  private func stopReview() {
    phase.cancel()
    load?.cancel()
    (load, store) = (nil, nil)
  }
  func stop() {
    requests.cancel()
    stopReview()
    sheet?.dismiss()
    sheet = nil
  }
}
