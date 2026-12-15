#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// The phone sheet and the expanded dock use the same ordered decisions and selection action.
  struct MobileDecisionRequestList: NativeControlConfiguration {
    let cards: [DecisionCard]
    let model: DecisionDockModel
    let selected: String?
    let sheet: Bool
    let select: (String) -> Void
    private let codeFont = MessageCodeFont()

    init(
      cards: [DecisionCard], model: DecisionDockModel, selected: String?, sheet: Bool,
      select: @escaping (String) -> Void
    ) {
      self.cards = cards
      self.model = model
      self.selected = selected
      self.sheet = sheet
      self.select = select
    }

    typealias Coordinator = Void
    typealias Control = MobileDecisionRequestTable
    func makeControl(context: Context) -> MobileDecisionRequestTable {
      MobileDecisionRequestTable(sheet: sheet)
    }

    func refresh(_ view: MobileDecisionRequestTable, context: Context) {
      let rows = cards.map { card in
        MobileDecisionRequestTable.Row(
          card: card, phase: model.state.phase(of: card),
          context: sheet || !card.isMirrored ? model.context(for: card) : nil,
          selected: !sheet && selected == card.id)
      }
      view.apply(rows, font: codeFont, environment: context.environment, select: select)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileDecisionRequestTable, context: Context
    ) -> CGSize? {
      guard !sheet, let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: uiView.dockHeight(at: width))
    }
  }

  final class MobileDecisionRequestTable: UITableView, UITableViewDelegate {
    struct Row: Equatable {
      let card: DecisionCard
      let phase: DecisionPhase
      let context: String?
      let selected: Bool
    }

    private struct Style: Equatable {
      let type: InterfaceTextSize
      let direction: InterfaceDirection
      let width: LayoutWidth
      let bold: Bool
      let increasedContrast: Bool
      let theme: OmnigentTheme
      let scheme: InterfaceScheme
      let enabled: Bool
      let links: Bool
      let prefix: String
      let code: MessageCodeFont
    }

    private let sheet: Bool
    private var rows: [String: Row] = [:]
    private var order: [String] = []
    private var rowStyle: Style?
    private var environment = NativeViewContext()
    private var select: ((String) -> Void)?
    private let measuring = MobileDecisionRequestCell()
    private var heights: [String: CGFloat] = [:]
    private var measuredWidth: CGFloat?
    private typealias Source = UITableViewDiffableDataSource<Int, String>
    private lazy var source = Source(tableView: self) { [weak self] table, index, id in
      let cell = table.dequeueReusableCell(withIdentifier: "request", for: index)
      if let cell = cell as? MobileDecisionRequestCell { self?.configure(cell, id: id) }
      return cell
    }

    init(sheet: Bool) {
      self.sheet = sheet
      super.init(frame: .zero, style: sheet ? .insetGrouped : .plain)
      delegate = self
      register(MobileDecisionRequestCell.self, forCellReuseIdentifier: "request")
      _ = source
      estimatedRowHeight = 52
      if !sheet {
        contentInset = UIEdgeInsets(
          top: Theme.Spacing.extraSmall, left: 0, bottom: Theme.Spacing.extraSmall, right: 0)
        separatorStyle = .none
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = false
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(
      _ next: [Row], font: MessageCodeFont, environment: NativeViewContext,
      select: @escaping (String) -> Void
    ) {
      self.environment = environment
      self.select = select
      let actions = environment.conversationActions
      let nextStyle = Style(
        type: environment.dynamicTypeSize, direction: environment.layoutDirection,
        width: environment.layoutWidth, bold: environment.legibilityWeight == .bold,
        increasedContrast: environment.colorSchemeContrast == .increased,
        theme: environment.omnigentTheme, scheme: environment.colorScheme,
        enabled: environment.isEnabled,
        links: actions.openChild != nil || actions.openSession != nil,
        prefix: environment.decisionIDPrefix,
        code: font)
      let restyle = nextStyle != rowStyle
      if restyle { heights.removeAll(keepingCapacity: true) }
      rowStyle = nextStyle
      semanticContentAttribute =
        nextStyle.direction == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      backgroundColor =
        sheet && !environment.transcriptAppearance.isCLI ? .systemGroupedBackground : .clear
      let ids = next.map(\.card.id)
      let changed = next.compactMap { row -> String? in
        let id = row.card.id
        guard let previous = rows[id], restyle || previous != row else { return nil }
        heights[id] = nil
        return id
      }
      guard ids != order || !changed.isEmpty else { return }
      rows = Dictionary(uniqueKeysWithValues: next.map { ($0.card.id, $0) })
      heights = heights.filter { rows[$0.key] != nil }
      var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
      snapshot.appendSections([0])
      snapshot.appendItems(ids)
      snapshot.reconfigureItems(changed)
      order = ids
      source.apply(snapshot, animatingDifferences: false)
      invalidateIntrinsicContentSize()
    }

    private func configure(_ cell: MobileDecisionRequestCell, id: String) {
      guard let item = rows[id], let style = rowStyle else { return }
      let row = DecisionSummaryRow(
        card: item.card, phase: item.phase, context: item.context, canRespond: false,
        showsActions: false, isSelected: item.selected, act: { _ in },
        open: { [weak self] in self?.choose(id) })
      cell.show(row, sheet: sheet, font: style.code, environment: environment) { [weak self] in
        guard let self, let card = rows[id]?.card else { return }
        let actions = self.environment.conversationActions
        (actions.openChild ?? actions.openSession)?(card.targetSessionId)
      }
    }

    private func choose(_ id: String) {
      if environment.isEnabled, rows[id] != nil { select?(id) }
    }

    private func height(_ id: String, at width: CGFloat) -> CGFloat {
      if measuredWidth != width {
        measuredWidth = width
        heights.removeAll(keepingCapacity: true)
      }
      if let cached = heights[id] { return cached }
      configure(measuring, id: id)
      let value = measuring.height(at: width)
      heights[id] = value
      return value
    }

    func dockHeight(at width: CGFloat) -> CGFloat {
      var total = contentInset.top + contentInset.bottom
      for id in order {
        total += dockRowHeight(id, at: width)
        if total >= 156 { return 156 }
      }
      return total
    }

    private func dockRowHeight(_ id: String, at width: CGFloat) -> CGFloat {
      height(id, at: width) + (id == order.last ? 0 : Theme.Spacing.tiny)
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
      guard let id = source.itemIdentifier(for: indexPath) else { return estimatedRowHeight }
      return sheet ? UITableView.automaticDimension : dockRowHeight(id, at: bounds.width)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      deselectRow(at: indexPath, animated: false)
      if let id = source.itemIdentifier(for: indexPath) { choose(id) }
    }
  }
#endif
