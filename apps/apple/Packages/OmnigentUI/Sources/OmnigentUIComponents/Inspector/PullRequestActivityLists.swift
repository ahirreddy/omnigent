import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)

  struct MacPullRequestActivityList: NativeControlConfiguration {
    let feed: PullRequestActivityFeed
    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }
    func refresh(_ view: NSScrollView, context: Context) {
      context.coordinator.update(feed, environment: context.environment)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      let table = MacPRActivityTable()
      private let clip = MacPRActivityClip()
      private var feed: PullRequestActivityFeed?
      private var environment = NativeViewContext()
      private var style: PullRequestActivityStyle?
      private var ids: [String] = []
      private var insetsPending = false
      private var revision = 0
      // Keep recent Markdown layouts across scrolls. The table owns all visible cells.
      private static let recentCommentLimit = 24
      private var recentComments: [String: MacPRCommentCell] = [:]
      private var recentIDs: [String] = []
      lazy var scroll: NSScrollView = {
        let scroll = MacPRActivityScroll()
        scroll.contentView = clip
        scroll.sizeChanged = { [weak self] in self?.scheduleInsets() }
        scroll.automaticallyAdjustsContentInsets = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: Theme.Spacing.small)
        table.usesAutomaticRowHeights = true
        table.rowHeight = 48
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        let column = NSTableColumn(identifier: .init("activity"))
        column.minWidth = 0
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Pull request activity")
        scroll.documentView = table
        return scroll
      }()

      func update(_ next: PullRequestActivityFeed, environment: NativeViewContext) {
        let previous = ids
        let switched = feed?.pullRequestURL != next.pullRequestURL
        let atBottom = switched || table.visibleRect.maxY >= table.bounds.maxY - 2
        revision &+= 1
        if switched {
          clip.opensAtBottom = true
          recentComments.removeAll()
          recentIDs.removeAll()
        }
        self.environment = environment
        style = PullRequestActivityStyle(environment)
        feed = next
        ids = next.rows.map(\.id)
        if previous != ids {
          if previous.isEmpty {
            table.reloadData()
          } else {
            MacTableRowChanges(from: previous, to: ids).apply(to: table)
          }
        }
        table.enumerateAvailableRowViews { row, index in
          if let view = row.view(atColumn: 0) as? NSView { self.show(view, index: index) }
        }
        scheduleInsets()
        if atBottom, switched || previous != ids {
          let origin = table.visibleRect.minY
          DispatchQueue.main.async { [weak self] in
            guard let self, table.numberOfRows > 0,
              feed?.pullRequestURL == next.pullRequestURL,
              switched || abs(table.visibleRect.minY - origin) < 2
                || table.visibleRect.maxY >= table.bounds.maxY - 2
            else { return }
            clip.opensAtBottom = false
            table.scrollRowToVisible(table.numberOfRows - 1)
          }
        }
      }

      private func scheduleInsets() {
        guard !insetsPending else { return }
        insetsPending = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          insetsPending = false
          guard table.numberOfRows > 0, scroll.bounds.height > 0 else { return }
          let padding = Theme.Spacing.medium
          let height = table.rect(ofRow: table.numberOfRows - 1).maxY
          let top = max(padding, scroll.bounds.height - height - padding)
          if abs(scroll.contentInsets.top - top) >= 0.5 || scroll.contentInsets.bottom != padding {
            scroll.contentInsets = NSEdgeInsets(top: top, left: 0, bottom: padding, right: 0)
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { ids.count }
      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

      func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView?
      {
        guard let feed, feed.rows.indices.contains(row) else { return nil }
        let item = feed.rows[row]
        let cell: NSView
        if item.event == nil {
          cell = commentCell(for: item.id)
        } else {
          let identifier = NSUserInterfaceItemIdentifier("activity-event")
          cell = table.makeView(withIdentifier: identifier, owner: nil) ?? MacPREventCell()
          cell.identifier = identifier
        }
        show(cell, index: row)
        return cell
      }

      private func commentCell(for id: String) -> MacPRCommentCell {
        let cell: MacPRCommentCell
        if let cached = recentComments[id], !cached.isDescendant(of: table) {
          cell = cached
        } else {
          cell = MacPRCommentCell()
          cell.comment.heightChanged = { [weak self, weak cell] in
            guard let self, cell?.isDescendant(of: self.table) == true else { return }
            self.scheduleInsets()
          }
        }
        recentComments[id] = cell
        recentIDs.removeAll { $0 == id }
        recentIDs.append(id)
        if recentIDs.count > Self.recentCommentLimit {
          recentComments.removeValue(forKey: recentIDs.removeFirst())
        }
        return cell
      }

      private func show(_ cell: NSView, index: Int) {
        guard let feed, let style, feed.rows.indices.contains(index) else { return }
        let row = feed.rows[index]
        if let cell = cell as? MacPREventCell, let event = row.event {
          cell.face.show(
            .init(event: event), provider: feed.provider, style: style, open: feed.open)
          cell.measure(table.tableColumns.first?.width ?? 0)
        } else if let cell = cell as? MacPRCommentCell {
          guard cell.revision != revision || cell.rowID != row.id else { return }
          cell.revision = revision
          cell.rowID = row.id
          let card = feed.commentCard(for: row)
          let revision = revision
          let render = { [weak self, weak cell] in
            guard let self, let cell, self.revision == revision, cell.rowID == row.id else {
              return
            }
            cell.comment.display(
              (row.id, card), feed: feed, style: style, values: self.environment,
              cellWidth: self.table.tableColumns.first?.width ?? 0)
          }
          // Refresh the Markdown renderer after the current block environment update.
          if cell.comment.readsBlockEnvironment {
            DispatchQueue.main.async { render() }
          } else {
            render()
          }
        }
      }

      func tableViewColumnDidResize(_ notification: Notification) {
        table.enumerateAvailableRowViews { row, _ in
          let width = self.table.tableColumns.first?.width ?? 0
          let cell = row.view(atColumn: 0)
          (cell as? MacPREventCell)?.measure(width)
          (cell as? MacPRCommentCell)?.comment.measure(width)
        }
      }
    }
  }

  private final class MacPRActivityClip: NSClipView {
    var opensAtBottom = false
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
      var bounds = super.constrainBoundsRect(proposedBounds)
      // Anchor while the table estimates its rows, before it prepares the first viewport.
      if opensAtBottom, let table = documentView, bounds.height > 0,
        table.frame.height > bounds.height
      {
        bounds.origin.y = table.frame.maxY - bounds.height
      }
      return bounds
    }
  }

  private final class MacPRActivityScroll: NSScrollView {
    var sizeChanged: (() -> Void)?
    override func setFrameSize(_ newSize: NSSize) {
      let previous = frame.size
      super.setFrameSize(newSize)
      if previous != newSize { sizeChanged?() }
    }
  }

  final class MacPRActivityTable: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let control = responder as? NSView, control is NSButton || control is MessageTextKitView,
        control.isDescendant(of: self)
      {
        return true
      }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }

  final class MacPREventCell: NSTableCellView {
    let face = PullRequestActivityFace(frame: .zero)
    private lazy var rowHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 20)
    override init(frame: NSRect) {
      super.init(frame: frame)
      face.autoresizingMask = [.width, .height]
      addSubview(face)
      rowHeight.isActive = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func measure(_ width: CGFloat) {
      let inset = Theme.Spacing.medium + Theme.Spacing.small
      let measured = face.layout(for: max(1, width - 2 * inset))?.size.height ?? 18
      let height = measured + 2 * Theme.Spacing.extraSmall
      if rowHeight.constant != height { rowHeight.constant = height }
      needsLayout = true
    }
    override func layout() {
      super.layout()
      face.frame = bounds.insetBy(
        dx: Theme.Spacing.medium + Theme.Spacing.small, dy: Theme.Spacing.extraSmall)
    }
  }

  final class MacPRCommentCell: NSTableCellView {
    var rowID: String?
    var revision: Int?
    lazy var comment = PullRequestCommentView(in: self)
  }
