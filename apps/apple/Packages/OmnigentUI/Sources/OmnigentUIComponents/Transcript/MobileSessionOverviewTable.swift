#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileSessionOverviewTable: NativeControlConfiguration {
    let rows: [SessionOverviewRow]

    typealias Coordinator = Void
    typealias Control = Controller
    func makeControl(context: Context) -> Controller { Controller(style: .insetGrouped) }

    func refresh(_ view: Controller, context: Context) {
      view.show(rows, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiViewController: Controller, context: Context
    )
      -> CGSize?
    {
      let width = proposal.width ?? 300
      let height = proposal.height ?? uiViewController.naturalHeight
      return CGSize(width: width, height: height)
    }

    private final class MetricCell: UITableViewCell {
      private var tooltip: UIToolTipInteraction?

      func setHelp(_ text: String?) {
        if let text, tooltip == nil {
          let interaction = UIToolTipInteraction(defaultToolTip: text)
          addInteraction(interaction)
          tooltip = interaction
        } else {
          tooltip?.defaultToolTip = text
        }
      }
    }

    final class Controller: UITableViewController {
      private var rows: [SessionOverviewRow] = []
      private var sections: [[SessionOverviewRow]] = []
      private var heading: String?
      private var footer: String?
      private var added = UIColor.systemGreen
      private var removed = UIColor.systemRed
      private var sizeCategory: InterfaceTextSize?
      private var cellHeight: CGFloat {
        max(
          52,
          (UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight
            + 22).rounded())
      }

      var naturalHeight: CGFloat {
        let count = sections.reduce(0) { $0 + $1.count }
        let height =
          CGFloat(count) * cellHeight + CGFloat(sections.count) * 36 + (footer == nil ? 12 : 56)
        let available = viewIfLoaded?.window?.windowScene?.screen.bounds.height ?? 800
        return min(height, max(160, available * 0.75))
      }

      override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(MetricCell.self, forCellReuseIdentifier: "metric")
        tableView.allowsSelection = false
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 52
        tableView.contentInsetAdjustmentBehavior = .never
      }

      func show(_ next: [SessionOverviewRow], environment: NativeViewContext) {
        loadViewIfNeeded()
        let nextAdded = ThemeColor.diffAdded.resolve(in: environment)
        let nextRemoved = ThemeColor.diffRemoved.resolve(in: environment)
        let styleChanged =
          added != nextAdded || removed != nextRemoved
          || sizeCategory != environment.dynamicTypeSize
        guard rows != next || styleChanged else { return }
        added = nextAdded
        removed = nextRemoved
        if sizeCategory != environment.dynamicTypeSize {
          sizeCategory = environment.dynamicTypeSize
          tableView.rowHeight =
            environment.dynamicTypeSize <= .large ? 52 : UITableView.automaticDimension
        }
        let structureChanged = !rows.elementsEqual(next) { $0.id == $1.id }
        let previous = sections
        let oldFooter = footer
        let top = structureChanged ? scrollAnchor() : nil
        rows = next
        let header = next.firstIndex { $0.id == .agents }
        sections = [Array(next.prefix { $0.id != .agents })]
        heading = header.map { next[$0].title }
        footer = next.last.flatMap { $0.id == .failure ? $0.title : nil }
        if let header {
          sections.append(Array(next.dropFirst(header + 1).prefix { $0.id != .failure }))
        }
        if structureChanged {
          tableView.reloadData()
          if let top, let index = path(for: top.id) {
            tableView.layoutIfNeeded()
            let target = tableView.rectForRow(at: index).minY + top.offset
            let bottom = max(
              -tableView.adjustedContentInset.top,
              tableView.contentSize.height - tableView.bounds.height
                + tableView.adjustedContentInset.bottom)
            tableView.setContentOffset(CGPoint(x: 0, y: min(target, bottom)), animated: false)
          }
        } else {
          for index in tableView.indexPathsForVisibleRows ?? [] {
            let row = sections[index.section][index.row]
            if styleChanged || row != previous[index.section][index.row],
              let cell = tableView.cellForRow(at: index)
            {
              configure(cell, with: row)
            }
          }
          if oldFooter != footer, sections.count > 1 {
            tableView.footerView(forSection: 1)?.textLabel?.text = footer
          }
        }
      }

      private func scrollAnchor() -> (id: SessionOverviewRow.ID, offset: CGFloat)? {
        guard tableView.contentOffset.y > 0,
          let index = tableView.indexPathsForVisibleRows?.min(),
          sections.indices.contains(index.section),
          sections[index.section].indices.contains(index.row)
        else { return nil }
        return (
          sections[index.section][index.row].id,
          tableView.contentOffset.y - tableView.rectForRow(at: index).minY
        )
      }

      private func path(for id: SessionOverviewRow.ID) -> IndexPath? {
        for (section, rows) in sections.enumerated() {
          if let index = rows.firstIndex(where: { $0.id == id }) {
            return IndexPath(row: index, section: section)
          }
        }
        return nil
      }

      override func tableView(_ tableView: UITableView, canFocusRowAt index: IndexPath) -> Bool {
        true
      }

      override func indexPathForPreferredFocusedView(in tableView: UITableView) -> IndexPath? {
        tableView.indexPathsForVisibleRows?.first
      }

      override func numberOfSections(in tableView: UITableView) -> Int { sections.count }
      override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].count
      }
      override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
        -> String?
      {
        section == 1 ? heading : nil
      }
      override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int)
        -> String?
      {
        section == 1 ? footer : nil
      }
      override func tableView(_ tableView: UITableView, cellForRowAt index: IndexPath)
        -> UITableViewCell
      {
        let cell = tableView.dequeueReusableCell(withIdentifier: "metric", for: index)
        configure(cell, with: sections[index.section][index.row])
        return cell
      }

      private func configure(_ cell: UITableViewCell, with row: SessionOverviewRow) {
        var content = UIListContentConfiguration.valueCell()
        let large =
          traitCollection.preferredContentSizeCategory.isAccessibilityCategory
          || sizeCategory?.isAccessibilitySize == true
        content.prefersSideBySideTextAndSecondaryText = !large
        let traits = UITraitCollection(
          preferredContentSizeCategory: (sizeCategory ?? .large).category)
        content.textProperties.font = .preferredFont(forTextStyle: .body, compatibleWith: traits)
        content.text = row.title
        content.textProperties.numberOfLines = large ? 0 : 1
        content.secondaryTextProperties.numberOfLines = large ? 0 : 1
        if case .model = row.id { content.textProperties.lineBreakMode = .byTruncatingMiddle }
        let style: UIFont.TextStyle
        if case .agent = row.id { style = .caption2 } else { style = .body }
        let size = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
          .pointSize
        content.secondaryTextProperties.font = .monospacedDigitSystemFont(
          ofSize: size, weight: .regular)
        if let minus = row.removed {
          let value = NSMutableAttributedString(
            string: row.value, attributes: [.foregroundColor: added])
          value.append(
            NSAttributedString(string: "  " + minus, attributes: [.foregroundColor: removed]))
          content.secondaryAttributedText = value
        } else {
          content.secondaryText = row.value
        }
        cell.contentConfiguration = content
        (cell as? MetricCell)?.setHelp(row.help)
        cell.isAccessibilityElement = true
        cell.accessibilityTraits = .staticText
        cell.accessibilityIdentifier = row.accessibilityID
        cell.accessibilityLabel = row.title
        cell.accessibilityValue = row.spokenValue.isEmpty ? nil : row.spokenValue
        cell.accessibilityHint = row.help == row.title ? nil : row.help
      }
    }
  }
#endif
