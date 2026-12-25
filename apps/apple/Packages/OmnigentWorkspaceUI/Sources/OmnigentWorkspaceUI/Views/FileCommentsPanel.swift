public import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct FileCommentsPanel: SurfaceScreen {
  let review: FileReviewContext
  let selectedID: NativeValue<String?>
  let close: () -> Void
  func render(in surface: FileCommentsPane) { surface.show(self) }
}

final class FileCommentsPane: WorkspaceSurface {
  private enum Tab {
    case open
    case sent
  }
  private let heading = WorkspaceLabel("Comments", style: .heading, lines: 1)
  private let close = WorkspaceButton(
    "Hide Comments", symbol: "xmark", id: "workspace.comments.close", iconOnly: true)
  private let address = WorkspaceButton(
    "Address All", symbol: "wand.and.sparkles", id: "workspace.comments.addressAll")
  private let commands = WorkspaceControlRow(frame: .zero)
  private let tabs = WorkspaceSegments(label: "Comments", id: "workspace.comments.tabs")
  private let access = WorkspaceLabel(
    "You have read-only access to this session.", style: .small, secondary: true)
  private let error = WorkspaceLabel(style: .caption)
  private let empty = WorkspaceLabel(style: .small, secondary: true)
  private let cards = PreviewSections(frame: .zero)
  private var model: FileCommentsPanel?
  private var open = true
  private var sending = false
  private var failure: String?
  private var selected: String?
  private var selectedTab: Tab?
  private var displayed: [FileCommentLine] = []
  private var states: [String: CommentState] = [:]

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.comments")
    empty.align(.center)
    error.identify("workspace.comments.failure")
    error.textColor = .systemRed
    address.setHelp("Send the open comments to the agent")
    address.applyCompactChrome()
    address.invoke = { [weak self] in self?.sendAll() }
    tabs.choose = { [weak self] index in
      self?.open = index == 0
      self?.render()
    }
    addSubviews([heading, commands, tabs])
  }

  func show(_ model: FileCommentsPanel) {
    self.model = model
    let selected = model.selectedID.value
    let tab = model.review.comments.first { $0.id == selected }.map { $0.isOpen ? Tab.open : .sent }
    if self.selected != selected || selectedTab != tab, let tab { open = tab == .open }
    selectedTab = tab
    let ids = Set(model.review.comments.map(\.id))
    states = states.filter { ids.contains($0.key) }
    render()
  }

  private func title(_ name: String, _ count: Int) -> String {
    count > 0 ? "\(name) \(count)" : name
  }

  private func render() {
    guard let model else { return }
    let review = model.review
    let count = review.openComments.count
    close.invoke = { [weak self] in self?.model?.close() }
    address.isEnabled = context.isEnabled && review.sendAll != nil && count > 0 && !sending
    commands.use(context)
    commands.show(open ? [address, close] : [close])
    tabs.isEnabled = context.isEnabled
    tabs.show(
      [title("Open", count), title("Sent", review.comments.count - count)], selected: open ? 0 : 1)
    error.value = failure ?? review.linkedCommentNotice ?? ""
    display(access, when: !review.canComment)
    display(error, when: !error.value.isEmpty)
    updateCards(review.comments.filter { $0.isOpen == open })
    requestLayout()
  }

  private func updateCards(_ visible: [FileCommentLine]) {
    let next = model?.selectedID.value
    let changed = displayed.map(\.id) != visible.map(\.id)
    let focus = changed || next != selected
    (selected, displayed) = (next, visible)
    display(cards, when: !visible.isEmpty)
    display(empty, when: visible.isEmpty)
    empty.value = open ? "No open comments." : "No sent comments."
    if changed {
      cards.show(count: visible.count, spacing: 8, padding: 10, estimate: 128, context: context) {
        [weak self] index in
        guard let self, displayed.indices.contains(index) else { return NativeView(frame: .zero) }
        let id = displayed[index].id
        let state = states[id] ?? CommentState()
        states[id] = state
        let card = CommentCard(state: state)
        configure(card, at: index)
        return card
      }
    } else {
      for (index, view) in cards.visibleItems {
        if let card = view as? CommentCard { configure(card, at: index) }
      }
    }
    if focus, let next, let index = visible.firstIndex(where: { $0.id == next }) {
      DispatchQueue.main.async { [weak self] in
        guard let self, selected == next, displayed.indices.contains(index),
          displayed[index].id == next
        else { return }
        cards.reveal(index, center: true)
      }
    }
  }

  private func configure(_ card: CommentCard, at index: Int) {
    guard let model, displayed.indices.contains(index) else { return }
    let comment = displayed[index]
    card.select = { [weak self] in
      model.selectedID.value = comment.id
      if let line = comment.line { model.review.reveal(line) }
      self?.refresh()
    }
    card.report = { [weak self] message in
      self?.failure = message
      self?.render()
    }
    card.show(comment, review: model.review, selected: comment.id == selected, context: context)
  }

  private func sendAll() {
    guard !sending, let send = model?.review.sendAll else { return }
    (sending, failure) = (true, nil)
    render()
    Task { [weak self] in
      do throws(WorkspaceFailure) { try await send() } catch { self?.failure = error.message }
      self?.sending = false
      self?.render()
    }
  }

  override func placeContents() {
    let width = bounds.width
    let titleSize = heading.intrinsicContentSize
    let titleWidth = min(titleSize.width, max(0, width - 24))
    let commandWidth = min(commands.preferredWidth, max(0, width - 24))
    let stacked = commandWidth + titleWidth + 28 > width
    let actionsHeight = commands.height(for: commandWidth)
    let height = max(40, actionsHeight + 8)
    let extra = stacked ? titleSize.height + 4 : 0
    position(
      heading, leading: 12, top: stacked ? 4 : floor((height - titleSize.height) / 2),
      width: titleWidth, height: titleSize.height)
    position(
      commands, leading: width - commandWidth - 12,
      top: extra + floor((height - actionsHeight) / 2), width: commandWidth, height: actionsHeight)
    let pickerHeight = max(24, tabs.intrinsicContentSize.height)
    tabs.place(x: 8, y: height + extra + 8, width: width - 16, height: pickerHeight)
    var top = height + extra + pickerHeight + 16
    for label in [access, error] where subviews.contains(label) {
      let required = label.height(for: max(1, width - 24))
      label.place(x: 12, y: top, width: width - 24, height: required)
      top += required + 6
    }
    cards.place(x: 0, y: top, width: width, height: bounds.height - top)
    let note = empty.height(for: width)
    empty.place(
      x: 12, y: top + max(0, (bounds.height - top - note) / 2), width: width - 24, height: note)
  }
}

