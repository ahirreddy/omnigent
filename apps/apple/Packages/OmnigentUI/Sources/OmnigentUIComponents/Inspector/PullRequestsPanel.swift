public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentWorkspaceUI
import UniformTypeIdentifiers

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
    if case .loaded(let pullRequests, _) = state { pullRequests.count } else { 0 }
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
  private let (remote, body, activity) = (NativeSlot(), NativeSlot(), VisibleActivity())
  private let images = PullRequestImagePage(reader: nil)
  private var source: PullRequestsPanel?
  private var ctx = NativeViewContext()
  private var (availability, soleURL): (SessionHostAvailability?, String?) = (nil, nil)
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
        self.refresh = Task { [weak self] in if !Task.isCancelled { self?.source?.refresh?() } }
      }
      self.updateActivity()
    }
  }
  isolated deinit { refresh?.cancel() }
  func show(_ source: PullRequestsPanel, in ctx: NativeViewContext) {
    (self.source, self.ctx) = (source, ctx)
    let extras = source.extras
    self.ctx.presentationAnchor = self
    self.ctx.pullRequestMarkdownSearch = extras.markdownSearch
    remote.content = prBaseRemotePicker(extras, in: self.ctx)
    images.update(reader: extras.detail == nil ? nil : extras.imageReader)
    if let detail = extras.detail {
      PullRequestDetailView(
        content: detail, extras: extras, listCount: source.listCount, open: source.open
      ).mount(
        in: body, keeping: !(body.content is RequestListContent), context: images.context(self.ctx))
    } else {
      body.reuse { RequestListContent() }.show(source, in: self.ctx)
    }
    updateActivity()
  }
  private func updateActivity() {
    guard let source else { return }
    activity.update(source.extras.actions.watch, attached: contentIsAttached, in: ctx)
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
  private let (toolbar, discovery, entry) = (NativeSlot(), NativeSlot(), RequestLinkEntry())
  private let (error, list) = (NativeSlot(), NativeSlot())
  private var source: PullRequestsPanel?
  private var ctx = NativeViewContext()
  override init(frame: CGRect) {
    super.init(frame: frame)
    let stack = NativeStack(views: [toolbar, discovery, entry, error])
    stack.append(list, share: 1)
    addSubview(stack)
  }
  func show(_ source: PullRequestsPanel, in ctx: NativeViewContext) {
    (self.source, self.ctx) = (source, ctx)
    (toolbar.content, discovery.content) = (controls(source, in: ctx), source.extras.discovery)
    entry.configure(extras: source.extras, in: ctx) { [weak self] in
      guard let self, let source = self.source, source.listCount == 0 else { return }
      self.showList(source, in: self.ctx)
    }
    error.content = source.extras.error.map {
      ctx.prError($0, dismiss: source.extras.actions.dismissError)
    }
    showList(source, in: ctx)
  }
  private func controls(_ source: PullRequestsPanel, in ctx: NativeViewContext) -> NativeView? {
    guard source.extras.actions.link != nil || source.refresh != nil else { return nil }
    let count = source.listCount == 1 ? "1 pull request" : "\(source.listCount) pull requests"
    let row = prRow(insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    row.append(ctx.prLabel(count, style: .caption1), share: 1)
    if source.extras.actions.link != nil {
      row.append(
        ctx.prAction(
          "Link a PR", symbol: "plus", help: "Link a pull request to this session", id: "pr-link"
        ) { [weak self] in self?.entry.toggle() })
    }
    if let open = source.extras.openInTab {
      row.append(
        ContentAction("Open in Tab", symbol: "rectangle.on.rectangle", in: ctx, action: open))
    }
    if let refresh = source.refresh {
      row.append(ctx.prIcon("Refresh", "arrow.clockwise", action: refresh))
    }
    return NativeStack(views: [row, contentDivider()])
  }
  private func showList(_ source: PullRequestsPanel, in ctx: NativeViewContext) {
    switch source.state {
    case .loading:
      list.content = inspectorCentered(LoadingCaptionView(title: "Loading pull requests…"))
    case .unsupported:
      list.content = ctx.prNotice(
        "Pull Requests", message: "This server doesn't track pull requests.")
    case .failed(let message):
      list.content = ctx.prNotice(
        "Couldn't Load Pull Requests", symbol: "exclamationmark.triangle", message: message,
        action: source.refresh.map { ContentAction("Try Again", in: ctx, action: $0) })
    case .loaded(let requests, let synced) where requests.isEmpty:
      let message =
        synced
        ? "Pull requests created in this session appear here. You can also link an existing PR."
        : source.extras.notSyncedHint
          ?? "The server hasn't read this session's pull requests from its host yet."
      let link: NativeView? =
        !entry.isOpen && source.extras.actions.link != nil
        ? ContentAction("Link a PR", in: ctx) { [weak self] in self?.entry.setOpen(true) } : nil
      list.content = ctx.prNotice(
        synced ? "No pull requests" : "Looking for pull requests", message: message, action: link)
    case .loaded(let requests, _):
      PullRequestList(
        pullRequests: requests, open: source.open, actions: source.extras.actions,
        rows: source.extras.rows, providerName: source.extras.provider.name
      ).mount(in: list, context: ctx)
    }
  }
}
struct PullRequestStatusIcon {
  let status: PullRequestSummary.Status
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    contentIcon(Self.symbol(status), size: 16, color: Self.color(status).resolve(in: ctx))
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
  struct Command {
    let title: String
    let symbol: String
    var destructive = false
    let run: @MainActor () -> Void
  }
  let pullRequests: [PullRequestSummary]
  let open: (@MainActor (URL) -> Void)?
  var actions = PullRequestPanelActions()
  var rows: [String: PullRequestRowExtras] = [:]
  var providerName = "GitHub"
  func makeHost(in ctx: NativeViewContext) -> LinkedRequestContent { LinkedRequestContent() }
  func activation(for request: PullRequestSummary) -> @MainActor () -> Void {
    if let select = actions.select { return { select(request.url) } }
    let url = URL(string: request.url)
    return { [open] in if let url { open?(url) } }
  }
  func commands(for request: PullRequestSummary) -> [Command] {
    var commands: [Command] = []
    if let url = URL(string: request.url) {
      commands += [
        Command(title: "Open in \(providerName)", symbol: "safari") { open?(url) },
        Command(title: "Copy PR Link", symbol: "link") { Pasteboard.copy(request.url) },
      ]
    }
    if let unlink = actions.unlink {
      commands.append(
        Command(title: "Unlink PR", symbol: "minus.circle", destructive: true) {
          unlink(request.url)
        })
    }
    return commands
  }
}
final class LinkedRequestContent: NativeSlot, PRViewHost {
  private var clock: Timer?
  private var (visible, lastCtx) = (false, NativeViewContext())
  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] _ in self?.schedule() }
  }
  isolated deinit { clock?.invalidate() }
  func show(_ source: PullRequestList, in ctx: NativeViewContext) {
    (visible, lastCtx) = (!ctx.isTabContentHidden, ctx)
    if source.pullRequests.isEmpty {
      content = ctx.prNotice(
        "No pull requests",
        message: "Pull requests created or worked on in this session appear here.")
    } else {
      reuse { LinkedPullRequestListView() }.update(source, environment: ctx, now: .now)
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
    clock = makeMainTimer(interval: 60) { [weak self] in
      guard let self, let list = self.content as? LinkedPullRequestListView,
        let source = list.source
      else { return }
      list.update(source, environment: self.lastCtx, now: .now)
    }
  }
}
struct LinkedPullRequestBadge: Equatable {
  let text: String
  var symbol: String?
  var color = ThemeColor.secondary
  var help: String?
  var spoken: String?
  static func badges(_ extras: PullRequestRowExtras?, now: Date) -> [Self] {
    guard let extras, !extras.isEmpty else { return [] }
    var values: [Self] = []
    if let size = extras.diffSize {
      values.append(Self(text: size, help: "Added and removed lines"))
    }
    if let count = extras.changedFiles { values.append(Self(text: "\(count) files")) }
    if let date = extras.updatedAt {
      values.append(Self(text: Theme.relativeDate(date, now: now), help: date.formatted()))
    }
    if let offline = extras.offline {
      values.append(Self(text: offline.title, symbol: "moon.zzz", help: offline.hint))
    } else if extras.checksUnavailable {
      values.append(
        Self(text: "Checks unavailable", help: "Checks can’t be read with the signed-in account."))
    }
    if extras.failing > 0 {
      values.append(
        Self(
          text: String(extras.failing), symbol: "xmark.circle.fill", color: .prRed,
          help: "\(extras.failing) failed", spoken: "\(extras.failing) failed"))
    }
    if extras.pending > 0 {
      values.append(
        Self(
          text: String(extras.pending), symbol: "circle.dotted.circle", color: .prAmber,
          help: "\(extras.pending) pending", spoken: "\(extras.pending) pending"))
    }
    return values
  }
}
final class LinkedPullRequestFace: NativeLayoutView {
  struct Appearance: Equatable {
    let titleFont: PlatformFont
    let captionFont: PlatformFont
    let primary: PlatformColor
    let secondary: PlatformColor
    private let colors: [ThemeColor: PlatformColor]
    init(_ env: NativeViewContext) {
      (titleFont, captionFont) = (env.font(.body), env.font(.caption1))
      (primary, secondary) = (ThemeColor.primary.resolve(in: env), Theme.secondary.resolve(in: env))
      colors = Dictionary(
        uniqueKeysWithValues: ([.secondary, .prGreen, .prRed, .prAmber, .prPurple] as [ThemeColor])
          .map { ($0, $0.resolve(in: env)) })
    }
    func tint(_ status: PullRequestSummary.Status) -> PlatformColor {
      colors[PullRequestStatusIcon.color(status)] ?? secondary
    }
    func text(_ value: String, caption: Bool = true) -> NSAttributedString {
      prText(value, font: caption ? captionFont : titleFont, color: caption ? secondary : primary)
    }
    func fragment(_ value: String, symbol: String?, color: ThemeColor) -> NSMutableAttributedString
    {
      let (tone, result) = (colors[color] ?? secondary, NSMutableAttributedString(string: ""))
      if let symbol {
        let attachment = NSTextAttachment()
        attachment.image = NativeImage.symbol(symbol, pointSize: captionFont.pointSize, tint: tone)
        attachment.bounds = CGRect(
          x: 0, y: -1, width: captionFont.pointSize, height: captionFont.pointSize)
        result.append(NSAttributedString(attachment: attachment))
        result.append(text(" "))
      }
      result.append(prText(value, font: captionFont, color: tone))
      return result
    }
  }
  private let stack = prCol(spacing: Theme.Spacing.extraSmall)
  private let title = NativeLabel(lines: 2)
  private let metadata = NativeLabel(lines: 0)
  private let detail = NativeLabel(lines: 0)
  private let badges = NativeLabel(lines: 0)
  private var request: PullRequestSummary?
  private var badgeValues: [LinkedPullRequestBadge] = []
  private var currentStyle: Appearance?
  private(set) var spoken = ""
  private(set) var hints = ""
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(isElement: false)
    hideFromAccessibilityTree()
    for row in [title, metadata, detail, badges] {
      row.configureAccessibility(isElement: false)
      stack.append(row)
    }
    addSubview(stack)
  }
  @objc var drawnText: String {
    [title, metadata, detail, badges].filter { !$0.isHidden }.map(\.value).joined(separator: "\n")
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    stack.preferredSize(in: limit)
  }
  func show(
    _ request: PullRequestSummary, extras: PullRequestRowExtras?, appearance: Appearance, now: Date
  ) {
    let values = LinkedPullRequestBadge.badges(extras, now: now)
    guard self.request != request || values != badgeValues || currentStyle != appearance else {
      return
    }
    (self.request, currentStyle, badgeValues) = (request, appearance, values)
    set(title, appearance.text(request.title, caption: false))
    let status = appearance.fragment(
      request.status.title, symbol: PullRequestStatusIcon.symbol(request.status),
      color: PullRequestStatusIcon.color(request.status))
    let repository = "\(request.repo) \(request.numberLabel)"
    status.append(appearance.text("   \(repository)"))
    set(metadata, status)
    set(detail, appearance.text(request.detail ?? ""))
    let badgesText = NSMutableAttributedString(string: "")
    for value in values {
      if badgesText.length > 0 { badgesText.append(appearance.text("   ")) }
      badgesText.append(appearance.fragment(value.text, symbol: value.symbol, color: value.color))
    }
    set(badges, badgesText)
    spoken =
      ([request.title, request.status.title, repository, request.detail ?? ""]
      + values.map { $0.spoken ?? $0.text }).filter { !$0.isEmpty }.joined(separator: ", ")
    hints = values.compactMap(\.help).joined(separator: "\n")
    badges.setToolTip(hints.isEmpty ? nil : hints)
    badges.identify(extras?.offline == nil ? nil : "pr-row-offline")
    invalidateMeasurement()
  }
  private func set(_ label: NativeLabel, _ value: NSAttributedString) {
    (label.attributedText, label.isHidden) = (value, value.length == 0)
  }
}
final class LinkedPullRequestListView: NativeLayoutView {
  let list = NativeListView<Int, String>(
    style: .plain, rowHeight: .automatic(estimated: platformValue(mac: 52, ios: 64)))
  private(set) var source: PullRequestList?
  private var items: [String: PullRequestSummary] = [:]
  private var faceAppearance: LinkedPullRequestFace.Appearance?
  private var now = Date.now
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "Linked pull requests", reuseID: "linked-request-cell")
    list.activationPolicy = platformValue(mac: .none, ios: .singleClick)
    list.allowsInnerControlFocus = true
    list.typeSelectString = { [weak self] id in self?.items[id]?.title }
    list.onActivate = { [weak self] id, _ in
      if let self, let source = self.source, let item = self.items[id] {
        source.activation(for: item)()
      }
    }
    list.contextMenu = { [weak self] id in
      guard let self, let source = self.source, let item = self.items[id] else { return [] }
      return source.commands(for: item).map { cmd in
        NativeListAction(
          title: cmd.title, symbol: cmd.symbol, isDestructive: cmd.destructive,
          separatorBefore: cmd.destructive, perform: cmd.run)
      }
    }
    list.makeRow = { _ in LinkedRequestRowView() }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let source = self.source, let appearance = self.faceAppearance,
        let item = self.items[id], let cell = view as? LinkedRequestRowView
      else { return }
      cell.show(item, source: source, appearance: appearance, now: self.now)
      cell.measure(width: state.width)
    }
    list.onWidthChanged = { ($0 as? LinkedRequestRowView)?.measure(width: $1) }
  }
  func update(_ next: PullRequestList, environment env: NativeViewContext, now: Date) {
    (source, faceAppearance, self.now) = (next, .init(env), now)
    items = Dictionary(
      next.pullRequests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    list.apply(rows: next.pullRequests.map(\.id))
  }
}
private final class LinkedRequestRowView: InspectorMeasuredRow {
  private static let menuSide: CGFloat = platformValue(mac: 26, ios: 44)
  let face = LinkedPullRequestFace()
  let primary = ContentButton(frame: .zero)
  let more = NativeMenuButton()
  private let rowStack = prRow(insets: .init(Theme.Spacing.small), alignment: .start)
  private var open: (() -> Void)?
  private var commands: [PullRequestList.Command] = []
  override init(frame: CGRect) {
    super.init(frame: frame)
    rowStack.append(face, share: 1)
    rowStack.append(SizedContent(more, width: Self.menuSide, height: Self.menuSide))
    addSubviews([rowStack, primary])
    enableMeasuredHeight(48)
    primary.configurePlainPress(target: self, action: #selector(activate))
    configureAccessibility(isElement: false)
    setAccessibleElements([primary, more])
    more.show("More actions", symbol: "ellipsis.circle", iconOnly: true, help: "More actions")
    let menuBuilder: @MainActor () -> [NativeMenuItem] = { [weak self] in self?.menuItems() ?? [] }
    more.items = menuBuilder
    attachContextMenu(menuBuilder)
    primary.attachContextMenu(menuBuilder)
  }
  func show(
    _ item: PullRequestSummary, source: PullRequestList,
    appearance: LinkedPullRequestFace.Appearance, now: Date
  ) {
    face.show(item, extras: source.rows[item.url], appearance: appearance, now: now)
    (open, commands) = (source.activation(for: item), source.commands(for: item))
    primary.setToolTip(item.url)
    primary.configureAccessibility(
      id: "pr-\(item.id)", label: face.spoken,
      help: [item.url, face.hints].filter { !$0.isEmpty }.joined(separator: "\n"))
    more.identify("pr-actions-\(item.id)", label: "Actions for \(item.numberLabel)")
    invalidateMeasurement()
  }
  func measure(width: CGFloat) {
    guard width > 0 else { return }
    setMeasuredHeight(preferredSize(in: .init(width: width)).height)
    requestLayout()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = rowStack.preferredSize(in: limit)
    return CGSize(
      width: limit.width ?? size.width,
      height: ceil(max(Self.menuSide + 2 * Theme.Spacing.small, size.height)))
  }
  override func arrange(in rect: CGRect) {
    rowStack.place(in: rect)
    rowStack.layoutNow()
    let edge = Theme.Spacing.small
    primary.place(
      x: face.frame.minX - edge, y: 0, width: face.frame.width + 2 * edge, height: rect.height)
  }
  private func menuItems() -> [NativeMenuItem] {
    commands.enumerated().map { index, cmd in
      NativeMenuItem(
        title: cmd.title, symbol: cmd.symbol, isDestructive: cmd.destructive,
        separatorBefore: cmd.destructive && index > 0, perform: cmd.run)
    }
  }
  @objc private func activate() { open?() }
}
nonisolated struct PullRequestDescriptionDraft: Equatable, Sendable {
  var original: String
  var body: String
  var uploading = 0
  var uploads = 0
  var error: String?
  var insertion: Range<Int>?
  static func placeholder(_ name: String, _ index: Int) -> String {
    "![Uploading \(name.isEmpty ? "file" : name)\u{2026}](#upload-\(index))"
  }
  mutating func append(_ text: String) {
    if !body.isEmpty, !body.hasSuffix("\n") { body += "\n" }
    body += text
  }
  mutating func insert(_ text: String) {
    let count = body.count
    let start = min(insertion?.lowerBound ?? count, count)
    let end = min(max(insertion?.upperBound ?? start, start), count)
    let from = body.index(body.startIndex, offsetBy: start)
    let to = body.index(body.startIndex, offsetBy: end)
    let before = start > 0 && body[body.index(before: from)] != "\n" ? "\n" : ""
    let after = end < count && body[to] != "\n" ? "\n" : ""
    let inserted = before + text + after
    body.replaceSubrange(from..<to, with: inserted)
    let caret = start + inserted.count
    insertion = caret..<caret
  }
}
struct PullRequestDescriptionSection: PRMountable {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let draft: NativeValue<PullRequestDescriptionDraft?>
  var canEdit: Bool { state.canEditDetails && extras.actions.editDetails != nil }
  var canAttach: Bool { state.canAttach && extras.actions.attach != nil }
  func makeHost(in ctx: NativeViewContext) -> RequestDescription { RequestDescription() }
  func save(_ current: PullRequestDescriptionDraft) {
    guard current.body != current.original, let edit = extras.actions.editDetails else {
      draft.value = nil
      return
    }
    edit(nil, current.body) { if $0, draft.value?.body == current.body { draft.value = nil } }
  }
  func attach(_ file: URL) {
    guard let upload = extras.actions.attach, var current = draft.value else { return }
    current.uploads += 1
    let placeholder = PullRequestDescriptionDraft.placeholder(
      file.lastPathComponent, current.uploads)
    current.insert(placeholder)
    current.uploading += 1
    draft.value = current
    upload(file) { outcome in
      guard var landing = draft.value, landing.body.contains(placeholder) else { return }
      landing.uploading = max(landing.uploading - 1, 0)
      switch outcome {
      case .attached(let markdown):
        landing.body = landing.body.replacingOccurrences(of: placeholder, with: markdown)
      case .failed(let message):
        landing.body = landing.body.replacingOccurrences(of: placeholder, with: "")
        landing.error = message
      }
      draft.value = landing
    }
  }
}
final class RequestDescription: NativeSlot, PRViewHost {
  private let (observation, heading, body) = (NativeObservation(), NativeSlot(), NativeSlot())
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = prCol([heading, body])
  }
  func show(_ section: PullRequestDescriptionSection, in ctx: NativeViewContext) {
    observation.bind {
      section.canEdit && section.draft.value != nil
    } update: { [weak self] editing in
      guard let self else { return }
      let edit: NativeView? =
        section.canEdit && !editing
        ? ctx.prIcon("Edit description", "pencil", id: "pr-edit-description") {
          let text = section.state.body ?? ""
          section.draft.value = PullRequestDescriptionDraft(original: text, body: text)
        } : nil
      heading.content = ctx.prHeading("Description", trailing: edit)
      if editing {
        body.reuse { RequestDescriptionEditor(section, in: ctx) }.show(section, in: ctx)
      } else if let text = section.state.body {
        body.content = MarkdownView(text).makeView(in: ctx)
      } else {
        body.content = ctx.prLabel("No description provided.", style: .body)
      }
    }
  }
}
private final class RequestDescriptionEditor: NativeSlot {
  private struct Display: Equatable {
    let preview: String?
    let error: String?
    let uploading: Int
  }
  private let (mode, observation) = (NativeValue<Int>.local(0), NativeObservation())
  private let tools = NativeSlot()
  private let field: PullRequestMarkdownField
  private let (preview, error, buttons) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var section: PullRequestDescriptionSection
  init(_ section: PullRequestDescriptionSection, in ctx: NativeViewContext) {
    self.section = section
    field = PullRequestMarkdownField(
      "Pull request description", text: Self.text(section.draft), lines: 9...16, in: ctx)
    super.init(frame: .zero)
    field.editor.identify("pr-description-field")
    field.editor.setFont(.monospaced(size: ctx.font(.callout).pointSize))
    content = prCol([tools, field, preview, error, buttons])
    enableFileDrop()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  private static func text(_ draft: NativeValue<PullRequestDescriptionDraft?>) -> NativeValue<
    String
  > {
    NativeValue(
      { draft.value?.body ?? "" },
      {
        draft.value?.body = $0
        draft.value?.error = nil
      })
  }
  func show(_ section: PullRequestDescriptionSection, in ctx: NativeViewContext) {
    self.section = section
    field.update(text: Self.text(section.draft), in: ctx)
    field.editor.setEditable(ctx.isEnabled && !section.extras.isBusy)
    let row = prRow([
      ContentSegments("Description editor", labels: ["Write", "Preview"], selection: mode, in: ctx)
    ])
    row.appendSpace()
    if section.canAttach {
      row.append(
        ctx.prIcon("Attach images or videos", "paperclip") { [weak self] in self?.chooseFiles() })
    }
    tools.content = row
    observation.bind { [mode] in
      let draft = section.draft.value
      return Display(
        preview: mode.value == 1 ? draft?.body : nil, error: draft?.error,
        uploading: draft?.uploading ?? 0)
    } update: { [weak self] in
      self?.show($0, in: ctx)
    }
  }
  private func show(_ display: Display, in ctx: NativeViewContext) {
    (field.isHidden, preview.isHidden) = (display.preview != nil, display.preview == nil)
    if let text = display.preview {
      let scroll = ctx.prPreview(text, maxHeight: 320, card: false)
      let height = min(320, max(160, field.preferredSize(in: .init(width: bounds.width)).height))
      preview.content = SizedContent(scroll, height: height)
    } else {
      preview.content = nil
    }
    error.display(display.error.map { ctx.prLabel($0, color: Theme.failure.resolve(in: ctx)) })
    buttons.content = actions(uploading: display.uploading, in: ctx)
    invalidateMeasurement()
  }
  private func actions(uploading: Int, in ctx: NativeViewContext) -> NativeView {
    let row = prRow()
    if uploading > 0 {
      row.append(inspectorSpinner(compact: true))
      row.append(
        ctx.prLabel(
          "Uploading \(uploading) \(uploading == 1 ? "file" : "files")…", style: .caption1),
        share: 1)
    } else {
      row.appendSpace()
    }
    let (busy, enabled) = (section.extras.isBusy, ctx.isEnabled && !section.extras.isBusy)
    row.append(
      ctx.prAction("Cancel", enabled: enabled) { [weak self] in
        guard let self, let current = section.draft.value else { return }
        if current.body == current.original {
          section.draft.value = nil
        } else {
          ctx.setting(\.presentationAnchor, self).confirm(
            "Discard your description changes?", message: "", accept: "Discard", destructive: true
          ) { [draft = self.section.draft] in draft.value = nil }
        }
      })
    row.append(
      ctx.prAction(
        busy ? "Saving…" : "Save", id: "pr-save-description", enabled: enabled && uploading == 0
      ) { [weak self] in
        guard let self, let draft = section.draft.value, draft.uploading == 0 else { return }
        section.save(draft)
      })
    return row
  }
  private func attach(_ urls: [URL]) {
    guard section.canAttach, var draft = section.draft.value else { return }
    if let selection = field.lastSelection, let range = Range(selection, in: draft.body) {
      let start = draft.body.distance(from: draft.body.startIndex, to: range.lowerBound)
      draft.insertion = start..<(start + draft.body[range].count)
      section.draft.value = draft
    }
    for url in urls where url.isFileURL { section.attach(url) }
  }
  #if os(macOS)
    private func enableFileDrop() { registerForDraggedTypes([.fileURL]) }
    private func chooseFiles() {
      guard let owner = unsafe window else { return }
      let panel = NSOpenPanel()
      (panel.allowsMultipleSelection, panel.allowedContentTypes) = (true, [.image, .movie])
      panel.beginSheetModal(for: owner) { [weak self] in if $0 == .OK { self?.attach(panel.urls) } }
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      section.canAttach && !field.isHidden ? .copy : []
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      guard section.canAttach, !field.isHidden else { return false }
      let files = (sender.draggingPasteboard.pasteboardItems ?? []).compactMap { item -> URL? in
        guard let value = item.string(forType: .fileURL), let url = URL(string: value),
          url.isFileURL
        else { return nil }
        return url
      }
      guard !files.isEmpty else { return false }
      attach(files)
      return true
    }
  #else
    private func enableFileDrop() { field.addInteraction(UIDropInteraction(delegate: self)) }
    private func chooseFiles() {
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image, .movie])
      (picker.allowsMultipleSelection, picker.delegate) = (true, self)
      containingController?.present(picker, animated: true)
    }
  #endif
}
#if os(iOS)
  extension RequestDescriptionEditor: UIDocumentPickerDelegate, UIDropInteractionDelegate {
    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) { attach(urls) }
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      section.canAttach
        && session.hasItemsConforming(toTypeIdentifiers: [UTType.fileURL.identifier])
    }
    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal { UIDropProposal(operation: .copy) }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      let providers = session.items.map(\.itemProvider).filter {
        $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
      }
      Task { [weak self] in
        var files: [URL] = []
        for (index, provider) in providers.enumerated() {
          if case .file(let url) = try? await ItemProviderLoader.load(provider, index: index) {
            files.append(url)
          }
        }
        self?.attach(files)
      }
    }
  }
