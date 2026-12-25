public import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The Pull Requests tab showing linked pull requests or the opened detail view.
public struct PullRequestsPanel {
  let state: PullRequestsPanelState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  let refresh: (@MainActor () -> Void)?
  fileprivate let autoSelectSingle: Bool

  /// Creates the pull request list or detail panel.
  public init(
    state: PullRequestsPanelState, extras: PullRequestPanelExtras = PullRequestPanelExtras(),
    open: (@MainActor (URL) -> Void)?, refresh: (@MainActor () -> Void)?,
    autoSelectSingle: Bool = true
  ) {
    (self.state, self.extras, self.open) = (state, extras, open)
    (self.refresh, self.autoSelectSingle) = (refresh, autoSelectSingle)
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
    let panel = RequestPanelContent()
    update(panel, in: context)
    return panel
  }

  /// Refreshes the pull request list and its available actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestPanelContent)?.show(self, in: context)
  }
}

private final class RequestPanelContent: NativeLayoutView {
  private let remote = NativeSlot()
  private let body = NativeSlot()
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
    (self.source, self.context) = (source, context)
    let extras = source.extras
    self.context.presentationAnchor = self
    self.context.pullRequestMarkdownSearch = extras.markdownSearch
    remote.content = prBaseRemotePicker(extras, in: self.context)
    images.update(reader: extras.detail == nil ? nil : extras.imageReader)
    if let detail = extras.detail {
      PullRequestDetailView(
        content: detail, extras: extras, listCount: source.listCount, open: source.open
      ).mount(
        in: body, keeping: !(body.content is RequestListContent),
        context: images.context(self.context))
    } else {
      body.reuse { RequestListContent() }.show(source, in: self.context)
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
  private let toolbar = NativeSlot()
  private let discovery = NativeSlot()
  private let entry = RequestLinkEntry()
  private let error = NativeSlot()
  private let list = NativeSlot()
  private var source: PullRequestsPanel?
  private var context = NativeViewContext()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let stack = NativeStack(views: [toolbar, discovery, entry, error])
    stack.append(list, share: 1)
    addSubview(stack)
  }

  func show(_ source: PullRequestsPanel, in context: NativeViewContext) {
    (self.source, self.context) = (source, context)
    toolbar.content = controls(source, in: context)
    discovery.content = source.extras.discovery
    entry.configure(extras: source.extras, in: context) { [weak self] in
      guard let self, let source = self.source, source.listCount == 0 else { return }
      self.showList(source, in: self.context)
    }
    error.content = source.extras.error.map {
      prErrorBar($0, dismiss: source.extras.actions.dismissError, in: context)
    }
    showList(source, in: context)
  }

  private func controls(_ source: PullRequestsPanel, in context: NativeViewContext) -> NativeView? {
    guard source.extras.actions.link != nil || source.refresh != nil else { return nil }
    let row = prRow(
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    let count = source.listCount == 1 ? "1 pull request" : "\(source.listCount) pull requests"
    row.append(prLabel(count, style: .caption1, in: context), share: 1)
    if source.extras.actions.link != nil {
      row.append(
        prAction(
          "Link a PR", symbol: "plus", help: "Link a pull request to this session", id: "pr-link",
          in: context
        ) { [weak self] in self?.entry.toggle() })
    }
    if let open = source.extras.openInTab {
      row.append(
        ContentAction("Open in Tab", symbol: "rectangle.on.rectangle", in: context, action: open))
    }
    if let refresh = source.refresh {
      row.append(prIconAction("Refresh", symbol: "arrow.clockwise", in: context, action: refresh))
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
      if !entry.isOpen, source.extras.actions.link != nil {
        link = ContentAction("Link a PR", in: context) { [weak self] in self?.entry.setOpen(true) }
      }
      list.content = requestNotice(
        synced ? "No pull requests" : "Looking for pull requests",
        message: message, action: link, in: context)
    case .loaded(let requests, _):
      PullRequestList(
        pullRequests: requests, open: source.open, actions: source.extras.actions,
        rows: source.extras.rows, providerName: source.extras.provider.name
      ).mount(in: list, context: context)
    }
  }
}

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

struct PullRequestList: PRMountable {
  let pullRequests: [PullRequestSummary]
  let open: (@MainActor (URL) -> Void)?
  var actions = PullRequestPanelActions()
  var rows: [String: PullRequestRowExtras] = [:]
  var providerName = "GitHub"
  func makeHost(in context: NativeViewContext) -> LinkedRequestContent { LinkedRequestContent() }
}

final class LinkedRequestContent: NativeSlot, PRViewHost {
  private var clock: Timer?
  private var visible = false
  private var lastContext = NativeViewContext()

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] _ in self?.schedule() }
  }

  isolated deinit { clock?.invalidate() }

  func show(_ source: PullRequestList, in context: NativeViewContext) {
    (visible, lastContext) = (!context.isTabContentHidden, context)
    if source.pullRequests.isEmpty {
      content = requestNotice(
        "No pull requests",
        message: "Pull requests created or worked on in this session appear here.", in: context)
    } else {
      reuse { LinkedPullRequestListView() }.update(source, environment: context, now: .now)
    }
    schedule()
  }

  private func schedule() {
    guard visible, contentIsAttached, let list = content as? LinkedPullRequestListView,
      list.source?.rows.values.contains(where: { $0.updatedAt != nil }) == true
    else {
      clock?.invalidate()
      clock = nil
      return
    }
    guard clock == nil else { return }
    let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let list = self.content as? LinkedPullRequestListView,
          let source = list.source
        else { return }
        list.update(source, environment: self.lastContext, now: .now)
      }
    }
    timer.tolerance = 5
    clock = timer
    RunLoop.main.add(timer, forMode: .common)
  }
}
