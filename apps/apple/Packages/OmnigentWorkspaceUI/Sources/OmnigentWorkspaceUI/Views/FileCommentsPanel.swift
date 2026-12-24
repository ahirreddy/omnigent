public import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Open and sent comments. Selection can also arrive from a review link or a mark in the document.
struct FileCommentsPanel: WorkspaceScreen {
  let review: FileReviewContext
  let selectedID: NativeValue<String?>
  let close: () -> Void

  func makeView() -> NativeView {
    let pane = FileCommentsPane(frame: .zero)
    update(pane)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? FileCommentsPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

private final class FileCommentsPane: WorkspaceSurface {
  private let heading = WorkspaceLabel("Comments", style: .heading, lines: 1)
  private let close = WorkspaceButton(
    "Hide Comments", symbol: "xmark",
    id: "workspace.comments.close", iconOnly: true)
  private let address = WorkspaceButton(
    "Address All", symbol: "wand.and.sparkles",
    id: "workspace.comments.addressAll")
  private let commands = WorkspaceControlRow(frame: .zero)
  private let tabs = WorkspaceSegments(label: "Comments", id: "workspace.comments.tabs")
  private let access = WorkspaceLabel(
    "You have read-only access to this session.", style: .small,
    secondary: true)
  private let error = WorkspaceLabel(style: .caption)
  private let empty = WorkspaceLabel(style: .small, secondary: true)
  private let cards = PreviewSections(frame: .zero)
  private var model: FileCommentsPanel?
  private var open = true
  private var sending = false
  private var failure: String?
  private var selected: String?
  private enum Tab { case open, sent }
  private var selectedTab: Tab?
  private var displayed: [FileCommentLine] = []
  private var states: [String: CommentState] = [:]

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.comments")
    empty.align(.center)
    error.identify("workspace.comments.failure")
    error.textColor = .systemRed
    #if os(macOS)
      address.controlSize = .small
      address.toolTip = "Send the open comments to the agent"
    #else
      address.accessibilityHint = "Send the open comments to the agent"
    #endif
    address.invoke = { [weak self] in self?.sendAll() }
    tabs.choose = { [weak self] index in
      self?.open = index == 0
      self?.render()
    }
    for child in [heading, commands, tabs] as [NativeView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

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
      [title("Open", count), title("Sent", review.comments.count - count)],
      selected: open ? 0 : 1)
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
    selected = next
    displayed = visible
    display(cards, when: !visible.isEmpty)
    display(empty, when: visible.isEmpty)
    empty.value = open ? "No open comments." : "No sent comments."
    if changed {
      cards.show(
        count: visible.count, spacing: 8, padding: 10, estimate: 128,
        context: context
      ) { [weak self] index in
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
    sending = true
    failure = nil
    render()
    Task { [weak self] in
      do throws(WorkspaceFailure) {
        try await send()
      } catch {
        self?.failure = error.message
      }
      self?.sending = false
      self?.render()
    }
  }

  override func placeContents() {
    let width = bounds.width
    let titleWidth = min(heading.intrinsicContentSize.width, max(0, width - 24))
    let commandWidth = min(commands.preferredWidth, max(0, width - 24))
    let stacked = commandWidth + titleWidth + 28 > width
    let actionsHeight = commands.height(for: commandWidth)
    let height = max(40, actionsHeight + 8)
    let extra = stacked ? heading.intrinsicContentSize.height + 4 : 0
    position(
      heading, leading: 12,
      top: stacked ? 4 : floor((height - heading.intrinsicContentSize.height) / 2),
      width: titleWidth, height: heading.intrinsicContentSize.height)
    position(
      commands, leading: width - commandWidth - 12,
      top: extra + floor((height - actionsHeight) / 2),
      width: commandWidth, height: actionsHeight)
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

// MARK: - Comment Card

/// Edits, expansion and pending operations survive scrolling a card off screen.
final class CommentState {
  var expanded = false
  var draft: String?
  var busy = false
}

final class CommentCard: WorkspaceSurface {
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
    "Copy Link", symbol: "link", id: "workspace.comment.copyLink",
    iconOnly: true)
  private let edit = WorkspaceButton("Edit", id: "workspace.comment.edit")
  private let resolve = WorkspaceButton("Resolve")
  private let delete = WorkspaceButton("Delete", id: "workspace.comment.delete")
  private lazy var draft = CommentDraft("Comment", id: "workspace.comment.editText", lines: 2)
  private let save = WorkspaceButton("Save", id: "workspace.comment.save")
  private let cancel = WorkspaceButton("Cancel", id: "workspace.comment.cancel")

  init(state: CommentState) {
    self.state = state
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = 8
      layer?.borderWidth = 1
      delete.hasDestructiveAction = true
      save.keyEquivalent = "\r"
      save.keyEquivalentModifierMask = .command
      cancel.keyEquivalent = "\u{1B}"
      cancel.keyEquivalentModifierMask = []
      link.toolTip = "Copy link to this comment"
      for button in [edit, resolve, delete] {
        button.isBordered = false
        button.controlSize = .small
      }
      setAccessibilityRole(.group)
      let tap = NSClickGestureRecognizer(target: self, action: #selector(tapped(_:)))
      tap.delegate = self
    #else
      layer.cornerRadius = 8
      layer.borderWidth = 1
      delete.tintColor = .systemRed
      let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
      tap.cancelsTouchesInView = false
    #endif
    addGestureRecognizer(tap)
    addSubview(commands)
    body.toggle = { [weak self] in self?.toggle() }
    edit.invoke = { [weak self] in self?.beginEditing() }
    save.invoke = { [weak self] in self?.saveDraft() }
    cancel.invoke = { [weak self] in
      self?.state.draft = nil
      self?.refreshBody()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  #if os(macOS)
    @objc private func tapped(_ gesture: NSClickGestureRecognizer) {
      activate(gesture.location(in: self))
    }

    override func accessibilityPerformPress() -> Bool {
      guard state.draft == nil, let select else { return false }
      select()
      return true
    }
  #else
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
      activate(gesture.location(in: self))
    }
  #endif

  private func selectsCard(_ point: CGPoint) -> Bool {
    state.draft == nil && !commands.frame.contains(point)
      && !body.moreButtonHit(convert(point, to: body))
  }

  private func activate(_ point: CGPoint) {
    if selectsCard(point) { select?() }
  }

  func show(
    _ comment: FileCommentLine, review: FileReviewContext, selected: Bool,
    context: NativeViewContext
  ) {
    use(context)
    self.comment = comment
    self.review = review
    if !review.canComment || !comment.canModify || review.update == nil || !comment.isOpen {
      state.draft = nil
    }
    identify("workspace.comment.\(comment.id)", label: comment.body)
    anchor.value = comment.anchor?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    display(anchor, when: comment.anchor != nil)
    #if os(macOS)
      let color = selected ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
      layer?.backgroundColor = color.withAlphaComponent(selected ? 0.10 : 0.06).cgColor
      layer?.borderColor = color.withAlphaComponent(selected ? 1 : 0.2).cgColor
    #else
      let color: UIColor = selected ? tintColor : .secondaryLabel
      backgroundColor = color.withAlphaComponent(selected ? 0.10 : 0.06)
      layer.borderColor = color.withAlphaComponent(selected ? 1 : 0.2).cgColor
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: "Show comment") { [weak self] _ in
          self?.select?()
          return true
        }
      ]
    #endif
    refreshBody()
  }

  private func toggle() {
    state.expanded.toggle()
    refreshBody()
  }

  private func beginEditing() {
    state.draft = comment?.body
    refreshBody()
    draft.focus()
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
      draft.value = text
      draft.send = save.invoke
      draft.cancel = cancel.invoke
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
      #if os(macOS)
        resolve.toolTip =
          comment.isOpen ? "Mark as addressed without sending it" : "Move back to Open"
      #endif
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
      do throws(WorkspaceFailure) {
        try await operation()
      } catch {
        failure = error.message
      }
      state.busy = false
      report?(failure)
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width ?? bounds.width, place: false)
  }

  override func placeContents() { _ = measure(bounds.width, place: true) }

  private func measure(_ width: CGFloat, place: Bool) -> CGSize {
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
        commands, leading: editing ? 10 : 10 + inner - commandWidth,
        top: top - commandHeight, width: commandWidth, height: commandHeight)
    }
    return CGSize(width: width, height: top + 10)
  }
}

#if os(macOS)
  extension CommentCard: NSGestureRecognizerDelegate {
    func gestureRecognizer(
      _ gestureRecognizer: NSGestureRecognizer,
      shouldAttemptToRecognizeWith event: NSEvent
    ) -> Bool {
      selectsCard(convert(event.locationInWindow, from: nil))
    }
  }
#endif

// MARK: - Comment Body

private final class CommentBody: WorkspaceSurface {
  #if os(macOS)
    private let text = WorkspaceLabel(style: .small)
  #else
    private let text = UITextView()
  #endif
  private let more = WorkspaceButton("Show more", id: "workspace.comment.expand")
  private var expanded = false
  private var long = false
  var toggle: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(text)
    more.invoke = { [weak self] in self?.toggle?() }
    #if os(macOS)
      text.isSelectable = true
      more.isBordered = false
      more.contentTintColor = .controlAccentColor
      more.controlSize = .small
    #else
      text.textContainerInset = .zero
      text.textContainer.lineFragmentPadding = 0
      text.font = .preferredFont(forTextStyle: .callout)
      text.adjustsFontForContentSizeCategory = true
      text.isScrollEnabled = false
      text.isSelectable = true
      text.isEditable = false
      text.backgroundColor = .clear
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ body: String, expanded: Bool, context: NativeViewContext) {
    use(context)
    self.expanded = expanded
    long = body.count > 240 || body.count { $0 == "\n" } >= 4
    #if os(macOS)
      text.value = body
      text.maximumNumberOfLines = expanded ? 0 : 4
    #else
      if text.text != body { text.text = body }
      text.textContainer.maximumNumberOfLines = expanded ? 0 : 4
    #endif
    display(more, when: long)
    more.rename(expanded ? "Show less" : "Show more")
    more.isEnabled = context.isEnabled
  }

