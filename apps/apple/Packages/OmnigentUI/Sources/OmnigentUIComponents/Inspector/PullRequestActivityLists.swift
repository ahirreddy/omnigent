import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Cross-platform pull request activity timeline (events, comments, and status notes).
struct PullRequestActivityList: NativeControlConfiguration {
  let feed: PullRequestActivityFeed

  typealias Coordinator = Void
  typealias Control = PullRequestActivityListView

  func makeControl(context: Context) -> PullRequestActivityListView {
    PullRequestActivityListView(frame: .zero)
  }

  func refresh(_ view: PullRequestActivityListView, context: Context) {
    view.update(feed, environment: context.environment)
  }
}

final class PullRequestActivityListView: NativeLayoutView {
  let list: NativeListView<Int, String>
  private var feed: PullRequestActivityFeed?
  private var rowsByID: [String: PullRequestActivityFeed.Row] = [:]
  private var ids: [String] = []
  private var environment = NativeViewContext()
  private var style: PullRequestActivityStyle?
  private var revision = 0
  private var insetsPending = false
  private var lastViewportSize: CGSize = .zero

  override init(frame: CGRect) {
    list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 54))
    super.init(frame: frame)
    list.showsSeparators = false
    list.selectionMode = .none
    list.highlightStyle = .none
    list.preserveScrollAnchor = true
    list.allowsInnerControlFocus = true
    list.intercellSpacing = CGSize(width: 0, height: Theme.Spacing.small)
    list.tableView.configureAccessibility(label: "Pull request activity")
    list.reuseID = { [weak self] id in
      self?.rowsByID[id]?.event == nil ? "comment" : "event"
    }
    list.makeRow = { [weak self] key in
      if key == "event" { return PullRequestEventRowView(frame: .zero) }
      let row = PullRequestCommentRowView(frame: .zero)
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
    let previous = ids
    let switched = feed?.pullRequestURL != next.pullRequestURL
    let atBottom = switched || isScrolledToBottom
    revision &+= 1
    self.environment = environment
    style = PullRequestActivityStyle(environment)
    feed = next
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

  private var isScrolledToBottom: Bool {
    #if os(macOS)
      list.tableView.visibleRect.maxY >= list.tableView.bounds.maxY - 2
    #else
      list.tableView.contentOffset.y + list.tableView.bounds.height
        >= list.tableView.contentSize.height - 2
    #endif
  }

  private var currentScrollOffsetY: CGFloat {
    #if os(macOS)
      list.tableView.visibleRect.minY
    #else
      list.tableView.contentOffset.y
    #endif
  }

  private func scheduleInsets() {
    guard !insetsPending else { return }
    insetsPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.insetsPending = false
      guard !self.ids.isEmpty else { return }
      #if os(macOS)
        guard let scroll = self.list.scrollView, scroll.bounds.height > 0,
          self.list.tableView.numberOfRows > 0
        else { return }
        let padding = Theme.Spacing.medium
        let height = self.list.tableView.rect(ofRow: self.list.tableView.numberOfRows - 1).maxY
        let top = max(padding, scroll.bounds.height - height - padding)
        if abs(self.list.contentInsets.top - top) >= 0.5
          || self.list.contentInsets.bottom != padding
        {
          self.list.contentInsets = ContentInsets(top: top, bottom: padding)
        }
      #else
        let table = self.list.tableView
        guard table.bounds.height > 0 else { return }
        let top = max(
          0,
          table.bounds.height - table.safeAreaInsets.top - table.safeAreaInsets.bottom
            - table.contentSize.height)
        if abs(table.contentInset.top - top) >= 0.5 { table.contentInset.top = top }
      #endif
    }
  }

  private func configure(_ cell: NativeView, id: String, width: CGFloat) {
    guard let feed, let style, let row = rowsByID[id] else { return }
    if let cell = cell as? PullRequestEventRowView, let event = row.event {
      cell.face.show(.init(event: event), provider: feed.provider, style: style, open: feed.open)
      cell.measure(width)
    } else if let cell = cell as? PullRequestCommentRowView {
      guard cell.revision != revision || cell.rowID != row.id else { return }
      cell.revision = revision
      cell.rowID = row.id
      let card = feed.commentCard(for: row)
      let expectedRevision = revision
      let render = { [weak self, weak cell] in
        guard let self, let cell, self.revision == expectedRevision, cell.rowID == row.id else {
          return
        }
        cell.comment.display(
          (row.id, card), feed: feed, style: style, values: self.environment,
          cellWidth: self.currentRowWidth)
      }
      #if os(macOS)
        // Refresh the Markdown renderer after the current block environment update.
        if cell.comment.readsBlockEnvironment {
          DispatchQueue.main.async { render() }
        } else {
          render()
        }
      #else
        render()
      #endif
    }
  }

  private var currentRowWidth: CGFloat {
    #if os(macOS)
      list.tableView.tableColumns.first?.width ?? list.bounds.width
    #else
      list.tableView.bounds.width
    #endif
  }
}

private final class PullRequestEventRowView: NativeLayoutView {
  let face = PullRequestActivityFace(frame: .zero)
  private static let horizontalInset = Theme.Spacing.medium + Theme.Spacing.small
  #if os(macOS)
    private static let verticalInset = Theme.Spacing.extraSmall
    private lazy var rowHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 20)
  #else
    private static let verticalInset = Theme.Spacing.small
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(face)
    #if os(macOS)
      rowHeight.isActive = true
    #endif
  }

  func measure(_ width: CGFloat) {
    let measured = face.layout(for: max(1, width - 2 * Self.horizontalInset))?.size.height ?? 18
    let height = measured + 2 * Self.verticalInset
    #if os(macOS)
      if rowHeight.constant != height { rowHeight.constant = height }
    #endif
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let measured = face.layout(for: max(1, width - 2 * Self.horizontalInset))?.size.height ?? 18
    return CGSize(width: width, height: ceil(measured + 2 * Self.verticalInset))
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

  override func arrange(in rect: CGRect) {
    if rect.width > 0 { comment.measure(rect.width) }
  }
}
