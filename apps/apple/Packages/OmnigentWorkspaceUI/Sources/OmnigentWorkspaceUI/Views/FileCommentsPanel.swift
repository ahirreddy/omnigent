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
    close.invoke = model.close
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
