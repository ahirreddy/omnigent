import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PullRequestCommitHistory {
  static let openInTabTitle = "Open Commit in New Tab"
  let rows: [PullRequestCommitRow]
  let open: (@MainActor (String) -> Void)?
  let openInTab: (@MainActor (String) -> Void)?

  func activate(_ sha: String, newTab: Bool) {
    guard let open else { return }
    (newTab ? openInTab ?? open : open)(sha)
  }
}

extension PullRequestCommitRow {
  nonisolated var historyTitle: String { title.isEmpty ? sha : title }

  func historyLabel(now: Date) -> String {
    [historyTitle, shortSha, author, authoredDate.map { Theme.relativeDate($0, now: now) }]
      .compactMap { $0 }.joined(separator: ", ")
  }
}

// MARK: - PullRequestCommitViews

private typealias RequestCommitTable = PullRequestCommitList
private typealias RequestSinceTable = PullRequestSinceList

struct PullRequestCommitsList {
  let state: PullRequestCommitsState
  let actions: PullRequestChangesActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = RequestCommitContent(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestCommitContent)?.show(self, in: context)
  }
}

final class RequestCommitContent: NativeLayoutView {
  private let header = NativeSlot()
  private let search = NativeSlot()
  private let list = NativeSlot()
  private let controls = NativeStack()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let padded = NativeStack(insets: .init(Theme.Spacing.small), views: [search])
    controls.append(header)
    controls.append(padded)
    controls.append(contentDivider())
    let stack = NativeStack(views: [controls])
    stack.append(list, share: 1)
    addSubview(stack)
    identify("pr-commits")
  }

  func show(_ input: PullRequestCommitsList, in context: NativeViewContext) {
    let state = input.state
    let actions = input.actions
    controls.isHidden =
      state.isUnavailable || (state.commits.isEmpty && (state.error != nil || state.isLoading))
    if state.isUnavailable {
      message("Commits are unavailable.", in: context)
    } else if let error = state.error, state.commits.isEmpty {
      message(error, failure: true, in: context)
    } else if state.isLoading, state.commits.isEmpty {
      list.content = inspectorCentered(
        inspectorSpinner(),
        contentLabel(
          "Loading commits…",
          font: context.font(.callout), color: .secondaryText))
    } else {
      header.content = heading(state, in: context)
      let field = SearchField(
        "Find commits…",
        text: NativeValue(get: { state.query }, set: { actions.setCommitQuery?($0) }),
        escape: {
          guard !state.query.isEmpty else { return false }
          actions.setCommitQuery?("")
          return true
        })
      search.mount(field, in: context)
      (search.content as? BoundControl<SearchField>)?.control.describeContent("Find commits")
      let visible = PullRequestCommitRow.filter(state.commits, query: state.query)
      if state.commits.isEmpty {
        message("No commits", in: context)
      } else if visible.isEmpty {
        let among = state.hasMore ? " among the first \(state.limit)" : ""
        message(
          "No commits match \"\(state.query.trimmingCharacters(in: .whitespaces))\"\(among)",
          in: context)
      } else {
        let history = PullRequestCommitHistory(
          rows: visible, open: actions.openCommit, openInTab: actions.openCommitInTab)
        list.mount(RequestCommitTable(history: history), in: context)
      }
    }
    requestLayout()
  }

  private func heading(_ state: PullRequestCommitsState, in context: NativeViewContext)
    -> NativeView
  {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
      alignment: .center)
    row.append(contentLabel("History", font: context.font(.headline)))
    let title = state.commits.count == 1 ? "1 commit" : "\(state.commits.count) commits"
    row.append(contentLabel(title, font: context.font(.callout, weight: .medium)))
    row.appendSpace()
    if state.hasMore {
      row.append(
        contentLabel(
          "History limited to \(state.limit) commits", font: context.font(.caption1),
          color: .secondaryText), share: 1)
    }
    let column = NativeStack(views: [row, contentDivider()])
    if let error = state.error {
      let label = contentLabel(
        error, font: context.font(.caption1), color: Theme.failure.resolve(in: context))
      column.append(NativeStack(insets: .init(Theme.Spacing.small), views: [label]))
      column.append(contentDivider())
    }
    return column
  }

  private func message(_ text: String, failure: Bool = false, in context: NativeViewContext) {
    let label = contentLabel(
      text, font: context.font(.callout),
      color: failure ? Theme.failure.resolve(in: context) : .secondaryText)
    list.content = NativeStack(insets: .init(Theme.Spacing.medium), views: [label])
  }
}