  func moreButtonHit(_ point: CGPoint) -> Bool { long && more.frame.contains(point) }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = max(1, limit.width ?? bounds.width)
    #if os(macOS)
      let measured = text.height(for: width)
      let line = ceil(WorkspaceTextStyle.small.font.boundingRectForFont.height)
    #else
      let measured = ceil(
        text.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      let line = ceil(text.font?.lineHeight ?? 20)
    #endif
    let height = expanded ? measured : min(measured, line * 4 + 2)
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
    sent.align(.center)
    #if os(macOS)
      avatar.wantsLayer = true
      avatar.layer?.cornerRadius = 8
      avatar.setAccessibilityElement(false)
      sent.wantsLayer = true
      sent.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      sent.layer?.cornerRadius = 4
    #else
      avatar.layer.cornerRadius = 8
      avatar.layer.masksToBounds = true
      avatar.isAccessibilityElement = false
      sent.backgroundColor = .quaternarySystemFill
      sent.layer.cornerRadius = 4
      sent.layer.masksToBounds = true
    #endif
    addSubview(avatar)
    addSubview(author)
    addSubview(time)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ comment: FileCommentLine, context: NativeViewContext) {
    use(context)
    let name = comment.author ?? "You"
    author.value = name
    avatar.value = String(name.prefix(1)).uppercased()
    time.value = FileCommentTime.label(comment.createdAt)
    isSent = !comment.isOpen
    display(sent, when: isSent)
    let hash = name.unicodeScalars.reduce(UInt32(0)) { ($0 &* 31) &+ $1.value }
    let color = NativeColor(
      hue: CGFloat(hash % 360) / 360, saturation: 0.6, brightness: 0.75, alpha: 1)
    #if os(macOS)
      avatar.layer?.backgroundColor = color.cgColor
    #else
      avatar.backgroundColor = color
    #endif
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
        sent, leading: 0, top: time.frame.maxY + 2,
        width: sent.intrinsicContentSize.width + 12, height: sent.intrinsicContentSize.height + 2)
    }
  }
}

