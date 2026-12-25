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

final class RequestCommitContent: NativeLayoutView {
  private let header = NativeSlot()
  private let search = NativeSlot()
  private let list = NativeSlot()
  private let controls = NativeStack()

  override init(frame: CGRect) {
    super.init(frame: frame)
    controls.append(header)
    controls.append(prPadded(search, divider: true))
    let stack = NativeStack(views: [controls])
    stack.append(list, share: 1)
    addSubview(stack)
    identify("pr-commits")
  }

  func show(
    _ state: PullRequestCommitsState, actions: PullRequestChangesActions,
    in context: NativeViewContext
  ) {
    controls.isHidden =
      state.isUnavailable || (state.commits.isEmpty && (state.error != nil || state.isLoading))
    if state.isUnavailable {
      message("Commits are unavailable.", in: context)
    } else if let error = state.error, state.commits.isEmpty {
      message(error, failure: true, in: context)
    } else if state.isLoading, state.commits.isEmpty {
      list.content = inspectorCentered(inspectorSpinner(), prLabel("Loading commits…", in: context))
    } else {
      header.content = heading(state, in: context)
      search.mount(
        SearchField(
          "Find commits…",
          text: NativeValue(get: { state.query }, set: { actions.setCommitQuery?($0) }),
          escape: {
            guard !state.query.isEmpty else { return false }
            actions.setCommitQuery?("")
            return true
          }),
        in: context)
      (search.content as? BoundControl<SearchField>)?.control.describeContent("Find commits")
      let visible = PullRequestCommitRow.filter(state.commits, query: state.query)
      if state.commits.isEmpty {
        message("No commits", in: context)
      } else if visible.isEmpty {
        let among = state.hasMore ? " among the first \(state.limit)" : ""
        let trimmed = state.query.trimmingCharacters(in: .whitespaces)
        message("No commits match \"\(trimmed)\"\(among)", in: context)
      } else {
        let history = PullRequestCommitHistory(
          rows: visible, open: actions.openCommit, openInTab: actions.openCommitInTab)
        list.reuse { PullRequestCommitListView() }.update(history, environment: context)
      }
    }
    requestLayout()
  }

  private func heading(_ state: PullRequestCommitsState, in context: NativeViewContext)
    -> NativeView
  {
    let count = state.commits.count == 1 ? "1 commit" : "\(state.commits.count) commits"
    let row = prRow(
      insets: .init(Theme.Spacing.small),
      [
        prLabel("History", style: .headline, color: .primaryText, in: context),
        prLabel(count, weight: .medium, color: .primaryText, in: context),
      ])
    row.appendSpace()
    if state.hasMore {
      row.append(
        prLabel("History limited to \(state.limit) commits", style: .caption1, in: context),
        share: 1)
    }
    let column = NativeStack(views: [row, contentDivider()])
    if let error = state.error {
      column.append(
        prPadded(
          prLabel(error, style: .caption1, color: Theme.failure.resolve(in: context), in: context),
          divider: true))
    }
    return column
  }

  private func message(_ text: String, failure: Bool = false, in context: NativeViewContext) {
    let color = failure ? Theme.failure.resolve(in: context) : .secondaryText
    list.content = prPadded(prLabel(text, color: color, in: context), Theme.Spacing.medium)
  }
}

func prCommitBar(
  _ state: PullRequestCommitBarState, actions: PullRequestChangesActions,
  in context: NativeViewContext
) -> NativeView {
  let row = prRow(
    insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall))
  if let back = actions.backToCommits {
    row.append(prAction("Back", label: "Back to commits", in: context, action: back))
  }
  let title = prLabel(state.title ?? "Commit", color: .primaryText, lines: 1, in: context)
  title.explain(state.title)
  row.append(title, share: 1)
  row.append(
    contentLabel(
      String(state.sha.prefix(7)), font: .monospaced(size: context.font(.caption1).pointSize),
      color: .secondaryText))
  for (label, symbol, sha) in [
    ("Previous commit", "chevron.up", state.previous),
    ("Next commit", "chevron.down", state.next),
  ] {
    row.append(
      prIconAction(label, symbol: symbol, enabled: context.isEnabled && sha != nil, in: context) {
        if let sha { actions.openCommit?(sha) }
      })
  }
  return row.named("pr-commit-bar")
}

