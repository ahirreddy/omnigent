public import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The Pull Requests tab: the session's linked PRs with Link and Refresh, or the one the user
/// opened (``PullRequestDetailView``).
public struct PullRequestsPanel {
  let state: PullRequestsPanelState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  let refresh: (@MainActor () -> Void)?

  fileprivate let autoSelectSingle: Bool

  /// The pull request list or detail in a session inspector or its own tab.
  public init(
    state: PullRequestsPanelState, extras: PullRequestPanelExtras = PullRequestPanelExtras(),
    open: (@MainActor (URL) -> Void)?, refresh: (@MainActor () -> Void)?,
    autoSelectSingle: Bool = true
  ) {
    self.state = state
    self.extras = extras
    self.open = open
    self.refresh = refresh
    self.autoSelectSingle = autoSelectSingle
  }

  fileprivate var soleURL: String? {
    guard case .loaded(let pullRequests, _) = state, pullRequests.count == 1 else { return nil }
    return pullRequests.first?.url
  }

  fileprivate var listCount: Int {
    if case .loaded(let pullRequests, _) = state { return pullRequests.count }
    return 0
  }

  /// Builds the pull request panel for the current workspace.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let panel = RequestPanelContent(frame: .zero)
    update(panel, in: context)
    return panel
  }

  /// Refreshes the pull request list and its available actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestPanelContent)?.show(self, in: context)
  }
}

private final class RequestPanelContent: NativeLayoutView {
  private let remote = NativeSlot(frame: .zero)
  private let body = NativeSlot(frame: .zero)
  private let activity = VisibleActivity()
  private let images = PullRequestImagePage(reader: nil)
  private var source: PullRequestsPanel?
  private var context = NativeViewContext()
  private var availability: SessionHostAvailability?
  private var soleURL: String?
  private var refresh: Task<Void, Never>?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let stack = NativeStack(views: [remote])
    stack.append(body, share: 1)
    addSubview(stack)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      self.refresh?.cancel()
      if attached {
        self.refresh = Task { [weak self] in
          guard !Task.isCancelled else { return }
          self?.source?.refresh?()
        }
      }
      self.updateActivity()
    }
  }

  isolated deinit { refresh?.cancel() }

  func show(_ source: PullRequestsPanel, in context: NativeViewContext) {
    self.source = source
    let extras = source.extras
    self.context = context
    self.context.presentationAnchor = self
    self.context.pullRequestMarkdownSearch = extras.markdownSearch
    remote.content = PullRequestBaseRemotePicker(extras: extras).makeView(in: self.context)
    images.update(reader: extras.detail == nil ? nil : extras.imageReader)
    if let detail = extras.detail {
      let page = PullRequestDetailView(
        content: detail, extras: extras, listCount: source.listCount, open: source.open)
      let environment = images.context(self.context)
      if let current = body.content, !(current is RequestListContent) {
        page.update(current, in: environment)
      } else {
        body.content = page.makeView(in: environment)
      }
    } else {
      let list = body.content as? RequestListContent ?? RequestListContent(frame: .zero)
      list.show(source, in: self.context)
      body.content = list
    }
    updateActivity()
  }

  private func updateActivity() {
    guard let source else { return }
    activity.update(source.extras.actions.watch, attached: contentIsAttached, in: context)
    guard contentIsAttached else { return }
    if availability != source.extras.hostAvailability {
      availability = source.extras.hostAvailability
      source.extras.hostStatusChanged?(source.extras.hostAvailability)
    }
    if soleURL != source.soleURL {
      soleURL = source.soleURL
      if source.autoSelectSingle, let soleURL, source.extras.detail == nil {
        source.extras.actions.select?(soleURL)
      }
    }
  }
}

