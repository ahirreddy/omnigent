import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The sort menu's orders, as the table's sortable columns.
enum UsageSessionSort: String, CaseIterable, Identifiable {
  case recent
  case cost
  case title

  var id: Self { self }

  var title: String {
    switch self {
    case .recent: "Last active"
    case .cost: "Cost"
    case .title: "Session"
    }
  }

  /// The table order: newest, costliest, or A to Z first.
  var order: [KeyPathComparator<UsageSessionRow>] {
    switch self {
    case .recent: [KeyPathComparator(\UsageSessionRow.updatedAt, order: .reverse)]
    case .cost: [KeyPathComparator(\UsageSessionRow.costUSD, order: .reverse)]
    case .title: [KeyPathComparator(\UsageSessionRow.title)]
    }
  }

  /// The choice a table order starts with; another column reads as Last active.
  init(_ order: [KeyPathComparator<UsageSessionRow>]) {
    guard let first = order.first else {
      self = .recent
      return
    }
    // The same column in either direction (the wide table can flip it).
    self =
      Self.allCases.first { sort in
        sort.order.contains { column in
          var flipped = column
          flipped.order = first.order
          return flipped == first
        }
      } ?? .recent
  }
}

/// An adaptive session list. Compact rows show the model, harness and date under the title.
struct UsageSessionList {
  let sessions: [UsageSessionRow]
  let sortOrder: NativeValue<[KeyPathComparator<UsageSessionRow>]>
  let openSession: (@MainActor (String) -> Void)?
  var compact = true

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = UsageSessionContent(frame: .zero)
    view.show(self, in: context)
    return view
  }

  func picker(in context: NativeViewContext) -> NativeView {
    context.formChoice(
      "Sort by",
      selection: NativeValue(
        get: { UsageSessionSort(sortOrder.value) },
        set: { order in
          if order.order != sortOrder.value { sortOrder.value = order.order }
        }), options: UsageSessionSort.allCases.map { ($0, $0.title) },
      identifier: "usage-sessions-sort")
  }

  func row(_ session: UsageSessionRow, in context: NativeViewContext) -> NativeView {
    let title = contentLabel(
      session.title, font: context.font(.body), color: context.controlAccent, lines: 2)
    let relative = session.updatedAt.formatted(
      .relative(presentation: .named).locale(context.locale))
    let info = "\(session.model) · \(session.harness) · \(relative)"
    let detail = contentLabel(info, font: context.font(.caption1), color: .secondaryText, lines: 1)
    let label = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium),
      alignment: .center)
    label.append(NativeStack(spacing: Theme.Spacing.tiny, views: [title, detail]), share: 1)
    label.append(
      contentLabel(
        session.costText,
        font: .monospacedDigitSystemFont(ofSize: context.font(.body).pointSize, weight: .regular)))
    let button = PressableContent(
      label, label: "\(session.title), \(info), \(session.costText)",
      in: context
    ) { openSession?(session.id) }
    button.button.isEnabled = context.isEnabled && openSession != nil
    button.button.identify("usage-session-\(session.id)")
    return button
  }
}

private final class UsageTableSlot: NativeSlot {
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      if let table = content as? BoundControl<MacUsageSessionsTable> {
        let height = max(240, min(680, CGFloat(table.configuration.sessions.count) * 28 + 40))
        return CGSize(width: limit.width ?? 640, height: height)
      }
    #endif
    return super.preferredSize(in: limit)
  }
}

final class UsageSessionContent: NativeSlot {
  private let sort = NativeSlot()
  private let table = UsageTableSlot(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(spacing: Theme.Spacing.small, views: [sort, table])
    identify("usage-sessions")
  }

  func show(_ input: UsageSessionList, in context: NativeViewContext) {
    #if os(macOS)
      sort.isHidden = !input.compact
      if input.compact {
        sort.content = input.picker(in: context)
        let rows = NativeStack()
        rows.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
        for (index, session) in input.sessions.enumerated() {
          if index > 0 { rows.append(contentDivider()) }
          rows.append(input.row(session, in: context))
        }
        table.content = rows
      } else {
        sort.content = nil
        let model = MacUsageSessionsTable(
          sessions: input.sessions, order: input.sortOrder, open: input.openSession)
        table.mount(model, in: context)
      }
    #else
      sort.content = input.compact ? input.picker(in: context) : input.columnHeadings(in: context)
      table.mount(MobileUsageSessions(model: input), in: context)
    #endif
    invalidateMeasurement()
  }
}