#endif

// MARK: - MobilePullRequestActivityList

#if os(iOS)

  struct MobilePullRequestActivityList: NativeControlConfiguration {
    let feed: PullRequestActivityFeed
    typealias Coordinator = Void
    typealias Control = MobilePRActivityController
    func makeControl(context: Context) -> MobilePRActivityController {
      MobilePRActivityController(style: .plain)
    }
    func refresh(_ controller: MobilePRActivityController, context: Context) {
      controller.update(feed, environment: context.environment)
    }
  }

  final class MobilePRActivityController: UITableViewController {
    private var feed: PullRequestActivityFeed?
    private var environment = NativeViewContext()
    private var style: PullRequestActivityStyle?
    private var ids: [String] = []
    private var follow = false
    private var anchor: (id: String, offset: CGFloat)?

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.rowHeight = UITableView.automaticDimension
      tableView.selfSizingInvalidation = .enabledIncludingConstraints
      tableView.estimatedRowHeight = 54
      tableView.accessibilityLabel = "Pull request activity"
      tableView.register(MobilePREventCell.self, forCellReuseIdentifier: "event")
      tableView.register(MobilePRCommentCell.self, forCellReuseIdentifier: "comment")
    }

    func update(_ next: PullRequestActivityFeed, environment: NativeViewContext) {
      loadViewIfNeeded()
      let switched = feed?.pullRequestURL != next.pullRequestURL
      let atBottom =
        switched
        || tableView.contentOffset.y + tableView.bounds.height >= tableView.contentSize.height - 2
      feed = next
      self.environment = environment
      style = .init(environment)
      let nextIDs = next.rows.map(\.id)
      if switched || ids != nextIDs {
        anchor = atBottom ? nil : visibleAnchor()
        ids = nextIDs
        follow = atBottom
        tableView.reloadData()
        view.setNeedsLayout()
      } else {
        for cell in tableView.visibleCells {
          if let path = tableView.indexPath(for: cell) { show(cell, index: path.row) }
        }
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      guard tableView.bounds.height > 0, !ids.isEmpty else { return }
      let top = max(
        0,
        tableView.bounds.height - tableView.safeAreaInsets.top
          - tableView.safeAreaInsets.bottom - tableView.contentSize.height)
      if abs(tableView.contentInset.top - top) >= 0.5 { tableView.contentInset.top = top }
      if follow {
        follow = false
        tableView.scrollToRow(
          at: IndexPath(row: ids.count - 1, section: 0), at: .bottom, animated: false)
      } else if let anchor {
        self.anchor = nil
        if let index = ids.firstIndex(of: anchor.id) {
          let path = IndexPath(row: index, section: 0)
          tableView.scrollToRow(at: path, at: .top, animated: false)
          tableView.contentOffset.y = tableView.rectForRow(at: path).minY + anchor.offset
        }
      }
    }

    private func visibleAnchor() -> (String, CGFloat)? {
      guard let path = tableView.indexPathsForVisibleRows?.min(), ids.indices.contains(path.row)
      else { return nil }
      return (ids[path.row], tableView.contentOffset.y - tableView.rectForRow(at: path).minY)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      ids.count
    }
    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let row = feed?.rows[path.row]
      let cell = tableView.dequeueReusableCell(
        withIdentifier: row?.event == nil ? "comment" : "event", for: path)
      cell.selectionStyle = .none
      cell.backgroundColor = .clear
      show(cell, index: path.row)
      return cell
    }

    private func show(_ cell: UITableViewCell, index: Int) {
      guard let feed, let style, feed.rows.indices.contains(index) else { return }
      let row = feed.rows[index]
      if let cell = cell as? MobilePREventCell, let event = row.event {
        cell.face.show(.init(event: event), provider: feed.provider, style: style, open: feed.open)
        cell.measure(tableView.bounds.width)
      } else if let cell = cell as? MobilePRCommentCell {
        cell.comment.show(
          row, feed: feed, style: style, values: environment, cellWidth: tableView.bounds.width)
      }
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath)
      -> IndexPath?
    { nil }
  }

  final class MobilePRCommentCell: UITableViewCell {
    lazy var comment = PullRequestCommentView(in: contentView)

    override func layoutSubviews() {
      if bounds.width > 0 { comment.measure(bounds.width) }
      super.layoutSubviews()
    }
  }

  final class MobilePREventCell: UITableViewCell {
    let face = PullRequestActivityFace(frame: .zero)
    private lazy var faceHeight = face.heightAnchor.constraint(equalToConstant: 20)
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      face.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(face)
      NSLayoutConstraint.activate([
        face.leadingAnchor.constraint(
          equalTo: contentView.leadingAnchor, constant: Theme.Spacing.medium + Theme.Spacing.small),
        face.trailingAnchor.constraint(
          equalTo: contentView.trailingAnchor, constant: -Theme.Spacing.medium - Theme.Spacing.small
        ),
        face.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.small),
        face.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.small), faceHeight,
      ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func measure(_ width: CGFloat) {
      let measured =
        face.layout(for: max(1, width - 2 * (Theme.Spacing.medium + Theme.Spacing.small)))?.size
        .height ?? 18
      if faceHeight.constant != measured { faceHeight.constant = measured }
    }
    override func layoutSubviews() {
      if bounds.width > 0 { measure(bounds.width) }
      super.layoutSubviews()
    }
  }
#endif