struct PullRequestChangesSincePicker: PRMountable {
  let state: PullRequestChangesSinceState
  let actions: PullRequestChangesActions
  func makeHost(in context: NativeViewContext) -> RequestSincePicker { RequestSincePicker() }
}

final class RequestSincePicker: NativeSlot, PRViewHost {
  private let popover = PullRequestPopover()
  private let list = PullRequestSinceListView()

  func show(_ input: PullRequestChangesSincePicker, in context: NativeViewContext) {
    let button = reuse {
      ContentAction(input.state.label, symbol: "chevron.down", in: context) {}
    }
    button.configureAccessibility(
      id: "pr-changes-since", label: "Changes since", value: input.state.label,
      help: "Changes since")
    button.setToolTip("Changes since")
    button.isEnabled = context.isEnabled
    button.setTrailingImageTitle(input.state.label)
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
    if popover.isShown { refresh(input, in: context) }
  }

  private func refresh(_ input: PullRequestChangesSincePicker, in context: NativeViewContext) {
    list.update(input.state, environment: context) { [weak self] sha in
      input.actions.setSince?(sha)
      self?.popover.close()
    }
    popover.resize(list.contentSizeThatFits())
  }
}

final class PullRequestCommitListView: NativeLayoutView {
  let list = NativeListView<Int, String>(style: .plain, rowHeight: .fixed(52))
  private var history: PullRequestCommitHistory?
  private var commits: [String: PullRequestCommitRow] = [:]
  private var style: CommitHistoryRowView.Style?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "Commit history", reuseID: "commit-row")
    list.canSelect = { [weak self] _ in self?.history?.open != nil }
    list.onActivate = { [weak self] sha, activation in
      self?.history?.activate(sha, newTab: activation.commandModifier)
    }
    list.typeSelectString = { [weak self] sha in self?.commits[sha]?.historyTitle }
    list.contextMenu = { [weak self] sha in
      guard let openInTab = self?.history?.openInTab else { return [] }
      return [NativeListAction(title: PullRequestCommitHistory.openInTabTitle) { openInTab(sha) }]
    }
    list.makeRow = { _ in CommitHistoryRowView() }
    list.configureRow = { [weak self] view, sha, _ in
      guard let self, let history = self.history, let style = self.style,
        let commit = self.commits[sha], let cell = view as? CommitHistoryRowView
      else { return }
      cell.show(commit, style: style, history: history, now: .now)
    }
  }

  func update(_ next: PullRequestCommitHistory, environment: NativeViewContext) {
    history = next
    commits = Dictionary(next.rows.map { ($0.sha, $0) }, uniquingKeysWith: { first, _ in first })
    let nextStyle = CommitHistoryRowView.Style(environment)
    if style?.rowHeight != nextStyle.rowHeight { list.rowHeight = .fixed(nextStyle.rowHeight) }
    style = nextStyle
    list.apply(rows: next.rows.map(\.sha))
  }
}

typealias MacCommitHistoryCell = CommitHistoryRowView

final class CommitHistoryRowView: PullRequestPressableRow {
  struct Style: Equatable {
    let titleFont: PlatformFont
    let detailFont: PlatformFont
    let surface: PlatformColor
    let border: PlatformColor
    let text: PlatformColor
    let secondary: PlatformColor
    let rightToLeft: Bool
    let borderWidth: CGFloat

    init(_ environment: NativeViewContext) {
      (titleFont, detailFont) = (environment.font(.callout), environment.font(.caption1))
      surface = ThemeColor.surface.resolve(in: environment)
      border = ThemeColor.border.resolve(in: environment)
      text = ThemeColor.primary.resolve(in: environment)
      secondary = ThemeColor.secondary.resolve(in: environment)
      rightToLeft = environment.isRightToLeft
      borderWidth = environment.colorSchemeContrast == .increased ? 1.5 : 0.5
    }

