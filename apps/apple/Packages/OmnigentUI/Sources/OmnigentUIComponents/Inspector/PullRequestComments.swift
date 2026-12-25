import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

struct PullRequestActivity: Equatable {
  enum Mark: Equatable {
    case avatar(String, Double?)
    case symbol(String)
  }
  enum Font: Equatable {
    case author, text, code
  }
  struct Part: Equatable {
    let text: String
    var font: Font = .text
  }
  let mark: Mark
  let parts: [Part]
  let date: Date?
  let message: String?
  let link: String?
  let url: URL?
  let fullSHA: String?
  let previousSHA: String?
  init(comment: PullRequestCommentRow, hue: Double?) {
    let author = comment.displayAuthor
    mark = .avatar(author.first.map { String($0).uppercased() } ?? "?", hue)
    parts = [Part(text: author, font: .author)]
    (date, message, url, link, fullSHA, previousSHA) = (
      comment.date, nil, comment.pageURL, nil, nil, nil
    )
  }
  init(event: PullRequestTimelineRow) {
    (fullSHA, date, message, url) = (event.sha, event.date, event.message, event.pageURL)
    let current = event.sha.map { String($0.prefix(7)) }
    link = event.pageURL == nil ? nil : current ?? "View event"
    var parts = [Part(text: event.displayAuthor, font: .author)]
    switch event.kind {
    case .commit:
      (mark, previousSHA) = (.symbol("smallcircle.filled.circle"), nil)
      parts.append(Part(text: "committed"))
    case .forcePush(let previous):
      (mark, previousSHA) = (.symbol("arrow.triangle.branch"), previous)
      parts.append(Part(text: "force-pushed"))
      if let previous {
        parts += [Part(text: "from"), Part(text: String(previous.prefix(7)), font: .code)]
      }
      parts.append(Part(text: current == nil ? "the branch" : "to"))
    }
    if event.pageURL == nil, let current { parts.append(Part(text: current, font: .code)) }
    self.parts = parts
  }
  var isComment: Bool { if case .avatar = mark { true } else { false } }
}
final class PullRequestActivityFace: NativeLayoutView {
  let linkButton = ContentButton(frame: .zero)
  private let avatar = NativeLabel(lines: 1)
  private let symbol = NativeIcon()
  private let avatarBox: NativeView
  private let symbolBox: NativeView
  private let heading = NativeLabel(lines: 0)
  private let age = NativeLabel(lines: 1)
  private let message = NativeLabel(lines: 1)
  private let outer = prRow(alignment: .start)
  private var (activity, style): (PullRequestActivity?, PullRequestActivityStyle?) = (nil, nil)
  private var (dateText, provider) = ("", "")
  private var open: (@MainActor (URL) -> Void)?
  override init(frame: CGRect) {
    avatarBox = SizedContent(avatar, width: 18, height: 18)
    symbolBox = SizedContent(symbol, width: 16, height: 16)
    super.init(frame: frame)
    avatar.align(.center)
    linkButton.configurePlainPress(target: self, action: #selector(openLink))
    let header = NativeStack.spread(heading, [linkButton, age], spacing: Theme.Spacing.extraSmall)
    outer.append(avatarBox)
    outer.append(symbolBox)
    outer.append(prCol(spacing: Theme.Spacing.tiny, [header, message]), share: 1)
    addSubview(outer)
  }
  @objc var drawnText: String {
    guard let activity else { return "" }
    let tail = [activity.link, dateText, activity.message].compactMap(\.self)
    return (activity.parts.map(\.text) + tail).filter { !$0.isEmpty }.joined(separator: "\n")
  }
  func show(
    _ activity: PullRequestActivity, provider: String, style: PullRequestActivityStyle,
    open: (@MainActor (URL) -> Void)?
  ) {
    self.open = open
    let nextDate = activity.date.map { Theme.relativeDate($0, now: .now) } ?? ""
    guard
      self.activity != activity || self.style != style || dateText != nextDate
        || self.provider != provider
    else { return }
    (self.activity, self.style, dateText, self.provider) = (activity, style, nextDate, provider)
    switch activity.mark {
    case .symbol(let name):
      (avatarBox.isHidden, symbolBox.isHidden) = (true, false)
      symbol.show(symbol: name, pointSize: style.caption.pointSize, tintColor: style.secondary)
    case .avatar(let initial, let hue):
      (avatarBox.isHidden, symbolBox.isHidden) = (false, true)
      let tint =
        hue.map { NativeColor(hue: $0 / 360, saturation: 0.55, brightness: 0.62, alpha: 1) }
        ?? style.secondary.withAlphaComponent(0.2)
      avatar.attributedText = style.text(
        initial, font: .systemFont(ofSize: 10, weight: .semibold),
        color: hue == nil ? style.secondary : .white)
      avatar.setSurface(background: tint, cornerRadius: 9)
    }
    heading.maximumNumberOfLines = activity.isComment ? 1 : 0
    heading.attributedText = style.text(for: activity)
    age.attributedText = style.text(nextDate, font: style.caption, color: style.secondary)
    age.isHidden = nextDate.isEmpty
    let note = activity.message ?? ""
    message.attributedText = style.text(note, font: style.caption, color: style.secondary)
    message.isHidden = note.isEmpty
    let external =
      activity.isComment && activity.url != nil
      ? style.symbol("arrow.up.right.square", color: style.link) : nil
    linkButton.isHidden = activity.url == nil
    linkButton.setAttributedLabel(
      style.text(activity.link ?? "", font: style.code, color: style.link))
    linkButton.setButtonImage(external)
    linkButton.setImageOnly(external != nil)
    let actionName = "Open on \(provider)"
    linkButton.setToolTip(actionName)
    linkButton.configureAccessibility(
      label: [activity.link, actionName].compactMap(\.self).joined(separator: ", "))
    setToolTip(
      [
        activity.previousSHA, activity.fullSHA,
        activity.date?.formatted(date: .abbreviated, time: .shortened), activity.message,
      ].compactMap(\.self).joined(separator: "\n"))
    invalidateMeasurement()
  }
  @objc private func openLink() { if let url = activity?.url { open?(url) } }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    outer.preferredSize(in: limit)
  }
}
struct PullRequestActivityFeed {
  enum Row: Identifiable {
    case notes
    case entry(PullRequestFeedEntry)
    var id: String { if case .entry(let item) = self { item.id } else { "notes" } }
    var event: PullRequestTimelineRow? {
      if case .entry(.event(let event)) = self { event } else { nil }
    }
  }
  let pullRequestURL: String
  let rows: [Row]
  let provider: String
  let open: (@MainActor (URL) -> Void)?
  private let hues: [String: Double]
  let notes: NativeView
  private let tools: (@MainActor (String) -> NativeView?)?
  init(view: PullRequestCommentsView, in ctx: NativeViewContext = .init()) {
    pullRequestURL = view.state.url
    let entries = view.state.feed
    let hasNotes = entries.isEmpty || view.state.timelinePartial || view.state.commentsPartial
    rows = (hasNotes ? [.notes] : []) + entries.map(Row.entry)
    hues = PullRequestAuthorAvatar.hues(view.state.comments.map(\.displayAuthor))
    notes = view.notes(in: ctx)
    (provider, open, tools) = (view.state.providerName, view.open, view.extras.commentTools)
  }
  func commentCard(for row: Row) -> PullRequestCommentCard? {
    guard case .entry(.comment(let comment)) = row else { return nil }
    return PullRequestCommentCard(
      comment: comment, providerName: provider, hue: hues[comment.displayAuthor.lowercased()],
      open: open, tools: tools?(comment.id))
  }
}
struct PullRequestActivityStyle: Equatable {
  let caption: PlatformFont
  let author: PlatformFont
  let commentAuthor: PlatformFont
  let code: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let link: PlatformColor
  let rtl: Bool
  init(_ env: NativeViewContext) {
    caption = env.font(.caption1)
    author = .systemFont(ofSize: caption.pointSize, weight: .medium)
    commentAuthor = .systemFont(ofSize: env.font(.callout).pointSize, weight: .semibold)
    code = .monospaced(size: caption.pointSize)
    primary = ThemeColor.primary.resolve(in: env)
    secondary = ThemeColor.secondary.resolve(in: env)
    link = ThemeColor.link.resolve(in: env)
    rtl = env.isRightToLeft
  }
  func text(_ string: String, font: PlatformFont, color: PlatformColor, wrap: Bool = false)
    -> NSAttributedString
  { prText(string, font: font, color: color, paragraph: prParagraph(rtl: rtl, wrap: wrap)) }
  func text(for activity: PullRequestActivity) -> NSAttributedString {
    let line = NSMutableAttributedString(string: "")
    for part in activity.parts {
      let font: PlatformFont =
        switch part.font {
        case .text: caption
        case .author: activity.isComment ? commentAuthor : author
        case .code: code
        }
      if line.length > 0 { line.append(text(" ", font: caption, color: secondary)) }
      line.append(
        text(
          part.text, font: font, color: part.font == .author ? primary : secondary,
          wrap: !activity.isComment))
    }
    return line
  }
  func symbol(_ name: String, color: PlatformColor) -> NativeImage? {
    NativeImage.symbol(name, pointSize: caption.pointSize, tint: color)
  }
}
final class PullRequestActivityListView: NativeLayoutView {
  let list = NativeListView<Int, String>(style: .plain, rowHeight: .automatic(estimated: 54))
  private var feed: PullRequestActivityFeed?
  private var rowsByID: [String: PullRequestActivityFeed.Row] = [:]
  private var ids: [String] = []
  private var env = NativeViewContext()
  private var style: PullRequestActivityStyle?
  private var (revision, insetsPending) = (0, false)
  private var lastViewportSize: CGSize = .zero
  override init(frame: CGRect) {
    super.init(frame: frame)
    list.configureNonSelectable(separators: false)
    (list.preserveScrollAnchor, list.allowsInnerControlFocus) = (true, true)
    list.intercellSpacing = CGSize(width: 0, height: Theme.Spacing.small)
    list.tableView.configureAccessibility(label: "Pull request activity")
    list.reuseID = { [weak self] id in self?.rowsByID[id]?.event == nil ? "comment" : "event" }
    list.makeRow = { [weak self] key in
      if key == "event" { return PullRequestEventRowView() }
      let row = PullRequestCommentRowView()
      row.comment.heightChanged = { [weak self, weak row] in
        if let self, let row, row.isDescendant(of: self.list.tableView) { self.scheduleInsets() }
      }
      return row
    }
    list.configureRow = { [weak self] view, id, state in
      self?.configure(view, id: id, width: state.width)
    }
    list.onWidthChanged = { view, width in
      (view as? PullRequestEventRowView)?.measure(width)
      (view as? PullRequestCommentRowView)?.comment.measure(width)
    }
    addSubview(list)
  }
  func update(_ next: PullRequestActivityFeed, environment env: NativeViewContext) {
    let (previous, switched) = (ids, feed?.pullRequestURL != next.pullRequestURL)
    let atBottom = switched || isScrolledToBottom
    revision &+= 1
    (self.env, style, feed, ids) = (env, PullRequestActivityStyle(env), next, next.rows.map(\.id))
    rowsByID = Dictionary(next.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    list.apply(rows: ids, forceReload: switched || previous.isEmpty)
    scheduleInsets()
    if atBottom, switched || previous != ids, let last = ids.last {
      let origin = currentScrollOffsetY
      DispatchQueue.main.async { [weak self] in
        guard let self, self.feed?.pullRequestURL == next.pullRequestURL, !self.ids.isEmpty,
          switched || abs(self.currentScrollOffsetY - origin) < 2 || self.isScrolledToBottom
        else { return }
        self.list.reveal(last, position: .bottom)
      }
    }
  }
  override func arrange(in rect: CGRect) {
    list.place(in: rect)
    if rect.size != lastViewportSize {
      lastViewportSize = rect.size
      scheduleInsets()
    }
  }
  private func scheduleInsets() {
    guard !insetsPending else { return }
    insetsPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.insetsPending = false
      if !self.ids.isEmpty { self.updateTopInset() }
    }
  }
  private func configure(_ cell: NativeView, id: String, width: CGFloat) {
    guard let feed, let style, let row = rowsByID[id] else { return }
    if let cell = cell as? PullRequestEventRowView, let event = row.event {
      cell.face.show(.init(event: event), provider: feed.provider, style: style, open: feed.open)
      cell.measure(width)
    } else if let cell = cell as? PullRequestCommentRowView {
      guard cell.revision != revision || cell.rowID != row.id else { return }
      (cell.revision, cell.rowID) = (revision, row.id)
      let (card, expectedRevision) = (feed.commentCard(for: row), revision)
      let render: @MainActor () -> Void = { [weak self, weak cell] in
        guard let self, let cell, self.revision == expectedRevision, cell.rowID == row.id else {
          return
        }
        cell.comment.display(
          (row.id, card), feed: feed, style: style, values: self.env,
          cellWidth: self.currentRowWidth)
      }
      if cell.comment.readsBlockEnvironment {
        DispatchQueue.main.async { render() }
      } else {
        render()
      }
    }
  }
  #if os(macOS)
    private var isScrolledToBottom: Bool {
      list.tableView.visibleRect.maxY >= list.tableView.bounds.maxY - 2
    }
    private var currentScrollOffsetY: CGFloat { list.tableView.visibleRect.minY }
    private var currentRowWidth: CGFloat {
      list.tableView.tableColumns.first?.width ?? list.bounds.width
    }
    private func updateTopInset() {
      guard let scroll = list.scrollView, scroll.bounds.height > 0, list.tableView.numberOfRows > 0
      else { return }
      let pad = Theme.Spacing.medium
      let top = max(
        pad,
        scroll.bounds.height - list.tableView.rect(ofRow: list.tableView.numberOfRows - 1).maxY
          - pad)
      if abs(list.contentInsets.top - top) >= 0.5 || list.contentInsets.bottom != pad {
        list.contentInsets = ContentInsets(top: top, bottom: pad)
      }
    }
  #else
    private var isScrolledToBottom: Bool {
      list.tableView.contentOffset.y + list.tableView.bounds.height >= list.tableView.contentSize
        .height - 2
    }
    private var currentScrollOffsetY: CGFloat { list.tableView.contentOffset.y }
    private var currentRowWidth: CGFloat { list.tableView.bounds.width }
    private func updateTopInset() {
      let table = list.tableView
      guard table.bounds.height > 0 else { return }
      let top = max(
        0,
        table.bounds.height - table.safeAreaInsets.top - table.safeAreaInsets.bottom
          - table.contentSize.height)
      if abs(table.contentInset.top - top) >= 0.5 { table.contentInset.top = top }
    }
  #endif
}
private final class PullRequestEventRowView: InspectorMeasuredRow {
  private static let horizontalInset = Theme.Spacing.medium + Theme.Spacing.small
  private static let verticalInset = platformValue(
    mac: Theme.Spacing.extraSmall, ios: Theme.Spacing.small)
  let face = PullRequestActivityFace()
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(face)
    enableMeasuredHeight(20, minimum: true)
  }
  private func rowHeight(for width: CGFloat) -> CGFloat {
    let measured = face.preferredSize(in: .init(width: max(1, width - 2 * Self.horizontalInset)))
      .height
    return max(18, ceil(measured)) + 2 * Self.verticalInset
  }
  func measure(_ width: CGFloat) {
    setMeasuredHeight(rowHeight(for: width))
    requestLayout()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: ceil(rowHeight(for: width)))
  }
  override func arrange(in rect: CGRect) {
    if rect.width > 0 { measure(rect.width) }
    face.place(in: rect.insetBy(dx: Self.horizontalInset, dy: Self.verticalInset))
  }
}
private final class PullRequestCommentRowView: NativeLayoutView {
  var rowID: String?
  var revision: Int?
  lazy var comment = PullRequestCommentView(in: self)
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    if width > 0 { comment.measure(width) }
    return CGSize(width: width, height: max(1, comment.totalHeight))
  }
  override func arrange(in rect: CGRect) { if rect.width > 0 { comment.measure(rect.width) } }
}
struct PullRequestCommentsView: PRMountable {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  var keptDraft: NativeValue<String>?
  func makeHost(in ctx: NativeViewContext) -> RequestCommentsContent { RequestCommentsContent() }
  func notes(in ctx: NativeViewContext) -> NativeView {
    let notes = prCol(spacing: Theme.Spacing.extraSmall)
    if state.commentsPartial { notes.append(ctx.prLabel("Some comments are unavailable.")) }
    if state.timelinePartial {
      let row = prRow(spacing: Theme.Spacing.extraSmall)
      row.append(ctx.prLabel("Some commit and push history is unavailable."), share: 1)
      if let url = URL(string: state.url) {
        row.append(ContentAction("View on \(state.providerName)", in: ctx) { open?(url) })
      }
      notes.append(row)
    }
    if state.comments.isEmpty && state.timeline.isEmpty && !state.commentsPartial
      && !state.timelinePartial
    {
      notes.append(ctx.prLabel("No comments yet."))
    }
    return notes
  }
}
final class RequestCommentsContent: NativeLayoutView, PRViewHost {
  private let (feed, field, divider) = (NativeSlot(), NativeSlot(), contentDivider())
  private let (draft, observation) = (NativeValue<String>.local(""), NativeObservation())
  override init(frame: CGRect) {
    super.init(frame: frame)
    let column = NativeStack()
    column.append(feed, share: 1)
    column.append(divider)
    column.append(field)
    addSubview(column)
  }
  func show(_ source: PullRequestCommentsView, in ctx: NativeViewContext) {
    feed.reuse { PullRequestActivityListView() }.update(
      PullRequestActivityFeed(view: source, in: ctx), environment: ctx)
    guard source.state.canComment, let post = source.extras.actions.comment else {
      observation.cancel()
      (field.content, divider.isHidden) = (nil, true)
      return
    }
    divider.isHidden = false
    let text = source.keptDraft ?? draft
    observation.bind {
      text.value
    } update: { [weak self] value in
      guard let self else { return }
      PullRequestCommentField(
        prompt: "Leave a comment…", text: value, isBusy: source.extras.isBusy,
        problem: source.extras.actions.commentProblem?(value),
        destination: .provider(
          account: source.state.account, providerName: source.state.providerName),
        setText: { text.value = $0 },
        post: {
          let body = text.value
          guard source.extras.actions.commentProblem?(body) == nil else { return }
          post(body) { if $0, text.value == body { text.value = "" } }
        },
        postTitle: "Comment", lineLimit: 1...6, identifier: "pr-comment", postsOnCommandReturn: true
      ).mount(in: self.field, context: ctx)
    }
  }
}
struct PullRequestCommentCard {
  let comment: PullRequestCommentRow
  let providerName: String
  let hue: Double?
  let open: (@MainActor (URL) -> Void)?
  var tools: NativeView?
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let header = PullRequestActivityFace()
    header.show(
      .init(comment: comment, hue: hue), provider: providerName, style: .init(ctx), open: open)
    let row = prCol(
      spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.small),
      [header, MarkdownView(comment.body).makeView(in: ctx)])
    ctx.prCard(row)
    if let tools { row.append(tools) }
    return row
  }
}
enum PullRequestAuthorAvatar {
  static func hues(_ authors: [String]) -> [String: Double] {
    let sorted = Set(authors.lazy.map { $0.lowercased() })
      .map { (author: $0, reversed: String($0.reversed())) }.sorted { $0.reversed < $1.reversed }
    return Dictionary(
      uniqueKeysWithValues: sorted.enumerated().map {
        ($1.author, Double($0) * 360 / Double(sorted.count))
      })
  }
}
final class PullRequestCommentView: NativeView {
  private static let verticalPadding: CGFloat = platformValue(mac: 0, ios: Theme.Spacing.extraSmall)
  private let env = TranscriptTableEnvironment()
  private var palette: MessageTextPalette?
  private let face = PullRequestActivityFace()
  private lazy var prose = TranscriptSecondaryProse(environment: env, usesSecondaryColor: false) {
    [weak self] in self?.palette
  }
  private var (id, body, measuredWidth): (String?, String?, CGFloat?) = (nil, nil, nil)
  private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
  private let supplementary = NativeSlot()
  var heightChanged: (() -> Void)?
  var totalHeight: CGFloat { measuredHeight.constant + 2 * Self.verticalPadding }
  #if os(macOS)
    private var blockStyle: TranscriptTableTextStyle?
    private var blocks: MacSentMessageBody?
    var readsBlockEnvironment: Bool { blockStyle != nil }
    override var isFlipped: Bool { true }
    private func placeBlocks(_ source: String, at origin: CGPoint, width: CGFloat) -> CGFloat? {
      let style = blockStyle ?? TranscriptTableTextStyle(environment: env)
      blockStyle = style
      style.refresh()
      guard let split = MacSentMessageBody.split(for: source, style: style), !split.pieces.isEmpty
      else { return nil }
      let view = blocks ?? MacSentMessageBody(frame: .zero)
      if blocks == nil {
        blocks = view
        view.sizeChanged = { [weak self] in self?.resizeBlocks() }
        addSubview(view)
      }
      view.show(source, pieces: split.pieces, style: style, width: width)
      view.place(
        in: CGRect(origin: origin, size: CGSize(width: width, height: view.fit(width: width))))
      return view.frame.maxY
    }
    private func resizeBlocks() {
      guard let blocks else { return }
      let height = blocks.fit(width: blocks.frame.width)
      guard height != blocks.frame.height else { return }
      blocks.frame.size.height = height
      updateHeight(blocks.frame.maxY, inset: Theme.Spacing.small)
      heightChanged?()
    }
    private func closeBlocks(resetStyle: Bool = false) {
      blocks?.close()
      blocks?.removeFromSuperview()
      blocks = nil
      if resetStyle { blockStyle = nil }
    }
    private func scaleBodySize(_ size: CGFloat, for values: NativeViewContext) -> CGFloat { size }
  #else
    var readsBlockEnvironment: Bool { false }
    private func placeBlocks(_ source: String, at origin: CGPoint, width: CGFloat) -> CGFloat? {
      nil
    }
    private func closeBlocks(resetStyle: Bool = false) {}
    private func scaleBodySize(_ size: CGFloat, for values: NativeViewContext) -> CGFloat {
      let traits = UITraitCollection(preferredContentSizeCategory: values.dynamicTypeSize.category)
      return size * UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits)
        / 100
    }
  #endif
  init(in parent: NativeView) {
    super.init(frame: .zero)
    configureSemanticGroup()
    translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(self)
    NSLayoutConstraint.activate([
      leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: Theme.Spacing.medium),
      trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -Theme.Spacing.medium),
      topAnchor.constraint(equalTo: parent.topAnchor, constant: Self.verticalPadding),
      bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -Self.verticalPadding),
    ])
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
  func display(
    _ content: (id: String, card: PullRequestCommentCard?), feed: PullRequestActivityFeed,
    style: PullRequestActivityStyle, values: NativeViewContext, cellWidth: CGFloat
  ) {
    let (id, card) = content
    if self.id != id {
      prose.close()
      closeBlocks()
    }
    (self.id, measuredWidth, env.values) = (id, cellWidth, values)
    if let card, values.markdownOutputRendering == .rich {
      var reading = values
      let bodySize = scaleBodySize(CGFloat(values.transcriptAppearance.chatFontSize), for: values)
      reading.typeRamp = TypeRamp(body: bodySize, usesCompactLeading: values.hasDeviceHinge)
      let textStyle = MessageTextStyle(environment: reading, code: MessageCodeFont())
      if palette?.style != textStyle { palette = MessageTextPalette(textStyle) }
      body = card.comment.body
      face.show(
        .init(comment: card.comment, hue: card.hue), provider: feed.provider, style: style,
        open: feed.open)
      display(face, when: true)
      if let bottom = place(cellWidth: cellWidth) {
        setSurface(
          background: ThemeColor.surface.resolve(in: values),
          border: ThemeColor.border.resolve(in: values),
          borderWidth: values.colorSchemeContrast == .increased ? 1.5 : 0.5,
          cornerRadius: Theme.Radius.small)
        setSupplementary(card.tools, top: bottom, inset: Theme.Spacing.small)
        return
      }
    }
    body = nil
    prose.close()
    closeBlocks()
    face.removeFromSuperview()
    setSurface(background: nil, border: nil, borderWidth: 0, cornerRadius: Theme.Radius.small)
    setSupplementary(card?.makeView(in: values) ?? feed.notes, top: 0, inset: 0)
  }
  func measure(_ cellWidth: CGFloat) {
    guard measuredWidth != cellWidth else { return }
    if body == nil {
      measuredWidth = cellWidth
      updateHeight(0, inset: 0)
    } else if let bottom = place(cellWidth: cellWidth) {
      updateHeight(bottom, inset: Theme.Spacing.small)
    }
  }
  private func place(cellWidth: CGFloat) -> CGFloat? {
    guard let body else { return nil }
    let inset = Theme.Spacing.small
    let width = max(1, cellWidth - 2 * (Theme.Spacing.medium + inset))
    let headerHeight = ceil(face.preferredSize(in: .init(width: width)).height)
    face.place(in: CGRect(x: inset, y: inset, width: width, height: headerHeight))
    let origin = CGPoint(x: inset, y: face.frame.maxY + Theme.Spacing.extraSmall)
    measuredWidth = cellWidth
    if let height = prose.show(body, streaming: false, in: self, at: origin, width: width) {
      closeBlocks(resetStyle: true)
      return origin.y + height
    }
    return placeBlocks(body, at: origin, width: width)
  }
  private func setSupplementary(_ content: NativeView?, top: CGFloat, inset: CGFloat) {
    (supplementary.sizeDidChange, supplementary.content) = (nil, content)
    display(supplementary, when: content != nil)
    updateHeight(top, inset: inset)
  }
  private func updateHeight(_ bottom: CGFloat, inset: CGFloat) {
    var height = bottom + inset
    if supplementary.content != nil, let measuredWidth {
      let width = max(1, measuredWidth - 2 * (Theme.Spacing.medium + inset))
      let top = bottom + (inset == 0 ? 0 : Theme.Spacing.extraSmall)
      let rows = ceil(supplementary.preferredSize(in: .init(width: width)).height)
      supplementary.place(in: CGRect(x: inset, y: top, width: width, height: rows))
      height = top + rows + inset
      supplementary.sizeDidChange = { [weak self] in
        guard let self else { return }
        let previous = self.measuredHeight.constant
        self.updateHeight(bottom, inset: inset)
        guard previous != self.measuredHeight.constant else { return }
        self.heightChanged?()
        self.invalidateIntrinsicContentSize()
      }
    }
    if measuredHeight.constant != height { measuredHeight.constant = height }
    if !measuredHeight.isActive { measuredHeight.isActive = true }
  }
}
nonisolated enum PullRequestCommentDestination: Hashable, Sendable {
  case provider(account: String?, providerName: String)
  case newThread(account: String?, providerName: String)
  case agent
  var line: String? {
    switch self {
    case .provider(let account?, _): "Comment as \(account)"
    case .newThread(let account?, _): "@\(account)"
    case .provider(nil, let name), .newThread(nil, let name): "Host\u{2019}s \(name) account"
    case .agent: nil
    }
  }
}
struct PullRequestCommentField: PRMountable {
  let prompt: String
  let text: String
  let isBusy: Bool
  let problem: String?
  let destination: PullRequestCommentDestination
  let setText: @MainActor (String) -> Void
  let post: (@MainActor () -> Void)?
  let postTitle: String
  var cancel: (@MainActor () -> Void)?
  var stageTitle = "Add to review"
  var stage: (@MainActor () -> Void)?
  var lineLimit = 1...8
  var identifier: String?
  var postsOnCommandReturn = false
  func makeHost(in ctx: NativeViewContext) -> RequestCommentEditor { RequestCommentEditor() }
}
final class RequestCommentEditor: NativeSlot, PRViewHost {
  private var (text, preview) = ("", 0)
  private var model: PullRequestCommentField?
  private var ctx = NativeViewContext()
  private let (input, warning, controls) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var editor: PullRequestMarkdownField?
  func show(_ next: PullRequestCommentField, in ctx: NativeViewContext) {
    (model, self.ctx, text) = (next, ctx, next.text)
    if content == nil {
      let choice = NativeValue(
        { [weak self] in self?.preview ?? 0 },
        { [weak self] in
          self?.preview = $0
          self?.showInput()
        })
      let line = prRow([
        ContentSegments("Comment view", labels: ["Write", "Preview"], selection: choice, in: ctx)
      ])
      line.appendSpace()
      content = prCol(insets: .init(Theme.Spacing.small), [line, input, warning, controls])
    }
    showInput()
    updateControls()
  }
  private func showInput() {
    guard let model else { return }
    if preview == 1 {
      input.content = ctx.prPreview(text, maxHeight: 220, card: true).named("pr-comment-preview")
      return
    }
    let binding = NativeValue(
      { [weak self] in self?.text ?? "" },
      { [weak self] value in
        guard let self else { return }
        self.text = value
        self.model?.setText(value)
        self.updateControls()
      })
    if let editor {
      editor.update(text: binding, in: ctx)
    } else {
      editor = PullRequestMarkdownField(
        model.prompt, text: binding, lines: model.lineLimit, in: ctx)
    }
    editor?.editor.setEditable(ctx.isEnabled && !model.isBusy)
    editor?.editor.identify(model.identifier)
    input.content = editor
  }
  private var canPost: Bool {
    guard let model, !model.isBusy, ctx.isEnabled else { return false }
    return !text.trimmed.isEmpty && model.problem == nil
  }
  private func updateControls() {
    guard let model else { return }
    warning.display(
      model.problem.map {
        ctx.prLabel($0, style: .caption1, color: Theme.failure.resolve(in: ctx))
          .named("pr-comment-problem")
      })
    let row = prRow()
    if let destination = model.destination.line {
      let label = ctx.prLabel(destination, style: .caption1, lines: 1)
      label.lineBreakMode = .byTruncatingMiddle
      label.explain(destination)
      row.append(label, share: 1)
    } else {
      row.appendSpace()
    }
    for (title, enabled, primary, action) in [
      ("Cancel", ctx.isEnabled && !model.isBusy, false, model.cancel),
      (model.stageTitle, canPost, false, model.stage),
      (model.postTitle, canPost, true, model.post),
    ] {
      guard let action else { continue }
      let button = ctx.prAction(title, enabled: enabled, action: action)
      if primary { stylePostButton(button, model: model) }
      row.append(button)
    }
    controls.content = row
  }
  #if os(macOS)
    private func stylePostButton(_ button: ContentAction, model: PullRequestCommentField) {
      (button.isBordered, button.bezelStyle) = (true, .push)
      if model.postsOnCommandReturn {
        (button.keyEquivalent, button.keyEquivalentModifierMask) = ("\r", [.command])
      }
    }
  #else
    private func stylePostButton(_ button: ContentAction, model: PullRequestCommentField) {
      button.configuration = .filled()
      button.configuration?.title = model.postTitle
    }
    override var keyCommands: [UIKeyCommand] {
      guard let model, model.postsOnCommandReturn, model.post != nil, canPost else { return [] }
      return [
        UIKeyCommand(
          title: model.postTitle, action: #selector(post), input: "\r", modifierFlags: .command)
      ]
    }
    @objc private func post() { if canPost { model?.post?() } }
  #endif
}
nonisolated enum PullRequestReviewBodyPart: Hashable, Sendable {
  case markdown(String)
  case suggestion(String)
  private struct Fence {
    let fence: Character
    let length: Int
    let suggestion: Bool
  }
  static func split(_ body: String) -> [Self] {
    var (parts, markdown, replacement): ([Self], [Substring], [Substring]) = ([], [], [])
    var open: Fence?
    func flushMarkdown() {
      let text = markdown.joined(separator: "\n")
      if !text.trimmed.isEmpty { parts.append(.markdown(text)) }
      markdown = []
    }
    for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
      if let fence = open {
        if closes(line, fence: fence.fence, length: fence.length) {
          open = nil
          if fence.suggestion {
            parts.append(.suggestion(replacement.joined(separator: "\n")))
            replacement = []
          } else {
            markdown.append(raw)
          }
        } else if fence.suggestion {
          replacement.append(line)
        } else {
          markdown.append(raw)
        }
      } else if let opening = opens(line) {
        open = opening
        if opening.suggestion { flushMarkdown() } else { markdown.append(raw) }
      } else {
        markdown.append(raw)
      }
    }
    if open?.suggestion == true { parts.append(.suggestion(replacement.joined(separator: "\n"))) }
    flushMarkdown()
    return parts
  }
  private static func opens(_ line: Substring) -> Fence? {
    let indent = line.prefix { $0 == " " }.count
    guard indent <= 3 else { return nil }
    let rest = line.dropFirst(indent)
    guard let fence = rest.first, fence == "`" || fence == "~" else { return nil }
    let length = rest.prefix { $0 == fence }.count
    guard length >= 3 else { return nil }
    let info = rest.dropFirst(length).trimmedSpaces
    if fence == "`", info.contains("`") { return nil }
    let language = info.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
    return Fence(fence: fence, length: length, suggestion: language == "suggestion")
  }
  private static func closes(_ line: Substring, fence: Character, length: Int) -> Bool {
    let indent = line.prefix { $0 == " " }.count
    guard indent <= 3 else { return false }
    let rest = line.dropFirst(indent)
    let run = rest.prefix { $0 == fence }.count
    return run >= length && rest.dropFirst(run).allSatisfy { $0 == " " || $0 == "\t" }
  }
}
/// The lines a suggestion replaces from the diff or comment snippet.
nonisolated public struct PullRequestSuggestionSource: Hashable, Sendable {
  /// The first line's number.
  public var line: UInt64
  /// The lines, without newlines.
  public var lines: [String]
  /// Whether the lines come from the comment's original snippet rather than the shown revision.
  public var original: Bool
  /// Creates a suggestion source.
  public init(line: UInt64, lines: [String], original: Bool) {
    (self.line, self.lines, self.original) = (line, lines, original)
  }
}
func prSuggestionView(
  source: PullRequestSuggestionSource?, replacement: String, in ctx: NativeViewContext
) -> NativeView {
  let title = prRow(
    insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
    [ctx.prLabel("Suggested change", style: .caption1)])
  if source?.original == true { title.append(ctx.prLabel("Original context", style: .caption2)) }
  let font = NativeFont.monospaced(size: ctx.font(.caption1).pointSize)
  let body: NativeView
  if let source {
    let lines = NativeStack(insets: .init(horizontal: 0, vertical: Theme.Spacing.tiny))
    let added = replacement.isEmpty ? [] : replacement.components(separatedBy: "\n")
    for (rows, sign, color) in [
      (source.lines, "-", ThemeColor.prRed), (added, "+", ThemeColor.prGreen),
    ] {
      for (index, line) in rows.enumerated() {
        let row = prRow(
          insets: .init(horizontal: Theme.Spacing.small, vertical: 0), alignment: .start)
        ctx.prCard(row, tint: color.opacity(0.1), radius: 0)
        let number = NativeLabel(String(source.line + UInt64(index)), font: font, secondary: true)
        number.align(.right)
        row.append(number, fixed: max(28, number.contentSizeThatFits().width))
        row.append(contentLabel(sign, font: font, color: color.resolve(in: ctx)))
        row.append(reviewText(line.isEmpty ? " " : line, font: font), share: 1)
        lines.append(row)
      }
    }
    body = lines
  } else {
    body = prCol(
      insets: .init(Theme.Spacing.small),
      [
        ctx.prLabel("Original lines are unavailable for comparison.", style: .caption1),
        reviewText(replacement.isEmpty ? "(Empty replacement)" : replacement, font: font),
      ])
  }
  let card = NativeStack(views: [title, contentDivider(), body])
  ctx.prCard(card)
  card.describeContent("Suggested change")
  return card
}
/// Creates selectable, read-only text for a review comment or suggested change.
public func reviewText(_ text: String, font: NativeFont, color: NativeColor = .primaryText)
  -> NativeView
{
  let view = NativeSelectableText(text, font: font)
  view.textColor = color
  return view
}