enum FileCommentTime {
  static func label(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: now) { return "\(time) Today" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      return "\(time) Yesterday"
    }
    return "\(date.formatted(.dateTime.month(.abbreviated).day())) \(time)"
  }
}

final class CommentState {
  var expanded = false
  var draft: String?
  var busy = false
}

final class CommentCard: WorkspaceMeasuredSurface {
  let state: CommentState
  var select: (() -> Void)?
  var report: ((String?) -> Void)?
  private var comment: FileCommentLine?
  private var review: FileReviewContext?
  private let anchor = WorkspaceLabel(style: .code, secondary: true, lines: 1)
  private let body = CommentBody(frame: .zero)
  private let author = CommentAuthor(frame: .zero)
  private let commands = WorkspaceControlRow(frame: .zero)
  private let link = WorkspaceButton(
    "Copy Link", symbol: "link", id: "workspace.comment.copyLink", iconOnly: true)
  private let edit = WorkspaceButton("Edit", id: "workspace.comment.edit")
  private let resolve = WorkspaceButton("Resolve")
  private let delete = WorkspaceButton("Delete", id: "workspace.comment.delete")
  private lazy var draft = CommentDraft("Comment", id: "workspace.comment.editText", lines: 2)
  private let save = WorkspaceButton("Save", id: "workspace.comment.save")
  private let cancel = WorkspaceButton("Cancel", id: "workspace.comment.cancel")