#endif
/// A choice from the pull request host's Markdown completion search.
public struct PullRequestMarkdownChoice: Hashable, Sendable {
  /// The entire token to insert, including its prefix.
  public let insert: String
  /// The provider display name or title.
  public let title: String
  /// Creates a host-backed choice.
  public init(insert: String, title: String) { (self.insert, self.title) = (insert, title) }
}
/// A completion source bound to one authenticated pull request.
public struct PullRequestMarkdownSearch: Sendable {
  /// Stable identity for server, account and PR.
  public let scope: String
  /// Search for references after # and people after @.
  public let search: @MainActor @Sendable (Bool, String) async -> [PullRequestMarkdownChoice]
  /// Creates a search for text entered in this pull request.
  public init(
    scope: String,
    search: @escaping @MainActor @Sendable (Bool, String) async -> [PullRequestMarkdownChoice]
  ) { (self.scope, self.search) = (scope, search) }
}
extension NativeViewContext {
  /// Provides mention and reference suggestions for the current pull request.
  public var pullRequestMarkdownSearch: PullRequestMarkdownSearch? {
    get { self[PullRequestMarkdownSearchOption.self] }
    set { self[PullRequestMarkdownSearchOption.self] = newValue }
  }
  private enum PullRequestMarkdownSearchOption: NativeContextKey {
    static let defaultValue: PullRequestMarkdownSearch? = nil
  }
}
struct PullRequestCompletionToken: Hashable {
  let references: Bool
  let query: String
  let range: Range<String.Index>
  static func read(_ text: String, caret: String.Index) -> Self? {
    guard let caret = caret.samePosition(in: text) else { return nil }
    func tokenCharacter(_ character: Character) -> Bool {
      character.isASCII && (character.isLetter || character.isNumber || "_./-".contains(character))
    }
    guard caret == text.endIndex || !tokenCharacter(text[caret]) else { return nil }
    var start = caret
    while start > text.startIndex, tokenCharacter(text[text.index(before: start)]) {
      start = text.index(before: start)
    }
    guard start > text.startIndex else { return nil }
    let sign = text.index(before: start)
    guard text[sign] == "#" || text[sign] == "@" else { return nil }
    if sign > text.startIndex {
      let preceding = text[text.index(before: sign)]
      guard preceding.isWhitespace || "([{\"'>*_~".contains(preceding) else { return nil }
    }
    let lineStart =
      text[..<sign].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
    let line = text[lineStart..<sign]
    let trimmed = line.drop { $0 == " " }
    guard !line.hasPrefix("    "), !trimmed.hasPrefix("```"), !trimmed.hasPrefix("~~~"),
      line.filter({ $0 == "`" }).count.isMultiple(of: 2)
    else { return nil }
    if let link = line.range(of: "](", options: .backwards), !line[link.upperBound...].contains(")")
    {
      return nil
    }
    let (query, references) = (String(text[start..<caret]), text[sign] == "#")
    guard
      references
        ? !query.contains("/")
        : (query.isEmpty
          || query.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*(?:\/[A-Za-z0-9_.-]*)?/) != nil)
    else { return nil }
    return Self(references: references, query: query, range: sign..<caret)
  }
  func inserting(_ pick: String, in text: String) -> (text: String, caret: String.Index) {
    let (suffix, prefix) = (text[range.upperBound...], text[..<range.lowerBound])
    let updated = prefix + pick + (suffix.first?.isWhitespace == true ? "" : " ") + suffix
    return (
      String(updated), updated.index(updated.startIndex, offsetBy: prefix.count + pick.count + 1)
    )
  }
}
/// Retains the text view and selection while remote Markdown completion choices change.
public final class PullRequestMarkdownField: NativeLayoutView {
  /// The text field that owns the selection while suggestions change.
  public let editor: ContentField
  private var text: NativeValue<String>
  private var ctx: NativeViewContext
  private let column = NativeStack(spacing: 3)
  private let suggestions = NativeStack(spacing: 3)
  private var selection: NSRange?
  private(set) var lastSelection: NSRange?
  private var (pending, request): (Task<Void, Never>?, Request?) = (nil, nil)
  private struct Request: Equatable {
    let scope: String
    let token: PullRequestCompletionToken
    let original: String
  }
  /// Creates a Markdown editor bound to the draft with a range of visible line counts.
  public init(
    _ prompt: String, text: NativeValue<String>, lines: ClosedRange<Int> = 3...8,
    in context: NativeViewContext
  ) {
    (self.text, self.ctx) = (text, context)
    editor = ContentField(prompt, text: text, lines: lines, in: context)
    super.init(frame: .zero)
    addSubview(column)
    column.setViews([editor, suggestions])
    suggestions.isHidden = true
    editor.onSelection = { [weak self] range in
      self?.selection = range
      if let range { self?.lastSelection = range }
      self?.search()
    }
    attachmentDidChange = { [weak self] attached in
      if !attached { self?.selection = nil }
      self?.search()
    }
  }
  /// The field requires a draft binding and cannot be loaded from an archive.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }
  isolated deinit { pending?.cancel() }
  /// Rebinds the draft and refreshes completions for the current pull request.
  public func update(text: NativeValue<String>, in context: NativeViewContext) {
    (self.text, self.ctx) = (text, context)
    editor.bind(text)
    search()
  }
  /// Measures the editor stacked above any visible completion buttons.
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    column.preferredSize(in: limit)
  }
  private func current() -> Request? {
    let value = text.value
    guard let source = ctx.pullRequestMarkdownSearch, let selection, selection.length == 0,
      let range = Range(selection, in: value),
      let token = PullRequestCompletionToken.read(value, caret: range.lowerBound)
    else { return nil }
    return Request(scope: source.scope, token: token, original: value)
  }
  private func search() {
    let next = current()
    guard request != next else { return }
    request = next
    pending?.cancel()
    suggestions.reset()
    suggestions.isHidden = true
    invalidateMeasurement()
    guard let next, let source = ctx.pullRequestMarkdownSearch else { return }
    pending = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(180))) } catch { return }
      let rows = await source.search(next.token.references, next.token.query)
      guard !Task.isCancelled, let self, self.current() == next else { return }
      self.show(rows, for: next)
    }
  }
  private func show(_ rows: [PullRequestMarkdownChoice], for request: Request) {
    for choice in rows.prefix(8) {
      let button = ContentAction("\(choice.insert)  \(choice.title)", in: ctx) { [weak self] in
        guard let self, self.current() == request else { return }
        let edit = request.token.inserting(choice.insert, in: request.original)
        self.text.value = edit.text
        self.selection = NSRange(edit.caret..<edit.caret, in: edit.text)
        self.search()
        self.editor.focus(selection: self.selection)
      }
      button.setLeadingAlignment()
      button.setSmallControlSize()
      suggestions.append(button)
    }
    suggestions.isHidden = rows.isEmpty
    invalidateMeasurement()
  }
}