struct PullRequestCommitBar {
  let state: PullRequestCommitBarState
  let actions: PullRequestChangesActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
      alignment: .center)
    if let back = actions.backToCommits {
      let button = ContentAction("Back", in: context, action: back)
      button.describeContent("Back to commits")
      row.append(button)
    }
    let title = contentLabel(state.title ?? "Commit", font: context.font(.callout), lines: 1)
    title.explain(state.title)
    row.append(title, share: 1)
    row.append(
      contentLabel(
        String(state.sha.prefix(7)),
        font: .monospacedSystemFont(ofSize: context.font(.caption1).pointSize, weight: .regular),
        color: .secondaryText))
    func step(_ label: String, _ symbol: String, _ sha: String?) {
      let button = ContentAction(label, symbol: symbol, iconOnly: true, in: context) {
        if let sha { actions.openCommit?(sha) }
      }
      button.isEnabled = context.isEnabled && sha != nil
      row.append(button)
    }
    step("Previous commit", "chevron.up", state.previous)
    step("Next commit", "chevron.down", state.next)
    return row.named("pr-commit-bar")
  }
}

/// The list is requested only when the picker opens.
struct PullRequestChangesSincePicker {
  let state: PullRequestChangesSinceState
  let actions: PullRequestChangesActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = RequestSincePicker(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestSincePicker)?.show(self, in: context)
  }
}

final class RequestSincePicker: NativeSlot {
  private let popover = PullRequestPopover()
  private let list = NativeSlot()

  func show(_ input: PullRequestChangesSincePicker, in context: NativeViewContext) {
    let button =
      content as? ContentAction
      ?? ContentAction(
        input.state.label, symbol: "chevron.down",
        in: context
      ) {}
    button.describeContent("Changes since")
    button.explain("Changes since")
    button.identify("pr-changes-since")
    button.isEnabled = context.isEnabled
    #if os(macOS)
      button.title = input.state.label
      button.imagePosition = .imageTrailing
      button.setAccessibilityValue(input.state.label)
    #else
      button.configuration?.title = input.state.label
      button.configuration?.imagePlacement = .trailing
      button.accessibilityValue = input.state.label
    #endif
    button.invoke = { [weak self, weak button] in
      guard let self, let button else { return }
      if popover.isShown {
        popover.close()
      } else {
        refresh(input, in: context)
        popover.present(
          list, size: list.contentSizeThatFits(), from: button, compact: true, in: context)
        input.actions.openSince?()
      }
    }
    if button !== content { content = button }
    if popover.isShown { refresh(input, in: context) }
  }

  private func refresh(_ input: PullRequestChangesSincePicker, in context: NativeViewContext) {
    let table = RequestSinceTable(state: input.state) { [weak self] sha in
      input.actions.setSince?(sha)
      self?.popover.close()
    }
    list.mount(table, in: context)
    popover.resize(list.contentSizeThatFits())
  }
}

// MARK: - PullRequestCommitCard

#if os(macOS)
  typealias CommitCardView = NSView
#else
  typealias CommitCardView = UIView
#endif

/// The same two-line timeline card is drawn by each platform's reusable list cells.
final class PullRequestCommitCard: CommitCardView {
  struct Style: Equatable {
    let titleFont: PlatformFont
    let detailFont: PlatformFont
    let surface: PlatformColor
    let border: PlatformColor
    let text: PlatformColor
    let secondary: PlatformColor
    let line: PlatformColor
    let rightToLeft: Bool
    let borderWidth: CGFloat