  init(state: CommentState) {
    self.state = state
    super.init(frame: .zero)
    delete.buttonRole = .destructive
    link.setHelp("Copy link to this comment")
    configureAccessibility(role: .group)
    save.setMacKey("\r", command: true)
    cancel.setMacKey("\u{1B}")
    for button in [edit, resolve, delete] { button.setBorderless(small: true) }
    addFilteredTap(
      shouldBegin: { [weak self] in self?.selectsCard($0) ?? false },
      onTap: { [weak self] point in if self?.selectsCard(point) == true { self?.select?() } })
    addSubview(commands)
    body.toggle = { [weak self] in
      self?.state.expanded.toggle()
      self?.refreshBody()
    }
    edit.invoke = { [weak self] in
      self?.state.draft = self?.comment?.body
      self?.refreshBody()
      self?.draft.focus()
    }
    save.invoke = { [weak self] in self?.saveDraft() }
    cancel.invoke = { [weak self] in
      self?.state.draft = nil
      self?.refreshBody()
    }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  override func performAccessibilityPress() -> Bool {
    guard state.draft == nil, let select else { return false }
    select()
    return true
  }

  private func selectsCard(_ point: CGPoint) -> Bool {
    state.draft == nil && !commands.frame.contains(point)
      && !body.moreButtonHit(convert(point, to: body))
  }

  func show(
    _ comment: FileCommentLine, review: FileReviewContext, selected: Bool,
    context: NativeViewContext
  ) {
    use(context)
    (self.comment, self.review) = (comment, review)
    if !review.canComment || !comment.canModify || review.update == nil || !comment.isOpen {
      state.draft = nil
    }
    identify("workspace.comment.\(comment.id)", label: comment.body)
    anchor.value = comment.anchor?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    display(anchor, when: comment.anchor != nil)
    let color = selected ? NativeColor.controlAccent : .secondaryLabel
    setSurface(
      background: color.withAlphaComponent(selected ? 0.10 : 0.06),
      border: color.withAlphaComponent(selected ? 1 : 0.2), borderWidth: 1, cornerRadius: 8)
    setMobileAccessibilityActions { [weak self] in
      [WorkspaceCommand(title: "Show comment") { self?.select?() }]
    }
    refreshBody()
  }

  private func refreshBody() {
    guard let comment, let review else { return }
    let editing = state.draft != nil
    display(author, when: !editing)
    display(body, when: !editing)
    commands.use(context)
    commands.trailing = !editing
    if let text = state.draft {
      display(draft, when: true)
      (draft.value, draft.send, draft.cancel) = (text, save.invoke, cancel.invoke)
      draft.changed = { [weak self] in
        guard let self else { return }
        state.draft = draft.value
        validate()
      }
      validate()
      commands.show([save, cancel])
    } else {
      for child in subviews where child is CommentDraft { child.removeFromSuperview() }
      body.show(comment.body, expanded: state.expanded, context: context)
      author.show(comment, context: context)
      updateActions(comment, review: review)
    }
    invalidateMeasurement()
  }

  private func updateActions(_ comment: FileCommentLine, review: FileReviewContext) {
    var buttons: [WorkspaceButton] = []
    if let url = review.commentLink?(comment.id) {
      link.invoke = { Pasteboard.copy(url.absoluteString) }
      buttons.append(link)
    }
    if let update = review.update, review.canComment {
      if comment.isOpen, comment.canModify { buttons.append(edit) }
      resolve.rename(comment.isOpen ? "Resolve" : "Reopen")
      resolve.identify(comment.isOpen ? "workspace.comment.resolve" : "workspace.comment.reopen")
      resolve.setHelp(comment.isOpen ? "Mark as addressed without sending it" : "Move back to Open")
      resolve.invoke = { [weak self] in
        self?.run { () async throws(WorkspaceFailure) in
          try await update(comment, nil, !comment.isOpen)
        }
      }
      buttons.append(resolve)
    }
    if let remove = review.delete, review.canComment, comment.canModify {
      delete.invoke = { [weak self] in
        self?.run { () async throws(WorkspaceFailure) in try await remove(comment) }
      }
      buttons.append(delete)
    }
    for button in buttons { button.isEnabled = !state.busy && context.isEnabled }
    commands.show(buttons)
  }

  private func validate() {
    save.isEnabled = !draft.trimmed.isEmpty && !state.busy && context.isEnabled
  }

  private func saveDraft() {
    let text = draft.trimmed
    guard !text.isEmpty, let comment, let update = review?.update else { return }
    run { [state] () async throws(WorkspaceFailure) in
      try await update(comment, text, nil)
      state.draft = nil
    }
  }

  private func run(_ operation: @escaping () async throws(WorkspaceFailure) -> Void) {
    guard !state.busy, context.isEnabled else { return }
    state.busy = true
    report?(nil)
    Task { [state, report] in
      var failure: String?
      do throws(WorkspaceFailure) { try await operation() } catch { failure = error.message }
      state.busy = false
      report?(failure)
    }
  }

  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let inner = max(1, width - 20)
    var top: CGFloat = 10
    if comment?.anchor != nil {
      let height = anchor.height(for: inner)
      if place { anchor.place(x: 10, y: top, width: inner, height: height) }
      top += height + 8
    }
    let main: WorkspaceSurface = state.draft == nil ? body : draft
    let height = main.preferredSize(in: .init(width: inner)).height
    if place { main.place(x: 10, y: top, width: inner, height: height) }
    top += height + 8
    let commandWidth = min(inner, commands.preferredWidth)
    let commandHeight = commands.height(for: commandWidth)
    let footer = author.preferredSize(in: .init(width: inner)).height
    let editing = state.draft != nil
    let stacked = !editing && inner < commandWidth + 100
    if place && !editing {
      position(
        author, leading: 10, top: top, width: stacked ? inner : inner - commandWidth - 4,
        height: footer)
    }
    top +=
      editing ? commandHeight : stacked ? footer + commandHeight + 4 : max(commandHeight, footer)
    if place {
      position(
        commands, leading: editing ? 10 : 10 + inner - commandWidth, top: top - commandHeight,
        width: commandWidth, height: commandHeight)
    }
    return CGSize(width: width, height: top + 10)
  }
}

