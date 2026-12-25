import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class PullRequestActivityListView: NativeLayoutView {
  let list = NativeListView<Int, String>(style: .plain, rowHeight: .automatic(estimated: 54))
  private var feed: PullRequestActivityFeed?
  private var rowsByID: [String: PullRequestActivityFeed.Row] = [:]
  private var ids: [String] = []
  private var environment = NativeViewContext()
  private var style: PullRequestActivityStyle?
  private var revision = 0
  private var insetsPending = false
  private var lastViewportSize: CGSize = .zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    (list.showsSeparators, list.selectionMode, list.highlightStyle) = (false, .none, .none)
    (list.preserveScrollAnchor, list.allowsInnerControlFocus) = (true, true)
    list.intercellSpacing = CGSize(width: 0, height: Theme.Spacing.small)
    list.tableView.configureAccessibility(label: "Pull request activity")
    list.reuseID = { [weak self] id in self?.rowsByID[id]?.event == nil ? "comment" : "event" }
    list.makeRow = { [weak self] key in
      if key == "event" { return PullRequestEventRowView() }
      let row = PullRequestCommentRowView()
      row.comment.heightChanged = { [weak self, weak row] in
        guard let self, let row, row.isDescendant(of: self.list.tableView) else { return }
        self.scheduleInsets()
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

  func update(_ next: PullRequestActivityFeed, environment: NativeViewContext) {
    let (previous, switched) = (ids, feed?.pullRequestURL != next.pullRequestURL)
    let atBottom = switched || isScrolledToBottom
    revision &+= 1
    (self.environment, style, feed) = (environment, PullRequestActivityStyle(environment), next)
    ids = next.rows.map(\.id)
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
          (row.id, card), feed: feed, style: style, values: self.environment,
          cellWidth: self.currentRowWidth)
      }
      if cell.comment.readsBlockEnvironment {
        DispatchQueue.main.async { render() }
      } else {
        render()
      }
    }
  }
}

#if os(macOS)
  extension PullRequestActivityListView {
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
      let padding = Theme.Spacing.medium
      let height = list.tableView.rect(ofRow: list.tableView.numberOfRows - 1).maxY
      let top = max(padding, scroll.bounds.height - height - padding)
      if abs(list.contentInsets.top - top) >= 0.5 || list.contentInsets.bottom != padding {
        list.contentInsets = ContentInsets(top: top, bottom: padding)
      }
    }
  }
#else
  extension PullRequestActivityListView {
    private var isScrolledToBottom: Bool {
      list.tableView.contentOffset.y + list.tableView.bounds.height
        >= list.tableView.contentSize.height - 2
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
  }
#endif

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