private final class RequestListContent: NativeLayoutView {
  private let toolbar = NativeSlot(frame: .zero)
  private let discovery = NativeSlot(frame: .zero)
  private let entry = RequestLinkEntry(frame: .zero)
  private let error = NativeSlot(frame: .zero)
  private let list = NativeSlot(frame: .zero)
  private var linking = false
  private var source: PullRequestsPanel?
  private var context = NativeViewContext()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let stack = NativeStack(views: [toolbar, discovery, entry, error])
    stack.append(list, share: 1)
    addSubview(stack)
  }

  func show(_ source: PullRequestsPanel, in context: NativeViewContext) {
    self.source = source
    self.context = context
    toolbar.content = controls(source, in: context)
    discovery.content = source.extras.discovery
    entry.show(linking: linking, extras: source.extras, in: context) { [weak self] in
      self?.setLinking(false)
    }
    error.content = source.extras.error.map {
      PullRequestErrorBar(message: $0, dismiss: source.extras.actions.dismissError).makeView(
        in: context)
    }
    showList(source, in: context)
  }

  private func setLinking(_ next: Bool) {
    guard let source else { return }
    linking = next
    entry.show(linking: linking, extras: source.extras, in: context) { [weak self] in
      self?.setLinking(false)
    }
    if source.listCount == 0 { showList(source, in: context) }
  }

  private func controls(_ source: PullRequestsPanel, in context: NativeViewContext) -> NativeView? {
    guard source.extras.actions.link != nil || source.refresh != nil else { return nil }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    let count = source.listCount == 1 ? "1 pull request" : "\(source.listCount) pull requests"
    row.append(contentLabel(count, font: context.font(.caption1), color: .secondaryText), share: 1)
    if source.extras.actions.link != nil {
      let button = ContentAction("Link a PR", symbol: "plus", in: context) { [weak self] in
        guard let self else { return }
        self.setLinking(!self.linking)
      }
      button.explain("Link a pull request to this session")
      row.append(button.named("pr-link"))
    }
    if let open = source.extras.openInTab {
      row.append(
        ContentAction("Open in Tab", symbol: "rectangle.on.rectangle", in: context, action: open))
    }
    if let refresh = source.refresh {
      row.append(
        ContentAction(
          "Refresh", symbol: "arrow.clockwise", iconOnly: true, in: context, action: refresh))
    }
    return NativeStack(views: [row, contentDivider()])
  }

  private func showList(_ source: PullRequestsPanel, in context: NativeViewContext) {
    switch source.state {
    case .loading:
      list.content = inspectorCentered(LoadingCaptionView(title: "Loading pull requests…"))
    case .unsupported:
      list.content = requestNotice(
        "Pull Requests", message: "This server doesn't track pull requests.", in: context)
    case .failed(let message):
      let retry = source.refresh.map { ContentAction("Try Again", in: context, action: $0) }
      list.content = requestNotice(
        "Couldn't Load Pull Requests", symbol: "exclamationmark.triangle",
        message: message, action: retry, in: context)
    case .loaded(let requests, let synced) where requests.isEmpty:
      let message =
        synced
        ? "Pull requests created in this session appear here. You can also link an existing PR."
        : source.extras.notSyncedHint
          ?? "The server hasn't read this session's pull requests from its host yet."
      var link: NativeView?
      if !linking, source.extras.actions.link != nil {
        link = ContentAction("Link a PR", in: context) { [weak self] in self?.setLinking(true) }
      }
      list.content = requestNotice(
        synced ? "No pull requests" : "Looking for pull requests",
        message: message, action: link, in: context)
    case .loaded(let requests, _):
      let rows = PullRequestList(
        pullRequests: requests, open: source.open, actions: source.extras.actions,
        rows: source.extras.rows, providerName: source.extras.provider.name)
      if let current = list.content as? LinkedRequestContent {
        rows.update(current, in: context)
      } else {
        list.content = rows.makeView(in: context)
      }
    }
  }
}

// MARK: - PullRequestList

private typealias LinkedRequests = LinkedPullRequestList

/// A pull request's status as the web's icon set draws it.
struct PullRequestStatusIcon {
  let status: PullRequestSummary.Status

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    contentIcon(Self.symbol(status), size: 16, color: Self.color(status).resolve(in: context))
  }

  static func symbol(_ status: PullRequestSummary.Status) -> String {
    switch status {
    case .merged: "arrow.triangle.merge"
    case .closed: "xmark.circle"
    case .conflicts: "arrow.left.arrow.right.circle"
    case .failing: "xmark.circle.fill"
    case .ready: "checkmark.circle.fill"
    case .running: "circle.dotted.circle"
    case .draft: "circle.dashed"
    case .open, .unknown: "arrow.triangle.pull"
    }
  }

  static func color(_ status: PullRequestSummary.Status) -> ThemeColor {
    switch status {
    case .ready, .open: .prGreen
    case .conflicts, .failing, .closed: .prRed
    case .running: .prAmber
    case .merged: .prPurple
    case .draft, .unknown: .secondary
    }
  }
}

/// Linked pull requests, newest first as the server orders them. Choosing one opens it in the
/// panel when the app can read it, otherwise its page.
struct PullRequestList {
  let pullRequests: [PullRequestSummary]
  let open: (@MainActor (URL) -> Void)?
  var actions = PullRequestPanelActions()
  /// Each PR's live checks or offline badge, by URL.
  var rows: [String: PullRequestRowExtras] = [:]
  /// The provider, for "Open in GitHub".
  var providerName = "GitHub"

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let list = LinkedRequestContent(frame: .zero)
    update(list, in: context)
    return list
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? LinkedRequestContent)?.show(self, in: context)
  }
}

final class LinkedRequestContent: NativeSlot {
  private var clock: Timer?
  private var visible = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] _ in self?.schedule() }
  }

  isolated deinit { clock?.invalidate() }

  func show(_ source: PullRequestList, in context: NativeViewContext) {
    visible = !context.isTabContentHidden
    if source.pullRequests.isEmpty {
      content = requestNotice(
        "No pull requests",
        message: "Pull requests created or worked on in this session appear here.", in: context)
    } else {
      let table = LinkedRequests(source: source, now: .now)
      if let list = content as? BoundControl<LinkedRequests> {
        list.apply(table, in: context)
      } else {
        content = table.makeView(in: context)
      }
    }
    schedule()
  }

  private func schedule() {
    guard visible, contentIsAttached, let list = content as? BoundControl<LinkedRequests>,
      list.configuration.source.rows.values.contains(where: { $0.updatedAt != nil })
    else {
      clock?.invalidate()
      clock = nil
      return
    }
    guard clock == nil else { return }
    let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let list = self?.content as? BoundControl<LinkedRequests> else { return }
        let table = LinkedRequests(source: list.configuration.source, now: .now)
        list.apply(table, in: list.context.environment)
      }
    }
    timer.tolerance = 5
    clock = timer
    RunLoop.main.add(timer, forMode: .common)
  }
}