private final class CommentBody: WorkspaceSurface {
  private let text = NativeSelectableText(font: WorkspaceTextStyle.small.font)
  private let more = WorkspaceButton("Show more", role: .link, id: "workspace.comment.expand")
  private var expanded = false
  private var long = false
  var toggle: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(text)
    more.invoke = { [weak self] in self?.toggle?() }
    more.setAccentLinkStyle()
  }

  func show(_ body: String, expanded: Bool, context: NativeViewContext) {
    use(context)
    self.expanded = expanded
    long = body.count > 240 || body.count { $0 == "\n" } >= 4
    text.text = body
    text.setLineLimit(expanded ? 0 : 4)
    display(more, when: long)
    more.rename(expanded ? "Show less" : "Show more")
    more.isEnabled = context.isEnabled
  }

  func moreButtonHit(_ point: CGPoint) -> Bool { long && more.frame.contains(point) }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = max(1, limit.width ?? bounds.width)
    let measured = text.height(for: width)
    let height = expanded ? measured : min(measured, ceil(text.font.lineHeight) * 4 + 2)
    return CGSize(width: width, height: height + (long ? 2 + more.intrinsicContentSize.height : 0))
  }

  override func placeContents() {
    let button = more.intrinsicContentSize
    let titleHeight = bounds.height - (long ? button.height + 2 : 0)
    text.place(x: 0, y: 0, width: bounds.width, height: titleHeight)
    position(
      more, leading: 0, top: titleHeight + 2, width: min(bounds.width, button.width),
      height: button.height)
  }
}