    var rowHeight: CGFloat {
      titleFont.lineHeight + detailFont.lineHeight + Theme.Spacing.tiny + 4 * Theme.Spacing.small
    }
  }

  private var style: Style?
  private var commit: PullRequestCommitRow?
  private var dateText: String?
  private var heading = NSAttributedString(string: "")
  private var details = NSAttributedString(string: "")
  private var open: (@MainActor (String) -> Void)?
  private var openInTab: (@MainActor (String) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    makeTransparentDrawing(redraw: true)
    configureAccessibility(role: .button, isElement: true)
    attachContextMenu { [weak self] in
      guard let self, let openInTab = self.openInTab, let sha = self.commit?.sha else { return [] }
      return [NativeMenuItem(title: PullRequestCommitHistory.openInTabTitle) { openInTab(sha) }]
    }
  }

  func show(
    _ commit: PullRequestCommitRow, style: Style, history: PullRequestCommitHistory, now: Date
  ) {
    let (hadOpen, hadTab) = (open != nil, openInTab != nil)
    (open, openInTab) = (history.open, history.openInTab)
    let nextDate = commit.authoredDate.map { Theme.relativeDate($0, now: now) }
    guard
      self.commit != commit || self.style != style || dateText != nextDate
        || hadOpen != (open != nil) || hadTab != (openInTab != nil)
    else { return }
    (self.commit, self.style, dateText) = (commit, style, nextDate)
    let paragraph = prParagraph(rtl: style.rightToLeft)
    heading = prText(
      commit.historyTitle, font: style.titleFont, color: style.text, paragraph: paragraph)
    let value = NSMutableAttributedString(
      attributedString: prText(
        commit.shortSha, font: .monospaced(size: style.detailFont.pointSize),
        color: style.secondary, paragraph: paragraph))
    for field in [commit.author, nextDate].compactMap({ $0 }) {
      value.append(
        prText("  " + field, font: style.detailFont, color: style.secondary, paragraph: paragraph))
    }
    details = value
    configureAccessibility(
      id: "pr-commit-\(commit.shortSha)", label: commit.historyLabel(now: now), role: .button)
    setToolTip(commit.authoredDate?.formatted(date: .abbreviated, time: .shortened))
    setAccessibilityActive(open != nil)
    let actions: [(name: String, perform: @MainActor @Sendable () -> Bool)] =
      openInTab == nil
      ? []
      : [(PullRequestCommitHistory.openInTabTitle, { @MainActor [weak self] in self?.openTab() ?? false })]
    setAccessibleCustomActions(actions)
    setNeedsRedraw()
  }

  override func draw(_ rect: CGRect) {
    guard let style, let context = currentDrawingContext() else { return }
    let (edge, inset) = (Theme.Spacing.medium, Theme.Spacing.small)
    let axis = style.rightToLeft ? bounds.maxX - edge : bounds.minX + edge
    context.saveGState()
    defer { context.restoreGState() }
    if open == nil { context.setAlpha(0.5) }
    context.setFillColor(style.text.withAlphaComponent(0.13).cgColor)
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
    let (titleHeight, detailHeight) = (style.titleFont.lineHeight, style.detailFont.lineHeight)
    let titleTop = text.midY - (titleHeight + Theme.Spacing.tiny + detailHeight) / 2
    heading.draw(in: CGRect(x: text.minX, y: titleTop, width: text.width, height: titleHeight))
    details.draw(
      in: CGRect(
        x: text.minX, y: titleTop + titleHeight + Theme.Spacing.tiny, width: text.width,
        height: detailHeight))
  }

  private func openTab() -> Bool {
    guard let openInTab, let sha = commit?.sha else { return false }
    openInTab(sha)
    return true
  }

  override func performAccessibilityPress() -> Bool {
    guard let open, let sha = commit?.sha else { return false }
    open(sha)
    return true
  }
}
