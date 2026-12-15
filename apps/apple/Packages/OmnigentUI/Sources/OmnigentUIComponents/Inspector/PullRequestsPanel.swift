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