private final class CommentAuthor: WorkspaceSurface {
  private let avatar = WorkspaceLabel(style: .caption, lines: 1)
  private let author = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let time = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let sent = WorkspaceLabel("Sent", style: .caption, lines: 1)
  private var isSent = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    avatar.align(.center)
    avatar.font = .systemFont(ofSize: 9, weight: .semibold)
    avatar.textColor = .white
    avatar.configureAccessibility(isElement: false)
    sent.align(.center)
    sent.setSurface(background: .quaternaryFill, cornerRadius: 4)
    avatar.enableClipping()
    sent.enableClipping()
    addSubviews([avatar, author, time])
  }

  func show(_ comment: FileCommentLine, context: NativeViewContext) {
    use(context)
    let name = comment.author ?? "You"
    (author.value, avatar.value, time.value) = (
      name, String(name.prefix(1)).uppercased(), FileCommentTime.label(comment.createdAt)
    )
    isSent = !comment.isOpen
    display(sent, when: isSent)
    let hash = name.unicodeScalars.reduce(UInt32(0)) { ($0 &* 31) &+ $1.value }
    avatar.setSurface(
      background: NativeColor(
        hue: CGFloat(hash % 360) / 360, saturation: 0.6, brightness: 0.75, alpha: 1),
      cornerRadius: 8)
    sent.setSurface(background: .quaternaryFill, cornerRadius: 4)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let height = max(16, author.intrinsicContentSize.height) + 2 + time.intrinsicContentSize.height
    return CGSize(
      width: limit.width ?? bounds.width,
      height: height + (isSent ? sent.intrinsicContentSize.height + 4 : 0))
  }

  override func placeContents() {
    let line = max(16, author.intrinsicContentSize.height)
    position(avatar, leading: 0, top: 0, width: 16, height: 16)
    position(author, leading: 22, top: 0, width: bounds.width - 22, height: line)
    time.place(x: 0, y: line + 2, width: bounds.width, height: time.intrinsicContentSize.height)
    if isSent {
      position(
        sent, leading: 0, top: time.frame.maxY + 2, width: sent.intrinsicContentSize.width + 12,
        height: sent.intrinsicContentSize.height + 2)
    }
  }
}

struct CommentComposer: SurfaceScreen {
  let span: FileTextSpan
  let add: (String, FileTextSpan) async throws(WorkspaceFailure) -> Void
  func render(in surface: CommentSheet) { surface.show(self) }

  func present(in context: NativeViewContext, dismissed: @escaping @MainActor () -> Void = {}) {
    context.presentSheet("Comment", size: CGSize(width: 420, height: 290), onDismiss: dismissed) {
      makeView(in: $0)
    }
  }
}

final class CommentSheet: WorkspaceSurface {
  private let header = WorkspaceLabel(style: .heading)
  private let quote = WorkspaceLabel(style: .code, secondary: true, lines: 4)
  private let text = CommentDraft("Add a comment…", id: "workspace.review.commentText", lines: 3)
  private let failure = WorkspaceLabel(style: .caption)
  private let cancel = WorkspaceButton(
    "Cancel", role: .cancel, id: "workspace.review.commentCancel")
  private let add = WorkspaceButton(
    "Add Comment", role: .primary, id: "workspace.review.commentSend")
  private let actions = WorkspaceControlRow(frame: .zero)
  private var composer: CommentComposer?
  private var sending = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    actions.trailing = true
    actions.show([cancel, add])
    failure.textColor = .systemRed
    text.changed = { [weak self] in self?.validate() }
    text.send = { [weak self] in self?.send() }
    text.cancel = { [weak self] in self?.context.dismiss() }
    cancel.invoke = { [weak self] in self?.context.dismiss() }
    add.invoke = { [weak self] in self?.send() }
    addSubviews([header, quote, text, failure, actions])
  }

  func show(_ input: CommentComposer) {
    if composer?.span != input.span { (text.value, failure.value) = ("", "") }
    composer = input
    (header.value, quote.value) = ("Comment on \(input.span.linesTitle)", input.span.text)
    actions.use(context)
    text.use(context)
    validate()
  }

  private func validate() { add.isEnabled = context.isEnabled && !sending && !text.trimmed.isEmpty }

  override func attached(_ visible: Bool) {
    if visible { DispatchQueue.main.async { [weak self] in self?.text.focus() } }
  }

  private func send() {
    guard let composer, !sending, !text.trimmed.isEmpty, context.isEnabled else { return }
    (sending, failure.value) = (true, "")
    validate()
    requestLayout()
    let draft = text.value
    Task { [weak self] in
      do throws(WorkspaceFailure) {
        try await composer.add(draft, composer.span)
        self?.context.dismiss()
      } catch {
        self?.failure.value = error.message
      }
      self?.sending = false
      self?.validate()
      self?.requestLayout()
    }
  }

  override func placeContents() {
    let width = max(1, bounds.width - 32)
    let title = header.height(for: width)
    let buttons = actions.height(for: width)
    let error = failure.value.isEmpty ? 0 : failure.height(for: width) + 8
    let bottom = bounds.height - buttons - 16
    let available = max(0, bottom - title - 48 - error)
    let input = min(available, text.preferredSize(in: .init(width: width)).height)
    let summary = min(quote.height(for: width), available - input)
    header.place(x: 16, y: 16, width: width, height: title)
    quote.place(x: 16, y: title + 26, width: width, height: summary)
    text.place(x: 16, y: title + 36 + summary, width: width, height: input)
    failure.place(x: 16, y: bottom - error, width: width, height: error)
    actions.place(x: 16, y: bottom, width: width, height: buttons)
  }
}

