#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobilePullRequestSummaryList: UIViewControllerRepresentable {
    let summary: PullRequestSummaryView

    func makeUIViewController(context: Context) -> MobilePullRequestSummaryController {
      MobilePullRequestSummaryController(style: .plain)
    }

    func updateUIViewController(_ controller: MobilePullRequestSummaryController, context: Context)
    {
      controller.update(summary, environment: context.environment)
    }
  }

  /// Rich controls keep their SwiftUI state while the table inserts or removes individual CI rows.
  @Observable
  private final class SummarySections {
    var summary: PullRequestSummaryView
    var environment: EnvironmentValues

    init(_ summary: PullRequestSummaryView, environment: EnvironmentValues) {
      self.summary = summary
      self.environment = environment
    }
  }

  private struct SummarySectionContent: View {
    let data: SummarySections
    let introduction: Bool

    var body: some View {
      VStack(alignment: .leading, spacing: Theme.Spacing.large) {
        if introduction {
          data.summary.peopleSection
          if data.summary.showsChecks {
            PullRequestChecksHeading(note: data.summary.state.checksNote)
          }
        } else {
          data.summary.mergeAndDescription
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .environment(\.self, data.environment)
    }
  }

  final class MobilePullRequestSummaryController: UITableViewController {
    private var rows: [PullRequestCheckRow] = []
    private var sections: SummarySections?
    private var prURL: String?
    private var groups: [PullRequestCheckGroup] = []
    private var expanded: Set<PullRequestCheckGroup.Bucket> = []
    private var showsIntro = false
    private var palette: [PullRequestCheckGroup.Bucket: UIColor] = [:]
    private var heights: [PullRequestCheckRow: (width: CGFloat, height: CGFloat)] = [:]
    private var font = UIFont.preferredFont(forTextStyle: .body)
    private var open: (@MainActor (URL) -> Void)?
    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      switch section {
      case 0: showsIntro ? 1 : 0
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
      let intro = path.section == 0
      let cell = tableView.dequeueReusableCell(
        withIdentifier: intro ? "introduction" : "details", for: path)
      if cell.contentConfiguration == nil, let sections {
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        cell.contentConfiguration = UIHostingConfiguration {
          SummarySectionContent(data: sections, introduction: intro)
        }
        .margins(.horizontal, Theme.Spacing.medium)
        .margins(.vertical, Theme.Spacing.small)
      }
      return cell
    }

    private func check(at path: IndexPath) -> PullRequestCheckRow? {
      path.section == 1 && rows.indices.contains(path.row) ? rows[path.row] : nil
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobilePullRequestCheckCell.self, forCellReuseIdentifier: "check")
      for name in ["introduction", "details"] {
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: name)
      }
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 36
      tableView.selectionFollowsFocus = true
      tableView.accessibilityLabel = "Pull request summary"
    }

    func update(_ summary: PullRequestSummaryView, environment: EnvironmentValues) {
      loadViewIfNeeded()
      if let sections {
        sections.summary = summary
        sections.environment = environment
      } else {
        sections = SummarySections(summary, environment: environment)
      }
      open = summary.open
      let nextFont = UIFont.preferredFont(
        forTextStyle: .body, compatibleWith: tableView.traitCollection)
      let resized = font != nextFont
      if resized {
        font = nextFont
        heights.removeAll(keepingCapacity: true)
      }
      let switched = prURL != summary.state.url
      let intro = summary.state.showsReviewers || summary.state.showsLabels || summary.showsChecks
      let changed = switched || groups != summary.state.checks || intro != showsIntro
      let colors = summary.state.checks.reduce(into: [PullRequestCheckGroup.Bucket: UIColor]()) {
        $0[$1.bucket] = UIColor(PullRequestChecksSection.color($1.bucket).resolve(in: environment))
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
        display(selected: selected, introduction: intro, reset: switched, reveal: reveal)
      }
      if resized && !changed {
        tableView.performBatchUpdates(nil)
      }
      if changed || recolor || resized { refreshVisibleChecks() }
    }

    private var selectedCheck: PullRequestCheckRow? {
      tableView.indexPathForSelectedRow.flatMap(check)
    }

    private func display(
      selected: PullRequestCheckRow?, introduction: Bool, reset: Bool = false, reveal: Bool = false
    ) {
      let next = PullRequestCheckRow.visible(in: groups, expanded: expanded)
      if reset {
        rows = next
        showsIntro = introduction
        tableView.reloadData()
      } else if next != rows || introduction != showsIntro {
        var removed: [IndexPath] = []
        var inserted: [IndexPath] = []
        for change in next.difference(from: rows) {
          switch change {
          case .remove(let index, _, _): removed.append(IndexPath(row: index, section: 1))
          case .insert(let index, _, _): inserted.append(IndexPath(row: index, section: 1))
          }
        }
        if showsIntro != introduction {
          let introPath = IndexPath(row: 0, section: 0)
          if introduction { inserted.append(introPath) } else { removed.append(introPath) }
        }
        UIView.performWithoutAnimation {
          tableView.performBatchUpdates {
            rows = next
            showsIntro = introduction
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
        display(selected: check, introduction: showsIntro)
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
