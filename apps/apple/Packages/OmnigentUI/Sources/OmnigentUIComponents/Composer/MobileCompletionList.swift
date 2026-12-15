#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct NativeCompletionList: NativeControlConfiguration {
    let source: ComposerCompletionRows

    typealias Coordinator = MobileCompletionTable
    func makeCoordinator() -> MobileCompletionTable { MobileCompletionTable() }
    typealias Control = UITableView
    func makeControl(context: Context) -> UITableView { context.coordinator.table }
    func refresh(_ view: UITableView, context: Context) {
      context.coordinator.update(source)
    }
  }

  final class MobileCompletionTable: NSObject, UITableViewDataSource, UITableViewDelegate {
    let table = UITableView(frame: .zero, style: .plain)
    private var source: ComposerCompletionRows?

    override init() {
      super.init()
      table.backgroundColor = .clear
      table.separatorStyle = .none
      table.allowsSelection = false
      table.alwaysBounceVertical = false
      table.contentInsetAdjustmentBehavior = .never
      table.keyboardDismissMode = .none
      table.scrollsToTop = false
      table.estimatedRowHeight = 0
      table.register(MobileCompletionCell.self, forCellReuseIdentifier: "completion")
      table.dataSource = self
      table.delegate = self
    }

    func update(_ next: ComposerCompletionRows) {
      let previous = source
      source = next
      let reload = next.needsReload(after: previous)
      if reload { table.reloadData() }
      guard reload || previous?.highlighted != next.highlighted else { return }
      if !reload {
        if let index = previous?.highlighted { mark(index, selected: false) }
        if let index = next.highlighted { mark(index, selected: true) }
      }
      if let index = next.highlighted, next.items.indices.contains(index) {
        table.scrollToRow(at: IndexPath(row: index, section: 0), at: .none, animated: false)
      }
    }

    private func mark(_ index: Int, selected: Bool) {
      let cell = table.cellForRow(at: IndexPath(row: index, section: 0)) as? MobileCompletionCell
      cell?.mark(selected)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      source?.items.count ?? 0
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
      guard let source else { return 0 }
      return source.buttonHeight + source.sectionHeight(at: indexPath.row)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let cell = tableView.dequeueReusableCell(withIdentifier: "completion", for: indexPath)
      guard let source, let row = cell as? MobileCompletionCell else { return cell }
      row.show(source, at: indexPath.row)
      row.activate = { [weak self, weak row] attach in
        guard let self, let row, let current = self.table.indexPath(for: row) else { return }
        self.source?.activate(current.row, attach: attach)
      }
      return row
    }
  }

  private final class MobileCompletionCell: UITableViewCell {
    private let primary = UIButton(type: .custom)
    private let attach = UIButton(type: .system)
    private let heading = UILabel()
    private let symbol = UIImageView()
    private let titleLabel = UILabel()
    private let detail = UILabel()
    private lazy var primaryHeight = primary.heightAnchor.constraint(equalToConstant: 44)
    var activate: ((Bool) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      isAccessibilityElement = false
      primary.layer.cornerRadius = Theme.Radius.small
      primary.addTarget(self, action: #selector(pick), for: .touchUpInside)
      var config = UIButton.Configuration.tinted()
      config.title = "Attach"
      config.image = UIImage(systemName: "plus")
      config.buttonSize = .small
      config.imagePadding = Theme.Spacing.extraSmall
      attach.configuration = config
      attach.addTarget(self, action: #selector(attachWhole), for: .touchUpInside)
      heading.textColor = .secondaryLabel
      heading.accessibilityTraits = .header
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      titleLabel.lineBreakMode = .byTruncatingMiddle
      detail.lineBreakMode = .byTruncatingTail
      detail.textColor = .secondaryLabel
      detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let labels = UIStackView(arrangedSubviews: [symbol, titleLabel, detail])
      labels.axis = .horizontal
      labels.alignment = .center
      labels.spacing = Theme.Spacing.small
      labels.isUserInteractionEnabled = false
      primary.addSubview(labels)
      let actions = UIStackView(arrangedSubviews: [primary, attach])
      actions.axis = .horizontal
      actions.alignment = .center
      actions.spacing = Theme.Spacing.extraSmall
      primary.setContentHuggingPriority(.defaultLow, for: .horizontal)
      attach.setContentHuggingPriority(.required, for: .horizontal)
      attach.setContentCompressionResistancePriority(.required, for: .horizontal)
      contentView.addSubview(heading)
      contentView.addSubview(actions)
      CompletionCellLayout(
        labels: labels, symbol: symbol, primary: primary, heading: heading, actions: actions
      ).install(in: contentView, height: primaryHeight)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ source: ComposerCompletionRows, at index: Int) {
      let item = source.items[index]
      heading.isHidden = item.section == nil
      heading.text = item.section
      heading.font = .systemFont(ofSize: source.detailSize, weight: .medium)
      titleLabel.font = .monospacedSystemFont(ofSize: source.titleSize, weight: .regular)
      titleLabel.text = item.title
      detail.isHidden = item.detail.isEmpty
      detail.font = .systemFont(ofSize: source.detailSize)
      detail.text = item.detail
      symbol.image = UIImage(systemName: item.systemImage)
      primary.accessibilityLabel = [item.title, item.detail].filter { !$0.isEmpty }.joined(
        separator: ", ")
      primary.accessibilityHint = item.isFolder ? "Opens the folder" : nil
      primary.accessibilityIdentifier = "composer-completion-\(item.id)"
      attach.accessibilityLabel = "Attach whole folder \(item.title)"
      attach.accessibilityIdentifier = "composer-completion-attach-\(item.id)"
      attach.isHidden = !item.isFolder || source.attachFolder == nil
      primaryHeight.constant = source.buttonHeight
      mark(index == source.highlighted)
    }

    func mark(_ selected: Bool) {
      primary.backgroundColor = selected ? .tertiarySystemFill : .clear
      primary.accessibilityTraits = selected ? [.button, .selected] : .button
    }

    @objc private func pick() { activate?(false) }
    @objc private func attachWhole() { activate?(true) }
  }
#endif