/// Review state and callbacks exposed to file viewers for inline comments and agent actions.
public struct FileReviewContext {
  /// Open and sent comments on the file.
  public var comments: [FileCommentLine]
  /// Optional shareable link builder for a comment identifier.
  public var commentLink: ((String) -> URL?)?
  /// Notice shown when a linked comment could not be loaded or located.
  public var linkedCommentNotice: String?
  /// Whether the viewer may create, edit, resolve, and send comments.
  public var canComment: Bool
  /// Adds a comment on a span.
  public var add: (String, FileTextSpan) async throws(WorkspaceFailure) -> Void
  /// Scrolls to and marks a 1-based line.
  public var reveal: (UInt64) -> Void
  /// Attaches a span reference to the agent's next message.
  public var attach: ((FileTextSpan) -> Void)?
  /// Quotes a span into the composer to ask about it.
  public var ask: ((FileTextSpan) -> Void)?
  // swiftlint:disable discouraged_optional_boolean
  /// Updates comment text or open state.
  public var update: ((FileCommentLine, String?, Bool?) async throws(WorkspaceFailure) -> Void)?
  // swiftlint:enable discouraged_optional_boolean
  /// Deletes a comment.
  public var delete: ((FileCommentLine) async throws(WorkspaceFailure) -> Void)?
  /// Sends all open comments to the agent.
  public var sendAll: (() async throws(WorkspaceFailure) -> Void)?

  /// Creates a review context.
  public init(
    comments: [FileCommentLine], canComment: Bool,
    add: @escaping (String, FileTextSpan) async throws(WorkspaceFailure) -> Void,
    reveal: @escaping (UInt64) -> Void, attach: ((FileTextSpan) -> Void)?,
    ask: ((FileTextSpan) -> Void)?
  ) {
    (self.comments, self.canComment, self.add, self.reveal, self.attach, self.ask) = (
      comments, canComment, add, reveal, attach, ask
    )
  }

  var openComments: [FileCommentLine] { comments.filter(\.isOpen) }
  var commentsByLine: [UInt64: [FileCommentLine]] {
    Dictionary(grouping: openComments.filter { $0.line != nil }) { $0.line ?? 0 }
  }
}

extension FileTextSpan: Identifiable {
  /// Stable identifier combining path and scalar bounds.
  public var id: String { "\(path)#\(start)-\(end)" }
}

struct FileSpanCommand: Identifiable {
  let id: String
  let title: String.LocalizationValue
  let symbol: String
  let help: String.LocalizationValue
  var enabled = true
  let perform: @MainActor () -> Void

  static func available(
    for span: FileTextSpan, review: FileReviewContext, commentDisabled: Bool = false,
    comment: @escaping (FileTextSpan) -> Void
  ) -> [Self] {
    var result: [Self] = []
    if review.canComment {
      result.append(
        Self(
          id: "workspace.review.comment", title: "Comment", symbol: "text.bubble",
          help: commentDisabled ? "Save your changes to comment on a selection." : "Add a comment",
          enabled: !commentDisabled, perform: { comment(span) }))
    }
    if let attach = review.attach {
      result.append(
        Self(
          id: "workspace.review.attach", title: "Attach to Agent", symbol: "paperclip",
          help: "Attach \(span.linesTitle) to your next message", perform: { attach(span) }))
    }
    if let ask = review.ask {
      result.append(
        Self(
          id: "workspace.review.ask", title: "Ask About This", symbol: "questionmark.bubble",
          help: "Quote this in the message box", perform: { ask(span) }))
    }
    return result
  }
}

extension WorkspaceFile {
  var takesComments: Bool {
    switch preview {
    case .text: true
    case .pdf(_, let truncated): !truncated
    default: false
    }
  }
}