    init(_ environment: NativeViewContext) {
      #if os(iOS)
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        titleFont = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        detailFont = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      #else
        titleFont = .preferredFont(forTextStyle: .callout)
        detailFont = .preferredFont(forTextStyle: .caption1)
      #endif
      surface = ThemeColor.surface.resolve(in: environment)
      border = ThemeColor.border.resolve(in: environment)
      text = ThemeColor.primary.resolve(in: environment)
      secondary = ThemeColor.secondary.resolve(in: environment)
      line = text.withAlphaComponent(0.13)
      rightToLeft = environment.layoutDirection == .rightToLeft
      borderWidth = environment.colorSchemeContrast == .increased ? 1.5 : 0.5
    }

    var rowHeight: CGFloat {
      titleHeight + detailHeight + Theme.Spacing.tiny + 4 * Theme.Spacing.small
    }
    var titleHeight: CGFloat { ceil(titleFont.ascender - titleFont.descender + titleFont.leading) }
    var detailHeight: CGFloat {
      ceil(detailFont.ascender - detailFont.descender + detailFont.leading)
    }
  }

  private var style: Style?
  private var commit: PullRequestCommitRow?
  private var dateText: String?
  private var enabled = true
  private var heading = NSAttributedString(string: "")
  private var details = NSAttributedString(string: "")

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  func show(_ commit: PullRequestCommitRow, style: Style, enabled: Bool, now: Date) -> Bool {
    let dateText = commit.authoredDate.map { Theme.relativeDate($0, now: now) }
    guard
      self.commit != commit || self.style != style || self.enabled != enabled
        || self.dateText != dateText
    else { return false }
    self.commit = commit
    self.style = style
    self.enabled = enabled
    self.dateText = dateText
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = style.rightToLeft ? .right : .left
    paragraph.baseWritingDirection = style.rightToLeft ? .rightToLeft : .leftToRight
    heading = NSAttributedString(
      string: commit.historyTitle,
      attributes: [
        .font: style.titleFont, .foregroundColor: style.text, .paragraphStyle: paragraph,
      ])
    let value = NSMutableAttributedString(
      string: commit.shortSha,
      attributes: [
        .font: PlatformFont.monospacedSystemFont(
          ofSize: style.detailFont.pointSize, weight: .regular),
        .foregroundColor: style.secondary, .paragraphStyle: paragraph,
      ])
    for field in [commit.author, dateText].compactMap({ $0 }) {
      value.append(
        NSAttributedString(
          string: "  " + field,
          attributes: [
            .font: style.detailFont, .foregroundColor: style.secondary, .paragraphStyle: paragraph,
          ]))
    }
    details = value
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
    return true
  }

  override func draw(_ rect: CGRect) {
    #if os(macOS)
      let context = NSGraphicsContext.current?.cgContext
    #else
      let context = UIGraphicsGetCurrentContext()
    #endif
    guard let style, let context else { return }
    let edge = Theme.Spacing.medium
    let inset = Theme.Spacing.small
    let axis = style.rightToLeft ? bounds.maxX - edge : bounds.minX + edge
    context.saveGState()
    defer { context.restoreGState() }
    if !enabled { context.setAlpha(0.5) }
    context.setFillColor(style.line.cgColor)
    context.fill(
      CGRect(x: axis - 0.5, y: inset, width: 1, height: max(0, bounds.height - 2 * inset)))
    context.setFillColor(style.secondary.cgColor)
    context.fillEllipse(in: CGRect(x: axis - 3.5, y: bounds.midY - 3.5, width: 7, height: 7))
    var card = bounds.insetBy(dx: edge, dy: inset)
    card.size.width = max(0, card.width - inset - 1)
    if !style.rightToLeft { card.origin.x += inset + 1 }
    guard card.width > 2 * inset else { return }
    let path = CGMutablePath()
    path.addRoundedRect(in: card, cornerWidth: Theme.Radius.small, cornerHeight: Theme.Radius.small)
    context.addPath(path)
    context.setFillColor(style.surface.cgColor)
    context.setStrokeColor(style.border.cgColor)
    context.setLineWidth(style.borderWidth)
    context.drawPath(using: .fillStroke)
    let text = card.insetBy(dx: inset, dy: 0)
    let titleTop = text.midY - (style.titleHeight + Theme.Spacing.tiny + style.detailHeight) / 2
    heading.draw(
      in: CGRect(x: text.minX, y: titleTop, width: text.width, height: style.titleHeight))
    details.draw(
      in: CGRect(
        x: text.minX, y: titleTop + style.titleHeight + Theme.Spacing.tiny,
        width: text.width, height: style.detailHeight))
  }
}