#if os(iOS)
  extension UsageSessionList {
    private enum Column: String, CaseIterable {
      case title = "Session"
      case model = "Model"
      case harness = "Harness"
      case last = "Last active"
      case cost = "Cost"

      var comparator: KeyPathComparator<UsageSessionRow> {
        switch self {
        case .title: KeyPathComparator(\UsageSessionRow.title)
        case .model: KeyPathComparator(\UsageSessionRow.model)
        case .harness: KeyPathComparator(\UsageSessionRow.harness)
        case .last: KeyPathComparator(\UsageSessionRow.updatedAt)
        case .cost: KeyPathComparator(\UsageSessionRow.costUSD)
        }
      }

      var share: CGFloat { self == .title ? 2 : 1 }
    }

    fileprivate func columnHeadings(in context: NativeViewContext) -> NativeView {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      for column in Column.allCases {
        var current = column.comparator
        current.order = sortOrder.value.first?.order ?? .forward
        let active = sortOrder.value.first == current
        let symbol = active ? (current.order == .forward ? "chevron.up" : "chevron.down") : nil
        let title = ContentAction(column.rawValue, symbol: symbol, in: context) {
          var next = column.comparator
          if active && current.order == .forward { next.order = .reverse }
          sortOrder.value = [next]
        }
        row.append(title, share: column.share)
      }
      return row
    }

    fileprivate func tableRow(_ session: UsageSessionRow, in context: NativeViewContext)
      -> NativeView
    {
      if compact { return row(session, in: context) }
      let row = NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(horizontal: 0, vertical: Theme.Spacing.small), alignment: .center)
      for column in Column.allCases {
        let label: NativeView
        switch column {
        case .title:
          let action = ContentAction(session.title, in: context) { openSession?(session.id) }
          action.isEnabled = context.isEnabled && openSession != nil
          label = action
        case .model: label = contentLabel(session.model, font: context.font(.body), lines: 1)
        case .harness: label = contentLabel(session.harness, font: context.font(.body), lines: 1)
        case .last:
          let date = session.updatedAt.formatted(
            .relative(presentation: .named).locale(context.locale))
          label = contentLabel(date, font: context.font(.body))
        case .cost:
          label = contentLabel(
            session.costText,
            font: .monospacedDigitSystemFont(
              ofSize: context.font(.body).pointSize, weight: .regular))
        }
        row.append(label, share: column.share)
      }
      return row
    }
  }

  private struct MobileUsageSessions: NativeControlConfiguration {
    let model: UsageSessionList
    typealias Coordinator = Void
    typealias Control = Controller

    func makeControl(context: Context) -> Controller { Controller(style: .plain) }
    func refresh(_ control: Controller, context: Context) {
      control.update(model, in: context.environment)
    }

    func measure(_ limit: ControlSizeLimit, control: Controller, context: Context) -> CGSize? {
      let height = CGFloat(model.sessions.count) * (model.compact ? 72 : 56)
      return CGSize(width: limit.width ?? 640, height: max(140, min(650, height)))
    }

    final class Controller: UITableViewController {
      private var input: UsageSessionList?
      private var context = NativeViewContext()
      override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(MobileInspectorContentCell.self, forCellReuseIdentifier: "session")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 68
        tableView.backgroundColor = .clear
        tableView.accessibilityLabel = "Sessions"
      }

      func update(_ input: UsageSessionList, in context: NativeViewContext) {
        let changed = self.input?.sessions != input.sessions || self.input?.compact != input.compact
        self.input = input
        self.context = context
        if changed {
          tableView.reloadData()
        } else {
          for case let cell as MobileInspectorContentCell in tableView.visibleCells {
            guard let row = tableView.indexPath(for: cell)?.row else { continue }
            cell.show(input.tableRow(input.sessions[row], in: context))
          }
        }
      }

      override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        input?.sessions.count ?? 0
      }

      override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
        -> UITableViewCell
      {
        let cell = tableView.dequeueReusableCell(withIdentifier: "session", for: indexPath)
        if let input, let holder = cell as? MobileInspectorContentCell {
          holder.show(input.tableRow(input.sessions[indexPath.row], in: context))
        }
        return cell
      }
    }
  }
#endif
