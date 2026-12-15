import OmnigentPlatform

#if os(iOS)
  import UIKit

  struct MobilePullRequestSummaryList: NativeControlConfiguration {
    let summary: PullRequestSummaryView

    typealias Coordinator = Void
    typealias Control = MobilePullRequestSummaryController

    func makeControl(context: Context) -> MobilePullRequestSummaryController {
      MobilePullRequestSummaryController(style: .plain)
    }

    func refresh(_ controller: MobilePullRequestSummaryController, context: Context) {
      controller.update(summary, environment: context.environment)
    }
  }

  /// Keep each editable section alive when the table recycles a cell during CI updates.
  private final class SummarySections {
    var summary: PullRequestSummaryView
    var environment: NativeViewContext
    let people = RequestPeopleContent(frame: .zero)
    let details = RequestSummaryFooter(frame: .zero)
    private let padding = ContentInsets(
      horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small)
    lazy var editRow = NativeStack(
      spacing: Theme.Spacing.large, insets: padding, views: [people, contentDivider()])
    lazy var detailRow = NativeStack(insets: padding, views: [details])

    init(_ summary: PullRequestSummaryView, environment: NativeViewContext) {
      self.summary = summary
      self.environment = environment
    }

    func refresh() {
      if summary.editsPeople { people.show(summary, in: environment) }
      details.show(summary, in: environment)
    }
  }

  final class MobilePullRequestSummaryController: UITableViewController {
    private var rows: [PullRequestCheckRow] = []
    private var sections: SummarySections?
    private var prURL: String?
    private var groups: [PullRequestCheckGroup] = []
    private var expanded: Set<PullRequestCheckGroup.Bucket> = []
    private enum Intro { case editable, people, checks }
    private var intro: [Intro] = []
    private var palette: [PullRequestCheckGroup.Bucket: UIColor] = [:]
    private var heights: [PullRequestCheckRow: (width: CGFloat, height: CGFloat)] = [:]
    private var font = UIFont.preferredFont(forTextStyle: .body)
    private var open: (@MainActor (URL) -> Void)?
    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      switch section {
      case 0: intro.count
      case 1: rows.count
      default: 1
      }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      if let check = check(at: path) {
        let cell = tableView.dequeueReusableCell(withIdentifier: "check", for: path)
        if let cell = cell as? MobilePullRequestCheckCell {
          show(cell, check: check)
          cell.press = { [weak self, weak cell] in
            guard let self, let cell, let path = self.tableView.indexPath(for: cell) else {
              return false
            }
            return self.activate(at: path)
          }
        }
        return cell
      }
      if path.section == 0, intro[path.row] != .editable {
        let cell = tableView.dequeueReusableCell(withIdentifier: "native-intro", for: path)
        if let cell = cell as? MobilePullRequestIntroCell { show(cell, part: intro[path.row]) }
        return cell
      }
      let editingPeople = path.section == 0
      let cell = tableView.dequeueReusableCell(
        withIdentifier: editingPeople ? "edit-people" : "details", for: path)
      if let cell = cell as? MobileInspectorContentCell, let sections {
        cell.show(editingPeople ? sections.editRow : sections.detailRow)
      }
      return cell
    }

    private func show(_ cell: MobilePullRequestIntroCell, part: Intro) {
      guard let sections else { return }
      let summary = sections.summary
      cell.show(
        part == .checks ? .checks(note: summary.state.checksNote) : summary.readOnlyPeople,
        in: sections.environment, width: tableView.bounds.width)
    }

    private func check(at path: IndexPath) -> PullRequestCheckRow? {
      path.section == 1 && rows.indices.contains(path.row) ? rows[path.row] : nil
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobilePullRequestCheckCell.self, forCellReuseIdentifier: "check")
      tableView.register(MobilePullRequestIntroCell.self, forCellReuseIdentifier: "native-intro")
      tableView.selfSizingInvalidation = .enabledIncludingConstraints
      for name in ["edit-people", "details"] {
        tableView.register(MobileInspectorContentCell.self, forCellReuseIdentifier: name)
      }
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 36
      tableView.selectionFollowsFocus = true
      tableView.accessibilityLabel = "Pull request summary"
    }

    func update(_ summary: PullRequestSummaryView, environment: NativeViewContext) {
      loadViewIfNeeded()
      if let sections {
        sections.summary = summary
        sections.environment = environment
      } else {
        sections = SummarySections(summary, environment: environment)
      }
      sections?.refresh()
      open = summary.open
      let nextFont = UIFont.preferredFont(
        forTextStyle: .body, compatibleWith: tableView.traitCollection)
      let resized = font != nextFont
      if resized {
        font = nextFont
        heights.removeAll(keepingCapacity: true)
      }
      let switched = prURL != summary.state.url
      var parts: [Intro] = []
      if summary.showsPeople { parts.append(summary.editsPeople ? .editable : .people) }
      if summary.showsChecks { parts.append(.checks) }
      let changed = switched || groups != summary.state.checks || parts != intro
      let colors = summary.state.checks.reduce(into: [PullRequestCheckGroup.Bucket: UIColor]()) {
        $0[$1.bucket] = PullRequestChecksSection.color($1.bucket).resolve(in: environment)
      }
      let recolor = colors != palette
      palette = colors
      if changed {
        let selected = switched ? nil : selectedCheck
        let reveal =
          tableView.indexPathForSelectedRow.map {
            tableView.indexPathsForVisibleRows?.contains($0) == true
          } ?? false
        heights.removeAll(keepingCapacity: true)
        if switched { expanded.removeAll() }
        prURL = summary.state.url
        groups = summary.state.checks
        display(selected: selected, introduction: parts, reset: switched, reveal: reveal)
      }
      if resized && !changed {
        tableView.performBatchUpdates(nil)
      }
      if changed || recolor || resized { refreshVisibleChecks() }
      for case let cell as MobilePullRequestIntroCell in tableView.visibleCells {
        guard let path = tableView.indexPath(for: cell), intro.indices.contains(path.row) else {
          continue
        }
        show(cell, part: intro[path.row])
      }
    }

    private var selectedCheck: PullRequestCheckRow? {
      tableView.indexPathForSelectedRow.flatMap(check)
    }

    private func display(
      selected: PullRequestCheckRow?, introduction: [Intro], reset: Bool = false,
      reveal: Bool = false
    ) {
      let next = PullRequestCheckRow.visible(in: groups, expanded: expanded)
      if reset {
        rows = next
        intro = introduction
        tableView.reloadData()
      } else if next != rows || introduction != intro {
        var removed: [IndexPath] = []
        var inserted: [IndexPath] = []
        func record<Item>(_ changes: CollectionDifference<Item>, section: Int) {
          for change in changes {
            switch change {
            case .remove(let index, _, _): removed.append(IndexPath(row: index, section: section))
            case .insert(let index, _, _): inserted.append(IndexPath(row: index, section: section))
            }
          }
        }
        record(introduction.difference(from: intro), section: 0)
        record(next.difference(from: rows), section: 1)
        UIView.performWithoutAnimation {
          tableView.performBatchUpdates {
            rows = next
            intro = introduction
            tableView.deleteRows(at: removed, with: .none)
            tableView.insertRows(at: inserted, with: .none)
          }
        }
      }
      if let restored = selected?.restored(in: groups, expanded: expanded),
        let index = rows.firstIndex(of: restored)
      {
        let path = IndexPath(row: index, section: 1)
        tableView.selectRow(at: path, animated: false, scrollPosition: .none)
        if reveal { tableView.scrollToRow(at: path, at: .none, animated: false) }
      }
    }

    private func refreshVisibleChecks() {
      for case let cell as MobilePullRequestCheckCell in tableView.visibleCells {
        if let path = tableView.indexPath(for: cell), let check = check(at: path) {
          show(cell, check: check)
        }
      }
    }

    private func show(_ cell: MobilePullRequestCheckCell, check: PullRequestCheckRow) {
      guard let group = groups.first(where: { $0.bucket == check.bucket }) else { return }
      cell.show(
        check, group: group, expanded: expanded.contains(group.bucket),
        color: palette[group.bucket], font: font)
    }

    override func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat {
      guard let row = check(at: path) else { return UITableView.automaticDimension }
      let width = tableView.bounds.width
      if let measure = heights[row], measure.width == width { return measure.height }
      guard let group = groups.first(where: { $0.bucket == row.bucket }) else {
        return tableView.estimatedRowHeight
      }
      let title = row.job?.name ?? "\(group.count) \(group.bucket.rawValue)"
      let height = MobilePullRequestCheckCell.height(
        title, isGroup: row.job == nil, width: width, font: font)
      heights[row] = (width, height)
      return height
    }

    override func tableView(_ tableView: UITableView, estimatedHeightForRowAt path: IndexPath)
      -> CGFloat
    {
      guard let row = check(at: path) else { return tableView.estimatedRowHeight }
      if let measure = heights[row] { return measure.height }
      return self.tableView(tableView, heightForRowAt: path)
    }

    private func canActivate(_ path: IndexPath) -> Bool {
      guard let check = check(at: path) else { return false }
      if let run = check.job { return run.url != nil }
      return groups.first { $0.bucket == check.bucket }?.runs.isEmpty == false
    }

    @discardableResult private func activate(at path: IndexPath) -> Bool {
      guard canActivate(path), let check = check(at: path) else { return false }
      tableView.selectRow(at: path, animated: false, scrollPosition: .none)
      if let url = check.job?.url {
        open?(url)
      } else {
        if !expanded.insert(check.bucket).inserted { expanded.remove(check.bucket) }
        display(selected: check, introduction: intro)
        refreshVisibleChecks()
      }
      return true
    }

    override func tableView(
      _ tableView: UITableView, canPerformPrimaryActionForRowAt path: IndexPath
    ) -> Bool {
      canActivate(path)
    }
    override func tableView(_ tableView: UITableView, performPrimaryActionForRowAt path: IndexPath)
    {
      activate(at: path)
    }
    override func tableView(_ tableView: UITableView, shouldHighlightRowAt path: IndexPath) -> Bool
    {
      canActivate(path)
    }
    override func tableView(_ tableView: UITableView, canFocusRowAt path: IndexPath) -> Bool {
      canActivate(path)
    }
    override func indexPathForPreferredFocusedView(in tableView: UITableView) -> IndexPath? {
      tableView.indexPathForSelectedRow
    }
  }
#endif