// MARK: - MacPullRequestCommitList

/// Cross-platform commit history list backed by ``NativeListView``.
struct PullRequestCommitList: NativeControlConfiguration {
  let history: PullRequestCommitHistory

  typealias Coordinator = Void
  typealias Control = PullRequestCommitListView

  func makeControl(context: Context) -> PullRequestCommitListView { PullRequestCommitListView() }

  func refresh(_ view: PullRequestCommitListView, context: Context) {
    view.update(history, environment: context.environment)
  }
}

final class PullRequestCommitListView: NativeLayoutView {
  let list: NativeListView<Int, String>
  private var history: PullRequestCommitHistory?
  private var commits: [String: PullRequestCommitRow] = [:]
  private var style: PullRequestCommitCard.Style?

  override init(frame: CGRect) {
    list = NativeListView(style: .plain, rowHeight: .fixed(52))
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  private func configureList() {
    list.showsSeparators = false
    list.activationPolicy = .singleClick
    list.activatesOnReturn = true
    list.activatesOnSpace = true
    list.canSelect = { [weak self] _ in self?.history?.open != nil }
    list.onActivate = { [weak self] sha, activation in
      self?.history?.activate(sha, newTab: activation.commandModifier)
    }
    list.typeSelectString = { [weak self] sha in self?.commits[sha]?.historyTitle }
    list.contextMenu = { [weak self] sha in
      guard let openInTab = self?.history?.openInTab else { return [] }
      return [
        NativeListAction(title: PullRequestCommitHistory.openInTabTitle) { openInTab(sha) }
      ]
    }
    #if os(macOS)
      list.tableView.setAccessibilityLabel("Commit history")
      list.selectionMode = .single(allowsEmpty: true)
      list.reuseID = { _ in "commit-row" }
      list.makeRow = { _ in MacCommitHistoryCell() }
      list.configureRow = { [weak self] view, sha, _ in
        guard let self, let history = self.history, let style = self.style,
          let commit = self.commits[sha], let cell = view as? MacCommitHistoryCell
        else { return }
        cell.show(commit, style: style, history: history, now: .now)
      }
    #else
      list.tableView.accessibilityLabel = "Commit history"
      list.selectionMode = .none
      list.reuseID = { _ in "commit" }
      list.makeUIKitCell = { _, key in
        MobileCommitHistoryCell(style: .default, reuseIdentifier: key)
      }
      list.configureUIKitCell = { [weak self] cell, sha, _ in
        guard let self, let history = self.history, let style = self.style,
          let commit = self.commits[sha], let cell = cell as? MobileCommitHistoryCell
        else { return }
        cell.show(commit, style: style, history: history, now: .now)
      }
    #endif
  }

  func update(_ next: PullRequestCommitHistory, environment: NativeViewContext) {
    history = next
    commits = Dictionary(next.rows.map { ($0.sha, $0) }, uniquingKeysWith: { first, _ in first })
    let nextStyle = PullRequestCommitCard.Style(environment)
    let heightChanged = style?.rowHeight != nextStyle.rowHeight
    style = nextStyle
    if heightChanged { list.rowHeight = .fixed(nextStyle.rowHeight) }
    list.apply(rows: next.rows.map(\.sha))
  }
}

#if os(macOS)
  final class MacCommitHistoryCell: NSTableCellView {
    let card = PullRequestCommitCard(frame: .zero)
    private var sha = ""
    private var open: (@MainActor (String) -> Void)?
    private var openInTab: (@MainActor (String) -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      card.autoresizingMask = [.width, .height]
      card.frame = bounds
      card.setAccessibilityElement(false)
      addSubview(card)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ commit: PullRequestCommitRow, style: PullRequestCommitCard.Style,
      history: PullRequestCommitHistory, now: Date
    ) {
      let hadTabAction = openInTab != nil
      sha = commit.sha
      open = history.open
      openInTab = history.openInTab
      guard
        card.show(commit, style: style, enabled: open != nil, now: now)
          || hadTabAction != (openInTab != nil)
      else { return }
      setAccessibilityIdentifier("pr-commit-\(commit.shortSha)")
      setAccessibilityLabel(commit.historyLabel(now: now))
      setAccessibilityEnabled(open != nil)
      toolTip = commit.authoredDate?.formatted(date: .abbreviated, time: .shortened)
      let tabTitle = PullRequestCommitHistory.openInTabTitle
      setAccessibilityCustomActions(
        openInTab == nil
          ? []
          : [
            NSAccessibilityCustomAction(name: tabTitle) { [weak self] in
              self?.openTab() ?? false
            }
          ])
    }