// MARK: - Comment Composer

struct CommentComposer: WorkspaceScreen {
  let span: FileTextSpan
  let add: (String, FileTextSpan) async throws(WorkspaceFailure) -> Void

  func makeView() -> NativeView {
    let view = CommentSheet(frame: .zero)
    update(view)
    return view
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let sheet = view as? CommentSheet else { return }
    sheet.bind(context) { [weak sheet] in sheet?.show(self) }
  }

  func present(in context: NativeViewContext, dismissed: @escaping @MainActor () -> Void = {}) {
    context.presentSheet("Comment", size: CGSize(width: 420, height: 290), onDismiss: dismissed) {
      makeView(in: $0)
    }
  }
}

private final class CommentSheet: WorkspaceSurface {
  private let header = WorkspaceLabel(style: .heading)
  private let quote = WorkspaceLabel(style: .code, secondary: true, lines: 4)
  private let text = CommentDraft("Add a comment…", id: "workspace.review.commentText", lines: 3)
  private let failure = WorkspaceLabel(style: .caption)
  private let cancel = WorkspaceButton("Cancel", id: "workspace.review.commentCancel")
  private let add = WorkspaceButton("Add Comment", id: "workspace.review.commentSend")
  private let actions = WorkspaceControlRow(frame: .zero)
  private var composer: CommentComposer?
  private var sending = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    actions.trailing = true
    actions.show([cancel, add])
    failure.textColor = .systemRed
    #if os(macOS)
      add.keyEquivalent = "\r"
      add.keyEquivalentModifierMask = []
      cancel.keyEquivalent = "\u{1B}"
      cancel.keyEquivalentModifierMask = []
    #endif
    text.changed = { [weak self] in self?.validate() }
    text.send = { [weak self] in self?.send() }
    text.cancel = { [weak self] in self?.context.dismiss() }
    cancel.invoke = { [weak self] in self?.context.dismiss() }
    add.invoke = { [weak self] in self?.send() }
    for view in [header, quote, text, failure, actions] as [NativeView] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ input: CommentComposer) {
    if composer?.span != input.span {
      text.value = ""
      failure.value = ""
    }
    composer = input
    header.value = "Comment on \(input.span.linesTitle)"
    quote.value = input.span.text
    actions.use(context)
    text.use(context)
    validate()
  }

  private func validate() {
    add.isEnabled = context.isEnabled && !sending && !text.trimmed.isEmpty
  }

  override func attached(_ visible: Bool) {
    if visible {
      DispatchQueue.main.async { [weak self] in self?.text.focus() }
    }
  }

  private func send() {
    guard let composer, !sending, !text.trimmed.isEmpty, context.isEnabled else { return }
    sending = true
    failure.value = ""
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

// MARK: - Comment Draft

/// A multiline field shared by card edits and new comments.
final class CommentDraft: WorkspaceSurface {
  #if os(macOS)
    private let field: WorkspaceInput
  #else
    private let field = UITextView()
    private let prompt: WorkspaceLabel
  #endif
  var changed: (() -> Void)?
  var send: (() -> Void)?
  var cancel: (() -> Void)?
  private let minimumLines: CGFloat

  init(_ placeholder: String, id: String, lines: CGFloat) {
    minimumLines = lines
    #if os(macOS)
      field = WorkspaceInput(placeholder, id: id)
    #else
      prompt = WorkspaceLabel(placeholder, style: .small, secondary: true, lines: 1)
    #endif
    super.init(frame: .zero)
    addSubview(field)
    #if os(macOS)
      field.font = WorkspaceTextStyle.body.font
      field.textField.maximumNumberOfLines = 8
      field.textField.cell?.usesSingleLineMode = false
      field.textField.cell?.wraps = true
      field.textField.cell?.isScrollable = false
      field.changed = { [weak self] _ in self?.edited() }
      field.submitted = { [weak self] in self?.send?() }
      field.escaped = { [weak self] in self?.cancel?() }
    #else
      field.font = .preferredFont(forTextStyle: .body)
      field.adjustsFontForContentSizeCategory = true
      field.identify(id, label: placeholder)
      field.delegate = self
      field.layer.cornerRadius = 8
      field.backgroundColor = .secondarySystemFill
      prompt.isUserInteractionEnabled = false
      addSubview(prompt)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  var value: String {
    get {
      #if os(macOS)
        field.value
      #else
        field.text
      #endif
    }
    set {
      guard newValue != value else { return }
      #if os(macOS)
        field.value = newValue
      #else
        field.text = newValue
      #endif
      edited()
    }
  }

  var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

  func focus() {
    #if os(macOS)
      field.focus()
      (field.textField.currentEditor() as? NSTextView)?.selectedRange = NSRange(
        location: value.utf16.count, length: 0)
    #else
      field.becomeFirstResponder()
    #endif
  }

  private func edited() {
    #if os(iOS)
      prompt.isHidden = !value.isEmpty
    #endif
    changed?()
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = max(1, limit.width ?? bounds.width)
    #if os(macOS)
      let line = ceil(WorkspaceTextStyle.body.font.boundingRectForFont.height)
      let height = field.contentSizeThatFits(width: width).height
    #else
      let line = ceil(field.font?.lineHeight ?? 20)
      let height = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    #endif
    return CGSize(width: width, height: min(line * 8 + 12, max(height, line * minimumLines + 12)))
  }

  override func placeContents() {
    field.place(in: bounds)
    #if os(iOS)
      prompt.place(x: 6, y: 8, width: bounds.width - 12, height: prompt.intrinsicContentSize.height)
    #endif
  }
}

#if os(iOS)
  extension CommentDraft: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { edited() }
  }
#endif

// MARK: - Review Context

/// What the file viewer offers for reviewing a file: its comments, leaving new ones, and
/// handing a span to the agent.
public struct FileReviewContext {
  /// The file's comments, open and sent.
  public var comments: [FileCommentLine]
  /// A shareable web link for the given comment, including for read-only viewers.
  public var commentLink: ((String) -> URL?)?
  /// Why the linked comment could not be shown, once the read has finished.
  public var linkedCommentNotice: String?
  /// The viewer may leave, edit, resolve and send comments.
  public var canComment: Bool
  /// Leaves a comment.
  public var add: (String, FileTextSpan) async throws(WorkspaceFailure) -> Void
  /// Scrolls to and marks a line.
  public var reveal: (UInt64) -> Void
  /// Attaches a span to the agent's next message; `nil` hides it.
  public var attach: ((FileTextSpan) -> Void)?
  /// Quotes a span into the composer to ask about it; `nil` hides it.
  public var ask: ((FileTextSpan) -> Void)?
  // swiftlint:disable discouraged_optional_boolean
  /// Changes a comment's text (`body`) or state (`open`); `nil` hides Edit, Resolve, Reopen.
  public var update: ((FileCommentLine, String?, Bool?) async throws(WorkspaceFailure) -> Void)?
  // swiftlint:enable discouraged_optional_boolean
  /// Deletes a comment; `nil` hides Delete.
  public var delete: ((FileCommentLine) async throws(WorkspaceFailure) -> Void)?
  /// Sends the open comments to the agent ("Address All"); `nil` disables it.
  public var sendAll: (() async throws(WorkspaceFailure) -> Void)?

  /// A context.
  /// - Parameters:
  ///   - comments: The file's comments.
  ///   - canComment: The viewer may leave comments.
  ///   - add: Leaves a comment.
  ///   - reveal: Scrolls to a line.
  ///   - attach: Attaches a span to the agent.
  ///   - ask: Quotes a span into the composer.
  public init(
    comments: [FileCommentLine], canComment: Bool,
    add: @escaping (String, FileTextSpan) async throws(WorkspaceFailure) -> Void,
    reveal: @escaping (UInt64) -> Void, attach: ((FileTextSpan) -> Void)?,
    ask: ((FileTextSpan) -> Void)?
  ) {
    self.comments = comments
    self.canComment = canComment
    self.add = add
    self.reveal = reveal
    self.attach = attach
    self.ask = ask
  }

  /// The open comments, which the file marks.
  var openComments: [FileCommentLine] { comments.filter(\.isOpen) }

  /// The open comments by the line they start on.
  var commentsByLine: [UInt64: [FileCommentLine]] {
    Dictionary(grouping: openComments.filter { $0.line != nil }) { $0.line ?? 0 }
  }
}

extension FileTextSpan: Identifiable {
  /// The file and range.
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
  /// Its text, or a PDF's selected text, takes review comments.
  var takesComments: Bool {
    switch preview {
    case .text: true
    case .pdf(_, let truncated): !truncated
    default: false
    }
  }
}
