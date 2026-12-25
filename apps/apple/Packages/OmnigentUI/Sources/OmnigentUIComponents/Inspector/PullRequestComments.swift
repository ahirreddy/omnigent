import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
final class PullRequestActivityFace: NativeLayoutView {
  enum Entry: Equatable {
    case comment(PullRequestCommentRow, Double?)
    case event(PullRequestTimelineRow)
  }
  let linkButton = ContentButton(frame: .zero)
  private let (avatar, symbol) = (NativeLabel(lines: 1), NativeIcon())
  private let (avatarBox, symbolBox): (NativeView, NativeView)
  private let heading = NativeLabel(lines: 0)
  private let (age, message) = (NativeLabel(lines: 1), NativeLabel(lines: 1))
  private let outer = hRow(alignment: .start)
  private var (entry, style): (Entry?, PullRequestActivityStyle?) = (nil, nil)
  private var (dateText, provider, drawn) = ("", "", "")
  private var (linkURL, open): (URL?, (@MainActor (URL) -> Void)?) = (nil, nil)
  override init(frame: CGRect) {
    avatarBox = SizedContent(avatar, width: 18, height: 18)
    symbolBox = SizedContent(symbol, width: 16, height: 16)
    super.init(frame: frame)
    avatar.align(.center)
    linkButton.configurePlainPress(target: self, action: #selector(openLink))
    let header = NativeStack.spread(heading, [linkButton, age], spacing: Space.extraSmall)
    outer.append(avatarBox)
    outer.append(symbolBox)
    outer.append(vCol(Space.tiny, [header, message]), share: 1)
    addSubview(outer)
  }
  @objc var drawnText: String { drawn }
  func show(
    _ entry: Entry, provider: String, style: PullRequestActivityStyle,
    open: (@MainActor (URL) -> Void)?
  ) {
    self.open = open
    let (date, url, msg, isComment): (Date?, URL?, String?, Bool)
    let (linkLabel, tips): (String?, [String?])
    var parts: [(String, PullRequestActivityStyle.Kind)]
    switch entry {
    case .comment(let item, _):
      (date, url, msg, isComment, linkLabel) = (item.date, item.pageURL, nil, true, nil)
      parts = [(item.displayAuthor, .author)]
      tips = [item.date?.formatted(date: .abbreviated, time: .shortened)]
    case .event(let item):
      (date, url, msg, isComment) = (item.date, item.pageURL, item.message, false)
      let current = item.sha.map { String($0.prefix(7)) }
      linkLabel = item.pageURL == nil ? nil : current ?? "View event"
      parts = [(item.displayAuthor, .author)]
      let prev: String?
      switch item.kind {
      case .commit:
        prev = nil
        parts.append(("committed", .text))
      case .forcePush(let before):
        prev = before
        parts.append(("force-pushed", .text))
        if let before { parts += [("from", .text), (String(before.prefix(7)), .code)] }
        parts.append((current == nil ? "the branch" : "to", .text))
      }
      if item.pageURL == nil, let current { parts.append((current, .code)) }
      let dateTip = item.date?.formatted(date: .abbreviated, time: .shortened)
      tips = [prev, item.sha, dateTip, item.message]
    }
    let nextDate = date.map { Theme.relativeDate($0, now: .now) } ?? ""
    guard
      self.entry != entry || self.style != style || dateText != nextDate
        || self.provider != provider
    else { return }
    (self.entry, self.style, dateText) = (entry, style, nextDate)
    (self.provider, linkURL) = (provider, url)
    let items = parts.map(\.0) + [linkLabel, nextDate, msg].compactMap(\.self)
    drawn = items.filter { !$0.isEmpty }.joined(separator: "\n")
    switch entry {
    case .comment(let item, let hue):
      (avatarBox.isHidden, symbolBox.isHidden) = (false, true)
      let initial = item.displayAuthor.first.map { String($0).uppercased() } ?? "?"
      let tint =
        hue.map { NativeColor(hue: $0 / 360, saturation: 0.55, brightness: 0.62, alpha: 1) }
        ?? style.secondary.withAlphaComponent(0.2)
      let ink: PlatformColor = hue == nil ? style.secondary : .white
      avatar.attributedText = style.text(
        initial, font: .systemFont(ofSize: 10, weight: .semibold), color: ink)
      avatar.setSurface(background: tint, cornerRadius: 9)
    case .event(let item):
      (avatarBox.isHidden, symbolBox.isHidden) = (true, false)
      let sym =
        if case .commit = item.kind { "smallcircle.filled.circle" } else { "arrow.triangle.branch" }
      symbol.show(symbol: sym, pointSize: style.caption.pointSize, tintColor: style.secondary)
    }
    heading.maximumNumberOfLines = isComment ? 1 : 0
    heading.attributedText = style.line(parts, isComment: isComment)
    age.attributedText = style.text(nextDate, font: style.caption, color: style.secondary)
    age.isHidden = nextDate.isEmpty
    message.attributedText = style.text(msg ?? "", font: style.caption, color: style.secondary)
    message.isHidden = msg?.isEmpty != false
    let external =
      isComment && url != nil
      ? NativeImage.symbol(
        "arrow.up.right.square", pointSize: style.caption.pointSize, tint: style.link) : nil
    linkButton.isHidden = url == nil
    linkButton.setAttributedLabel(style.text(linkLabel ?? "", font: style.code, color: style.link))
    linkButton.setButtonImage(external)
    linkButton.setImageOnly(external != nil)
    let actionName = "Open on \(provider)"
    linkButton.setToolTip(actionName)
    linkButton.configureAccessibility(
      label: [linkLabel, actionName].compactMap(\.self).joined(separator: ", "))
    setToolTip(tips.compactMap(\.self).joined(separator: "\n"))
    invalidateMeasurement()
  }
  @objc private func openLink() { if let linkURL { open?(linkURL) } }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    outer.preferredSize(in: limit)
  }
}
struct PullRequestActivityStyle: Equatable {
  enum Kind { case author, text, code }
  let (caption, author, commentAuthor, code):
    (PlatformFont, PlatformFont, PlatformFont, PlatformFont)
  let (primary, secondary, link): (PlatformColor, PlatformColor, PlatformColor)
  let rtl: Bool
  init(_ env: NativeViewContext) {
    caption = env.font(.caption1)
    author = .systemFont(ofSize: caption.pointSize, weight: .medium)
    commentAuthor = .systemFont(ofSize: env.font(.callout).pointSize, weight: .semibold)
    code = .monospaced(size: caption.pointSize)
    (primary, secondary) = (env.tint(.primary), env.tint(.secondary))
    (link, rtl) = (env.tint(.link), env.isRightToLeft)
  }
  func text(_ string: String, font: PlatformFont, color: PlatformColor, wrap: Bool = false)
    -> NSAttributedString
  {
    prText(string, font: font, color: color, paragraph: prParagraph(rtl: rtl, wrap: wrap))
  }
  func line(_ parts: [(String, Kind)], isComment: Bool) -> NSAttributedString {
    let out = NSMutableAttributedString()
    for (word, kind) in parts {
      let font =
        kind == .author ? (isComment ? commentAuthor : author) : (kind == .code ? code : caption)
      if out.length > 0 { out.append(text(" ", font: caption, color: secondary)) }
      out.append(
        text(word, font: font, color: kind == .author ? primary : secondary, wrap: !isComment))
    }
    return out
  }
}
private final class PullRequestActivityListView: NativeLayoutView {
  enum Row: Identifiable {
    case notes
    case entry(PullRequestFeedEntry)
    var id: String { if case .entry(let item) = self { item.id } else { "notes" } }
    var event: PullRequestTimelineRow? {
      if case .entry(.event(let event)) = self { event } else { nil }
    }
  }
  let list = NativeListView<Int, String>(style: .plain, rowHeight: .automatic(estimated: 54))
  private var (pullRequestURL, provider, hues): (String?, String, [String: Double]) = (nil, "", [:])
  private var (rowsByID, ids): ([String: Row], [String]) = ([:], [])
  private var (env, style): (NativeViewContext, PullRequestActivityStyle?) = (.init(), nil)
  private var notesView: NativeView?
  private var open: (@MainActor (URL) -> Void)?
  private var tools: (@MainActor (String) -> NativeView?)?
  private var (revision, insetsPending, lastViewportSize) = (0, false, CGSize.zero)
  override init(frame: CGRect) {
    super.init(frame: frame)
    list.configureNonSelectable(separators: false)
    (list.preserveScrollAnchor, list.allowsInnerControlFocus) = (true, true)
    list.intercellSpacing = CGSize(width: 0, height: Space.small)
    list.tableView.configureAccessibility(label: "Pull request activity")
    list.reuseID = { [weak self] id in self?.rowsByID[id]?.event == nil ? "comment" : "event" }
    list.makeRow = { [weak self] key in
      if key == "event" { return PullRequestEventRowView() }
      let row = PullRequestCommentRowView()
      row.heightChanged = { [weak self, weak row] in
        if let self, let row, row.isDescendant(of: list.tableView) { scheduleInsets() }
      }
      return row
    }
    list.configureRow = { [weak self] view, id, state in
      self?.configure(view, id: id, width: state.width)
    }
    list.onWidthChanged = { ($0 as? InspectorAutoRow)?.measure(width: $1) }
    addSubview(list)
  }
  func update(_ view: PullRequestCommentsView, environment env: NativeViewContext) {
    let entries = view.state.feed
    let hasNotes = entries.isEmpty || view.state.timelinePartial || view.state.commentsPartial
    let rows = (hasNotes ? [Row.notes] : []) + entries.map(Row.entry)
    let (previous, switched) = (ids, pullRequestURL != view.state.url)
    let atBottom = switched || isScrolledToBottom
    revision &+= 1
    (pullRequestURL, provider) = (view.state.url, view.state.providerName)
    (open, tools) = (view.open, view.extras.commentTools)
    (self.env, style, notesView, ids) = (env, .init(env), view.notes(in: env), rows.map(\.id))
    let authors = Set(view.state.comments.lazy.map { $0.displayAuthor.lowercased() })
      .map { ($0, String($0.reversed())) }.sorted { $0.1 < $1.1 }
    let step = 360 / Double(max(authors.count, 1))
    hues = Dictionary(uniqueKeysWithValues: authors.enumerated().map { ($1.0, Double($0) * step) })
    rowsByID = rows.keyed(by: \.id)
    list.apply(rows: ids, forceReload: switched || previous.isEmpty)
    scheduleInsets()
    if atBottom, switched || previous != ids, let last = ids.last {
      let origin = currentScrollOffsetY
      DispatchQueue.main.async { [weak self] in
        guard let self, pullRequestURL == view.state.url, !ids.isEmpty,
          switched || abs(currentScrollOffsetY - origin) < 2 || isScrolledToBottom
        else { return }
        list.reveal(last, position: .bottom)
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
      insetsPending = false
      if !ids.isEmpty { updateTopInset() }
    }
  }
  private func configure(_ cell: NativeView, id: String, width: CGFloat) {
    guard let style, let row = rowsByID[id] else { return }
    if let cell = cell as? PullRequestEventRowView, let event = row.event {
      cell.face.show(.event(event), provider: provider, style: style, open: open)
      cell.measure(width: width)
    } else if let cell = cell as? PullRequestCommentRowView {
      guard cell.revision != revision || cell.rowID != row.id else { return }
      (cell.revision, cell.rowID) = (revision, row.id)
      let comment: PullRequestCommentRow? =
        if case .entry(.comment(let item)) = row { item } else { nil }
      let hue = comment.flatMap { hues[$0.displayAuthor.lowercased()] }
      cell.display(
        id: row.id, comment: comment, hue: hue, tools: comment.flatMap { tools?($0.id) },
        notes: notesView, provider: provider, open: open, style: style, values: env, width: width)
    }
  }
  #if os(macOS)
    private var isScrolledToBottom: Bool {
      list.tableView.visibleRect.maxY >= list.tableView.bounds.maxY - 2
    }
    private var currentScrollOffsetY: CGFloat { list.tableView.visibleRect.minY }
    private func updateTopInset() {
      guard let scroll = list.scrollView, scroll.bounds.height > 0, list.tableView.numberOfRows > 0
      else { return }
      let lastMaxY = list.tableView.rect(ofRow: list.tableView.numberOfRows - 1).maxY
      let top = max(Space.medium, scroll.bounds.height - lastMaxY - Space.medium)
      if abs(list.contentInsets.top - top) >= 0.5 || list.contentInsets.bottom != Space.medium {
        list.contentInsets = ContentInsets(top: top, bottom: Space.medium)
      }
    }
  #else
    private var isScrolledToBottom: Bool {
      let table = list.tableView
      return table.contentOffset.y + table.bounds.height >= table.contentSize.height - 2
    }
    private var currentScrollOffsetY: CGFloat { list.tableView.contentOffset.y }
    private func updateTopInset() {
      let table = list.tableView
      guard table.bounds.height > 0 else { return }
      let inset = table.safeAreaInsets.top + table.safeAreaInsets.bottom
      let top = max(0, table.bounds.height - inset - table.contentSize.height)
      if abs(table.contentInset.top - top) >= 0.5 { table.contentInset.top = top }
    }
  #endif
}
private final class PullRequestEventRowView: InspectorStackRow {
  private static let insetH = Space.medium + Space.small
  private static let insetV = platformValue(mac: Space.extraSmall, ios: Space.small)
  let face: PullRequestActivityFace
  override var defaultRowHeight: CGFloat { 20 }
  override var usesMinimumHeight: Bool { true }
  init() {
    let face = PullRequestActivityFace()
    self.face = face
    super.init(
      NativeStack(insets: .init(horizontal: Self.insetH, vertical: Self.insetV), views: [face]))
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    max(18 + 2 * Self.insetV, super.rowHeight(for: width))
  }
}
private final class PullRequestCommentRowView: InspectorStackRow {
  private static let padV: CGFloat = platformValue(mac: 0, ios: Space.extraSmall)
  var (rowID, revision): (String?, Int?) = (nil, nil)
  var heightChanged: (() -> Void)?
  private let (card, face) = (vCol(Space.extraSmall, insets: .small), PullRequestActivityFace())
  private let (bodySlot, toolsSlot, notesSlot) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var commentID: String?
  override var defaultRowHeight: CGFloat { 1 }
  init() {
    card.configureSemanticGroup()
    card.setViews([face, bodySlot, toolsSlot])
    let insets = ContentInsets(horizontal: Space.medium, vertical: Self.padV)
    super.init(NativeStack(insets: insets, views: [card, notesSlot]))
    stack.sizeDidChange = { [weak self] in
      guard let self else { return }
      invalidateMeasurement()
      heightChanged?()
    }
  }
  func display(
    id: String, comment: PullRequestCommentRow?, hue: Double?, tools: NativeView?,
    notes: NativeView?, provider: String, open: (@MainActor (URL) -> Void)?,
    style: PullRequestActivityStyle, values: NativeViewContext, width: CGFloat
  ) {
    let same = commentID == id
    commentID = comment == nil ? nil : id
    (card.isHidden, notesSlot.isHidden) = (comment == nil, comment != nil)
    if let comment {
      notesSlot.content = nil
      face.show(.comment(comment, hue), provider: provider, style: style, open: open)
      var reading = values
      if values.markdownOutputRendering == .rich {
        var size = CGFloat(values.transcriptAppearance.chatFontSize)
        #if os(iOS)
          let traits = UITraitCollection(
            preferredContentSizeCategory: values.dynamicTypeSize.category)
          size =
            size * UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits)
            / 100
        #endif
        reading.typeRamp = TypeRamp(body: size, usesCompactLeading: values.hasDeviceHinge)
      }
      let markdown = MarkdownView(comment.body)
      bodySlot.mountOrUpdate(
        keeping: same, make: { markdown.makeView(in: reading) },
        update: { markdown.update($0, in: reading) })
      toolsSlot.display(tools)
      values.prCard(card)
    } else {
      (bodySlot.content, toolsSlot.content, notesSlot.content) = (nil, nil, notes)
    }
    refreshRow(width: width)
  }
}
struct PullRequestCommentsView: PRMountable {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  var keptDraft: NativeValue<String>?
  func makeHost(in ctx: NativeViewContext) -> RequestCommentsContent { RequestCommentsContent() }
  func notes(in ctx: NativeViewContext) -> NativeView {
    let timelineRow: NativeView? =
      state.timelinePartial
      ? NativeStack.spread(
        ctx.prLabel("Some commit and push history is unavailable."),
        [
          URL(string: state.url).map { url in
            ContentAction("View on \(state.providerName)", in: ctx) { open?(url) }
          }
        ], spacing: Space.extraSmall) : nil
    let empty =
      state.comments.isEmpty && state.timeline.isEmpty && !state.commentsPartial
      && !state.timelinePartial
    return vCol(
      Space.extraSmall,
      [
        state.commentsPartial ? ctx.prLabel("Some comments are unavailable.") : nil, timelineRow,
        empty ? ctx.prLabel("No comments yet.") : nil,
      ])
  }
}
final class RequestCommentsContent: NativeLayoutView, PRViewHost {
  private let (feed, field, divider) = (NativeSlot(), NativeSlot(), contentDivider())
  private let (draft, observation) = (NativeValue<String>.local(""), NativeObservation())
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(NativeStack.columnFilling([], fill: feed, trailing: [divider, field]))
  }
  func show(_ source: PullRequestCommentsView, in ctx: NativeViewContext) {
    feed.reuse(PullRequestActivityListView.init).update(source, environment: ctx)
    guard source.state.canComment, let post = source.extras.actions.comment else {
      observation.cancel()
      (field.content, divider.isHidden) = (nil, true)
      return
    }
    divider.isHidden = false
    let text = source.keptDraft ?? draft
    let dest = PullRequestCommentDestination.provider(
      account: source.state.account, providerName: source.state.providerName)
    observation.bind(
      { text.value },
      update: { [weak self] value in
        guard let self else { return }
        let view = PullRequestCommentField(
          prompt: "Leave a comment…", text: value, isBusy: source.extras.isBusy,
          problem: source.extras.actions.commentProblem?(value), destination: dest,
          setText: { text.value = $0 },
          post: {
            let body = text.value
            guard source.extras.actions.commentProblem?(body) == nil else { return }
            post(body) { if $0, text.value == body { text.value = "" } }
          }, postTitle: "Comment", lineLimit: 1...6, identifier: "pr-comment",
          postsOnCommandReturn: true)
        view.mount(in: field, context: ctx)
      })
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
  let (prompt, text, isBusy, problem): (String, String, Bool, String?)
  let (destination, setText, post, postTitle):
    (
      PullRequestCommentDestination, @MainActor (String) -> Void, (@MainActor () -> Void)?, String
    )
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
  private var (model, ctx) = (nil as PullRequestCommentField?, NativeViewContext())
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
      let line = hRow([
        ContentSegments("Comment view", labels: ["Write", "Preview"], selection: choice, in: ctx)
      ])
      line.appendSpace()
      content = vCol([line, input, warning, controls], insets: .small)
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
        text = value
        self.model?.setText(value)
        updateControls()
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
      model.problem.map { ctx.prErr($0, style: .caption1).named("pr-comment-problem") })
    let row = hRow()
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
      (model.stageTitle, canPost, false, model.stage), (model.postTitle, canPost, true, model.post),
    ] {
      guard let action else { continue }
      let button = ctx.prAction(title, enabled: enabled, action: action)
      if primary {
        #if os(macOS)
          (button.isBordered, button.bezelStyle) = (true, .push)
          if model.postsOnCommandReturn {
            (button.keyEquivalent, button.keyEquivalentModifierMask) = ("\r", [.command])
          }
        #else
          button.configuration = .filled()
          button.configuration?.title = model.postTitle
        #endif
      }
      row.append(button)
    }
    controls.content = row
  }
  #if os(iOS)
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
  static func split(_ body: String) -> [Self] {
    var (parts, markdown, replacement): ([Self], [Substring], [Substring]) = ([], [], [])
    var open: (fence: Character, length: Int, suggestion: Bool)?
    func flushMarkdown() {
      let text = markdown.joined(separator: "\n")
      if !text.trimmed.isEmpty { parts.append(.markdown(text)) }
      markdown = []
    }
    for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
      if let fence = open {
        let indent = line.prefix { $0 == " " }.count
        let rest = line.dropFirst(indent)
        let run = rest.prefix { $0 == fence.fence }.count
        if indent <= 3, run >= fence.length,
          rest.dropFirst(run).allSatisfy({ $0 == " " || $0 == "\t" })
        {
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
  private static func opens(_ line: Substring) -> (fence: Character, length: Int, suggestion: Bool)?
  {
    let indent = line.prefix { $0 == " " }.count
    let rest = line.dropFirst(indent)
    guard indent <= 3, let fence = rest.first, fence == "`" || fence == "~" else { return nil }
    let length = rest.prefix { $0 == fence }.count
    let info = rest.dropFirst(length).trimmedSpaces
    guard length >= 3, fence != "`" || !info.contains("`") else { return nil }
    return (fence, length, info.split(separator: " ", maxSplits: 1).first == "suggestion")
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
  let title = hRow(
    [
      ctx.prCap("Suggested change"),
      source?.original == true ? ctx.prLabel("Original context", style: .caption2) : nil,
    ], insets: .compactBar)
  let font = NativeFont.monospaced(size: ctx.font(.caption1).pointSize)
  let body: NativeView
  if let source {
    let lines = NativeStack(insets: .init(horizontal: 0, vertical: Space.tiny))
    let added = replacement.isEmpty ? [] : replacement.components(separatedBy: "\n")
    for (rows, sign, color) in [
      (source.lines, "-", ThemeColor.prRed), (added, "+", ThemeColor.prGreen),
    ] {
      for (index, line) in rows.enumerated() {
        let row = hRow(insets: .init(horizontal: Space.small, vertical: 0), alignment: .start)
        ctx.prCard(row, tint: color.opacity(0.1), radius: 0)
        let number = NativeLabel(String(source.line + UInt64(index)), font: font, secondary: true)
        number.align(.right)
        row.append(number, fixed: max(28, number.contentSizeThatFits().width))
        row.append(contentLabel(sign, font: font, color: ctx.tint(color)))
        row.append(reviewText(line.isEmpty ? " " : line, font: font), share: 1)
        lines.append(row)
      }
    }
    body = lines
  } else {
    body = vCol(
      [
        ctx.prCap("Original lines are unavailable for comparison."),
        reviewText(replacement.isEmpty ? "(Empty replacement)" : replacement, font: font),
      ], insets: .small)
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