    override func accessibilityPerformPress() -> Bool {
      guard let open else { return false }
      open(sha)
      return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard openInTab != nil else { return super.menu(for: event) }
      let menu = NSMenu()
      let item = menu.addItem(
        withTitle: PullRequestCommitHistory.openInTabTitle, action: #selector(openMenuCommit(_:)),
        keyEquivalent: "")
      item.target = self
      item.representedObject = sha
      return menu
    }

    @objc private func openMenuCommit(_ sender: NSMenuItem) {
      if let id = sender.representedObject as? String { openInTab?(id) }
    }

    private func openTab() -> Bool {
      guard let openInTab else { return false }
      openInTab(sha)
      return true
    }
  }
#else
  final class MobileCommitHistoryCell: UITableViewCell {
    let card = PullRequestCommitCard(frame: .zero)
    private var sha = ""
    private var open: (@MainActor (String) -> Void)?
    private var openInTab: (@MainActor (String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      backgroundColor = .clear
      card.isOpaque = false
      card.backgroundColor = .clear
      card.contentMode = .redraw
      card.isUserInteractionEnabled = false
      card.isAccessibilityElement = false
      card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      card.frame = contentView.bounds
      contentView.addSubview(card)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ commit: PullRequestCommitRow, style: PullRequestCommitCard.Style,
      history: PullRequestCommitHistory, now: Date
    ) {
      let hadTabAction = openInTab != nil
      sha = commit.sha
      open = history.open
      openInTab = history.openInTab
      guard
        card.show(commit, style: style, enabled: open != nil, now: now)
          || hadTabAction != (openInTab != nil)
      else { return }
      accessibilityIdentifier = "pr-commit-\(commit.shortSha)"
      accessibilityLabel = commit.historyLabel(now: now)
      accessibilityTraits = open == nil ? [.button, .notEnabled] : .button
      let tabTitle = PullRequestCommitHistory.openInTabTitle
      accessibilityCustomActions =
        openInTab == nil
        ? nil
        : [
          UIAccessibilityCustomAction(name: tabTitle) { [weak self] _ in
            guard let self, let openInTab else { return false }
            openInTab(sha)
            return true
          }
        ]
    }

    override func accessibilityActivate() -> Bool {
      guard let open else { return false }
      open(sha)
      return true
    }
  }
#endif
