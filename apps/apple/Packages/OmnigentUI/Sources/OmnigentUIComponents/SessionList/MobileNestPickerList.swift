#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileNestPickerList: UIViewControllerRepresentable {
    let entries: [NestPickerEntry]
    let actions: NestPickerActions

    func makeUIViewController(context: Context) -> MobileNestPickerController {
      MobileNestPickerController(style: .plain)
    }

    func updateUIViewController(_ controller: MobileNestPickerController, context: Context) {
      controller.update(entries: entries, actions: actions)
    }
  }

  final class MobileNestPickerController: UITableViewController {
    private var entries: [NestPickerEntry.ID: NestPickerEntry] = [:]
    private var actions: NestPickerActions?
    private lazy var source = UITableViewDiffableDataSource<Int, NestPickerEntry.ID>(
      tableView: tableView
    ) { [weak self] table, indexPath, id in
      guard let entry = self?.entries[id],
        let cell = table.dequeueReusableCell(withIdentifier: "nest", for: indexPath)
          as? MobileNestPickerCell
      else { return nil }
      cell.show(entry) { [weak self] in self?.activate(id) ?? false }
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobileNestPickerCell.self, forCellReuseIdentifier: "nest")
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 44
      tableView.selectionFollowsFocus = false
    }

    func update(entries next: [NestPickerEntry], actions: NestPickerActions) {
      loadViewIfNeeded()
      self.actions = actions
      var snapshot = source.snapshot()
      let ids = next.map(\.id)
      let reordered = snapshot.itemIdentifiers != ids
      let changed = next.compactMap { entry -> NestPickerEntry.ID? in
        guard let old = entries[entry.id],
          old.title != entry.title || old.accessibilityID != entry.accessibilityID
        else { return nil }
        return entry.id
      }
      entries = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0) })
      guard reordered || !changed.isEmpty else { return }
      if reordered {
        snapshot = NSDiffableDataSourceSnapshot<Int, NestPickerEntry.ID>()
        snapshot.appendSections([0])
        snapshot.appendItems(ids)
      }
      snapshot.reconfigureItems(changed)
      source.apply(snapshot, animatingDifferences: false)
    }

    private func activate(_ id: NestPickerEntry.ID) -> Bool {
      guard let actions, let entry = entries[id] else { return false }
      switch entry {
      case .destination(let row): actions.join(row)
      case .page: actions.more()
      case .searching, .empty: return false
      }
      return true
    }

    private func isAction(at indexPath: IndexPath) -> Bool {
      source.itemIdentifier(for: indexPath).flatMap { entries[$0]?.isAction } ?? false
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath)
      -> Bool
    {
      isAction(at: indexPath)
    }

    override func tableView(_ tableView: UITableView, canFocusRowAt indexPath: IndexPath) -> Bool {
      isAction(at: indexPath)
    }

    override func tableView(
      _ tableView: UITableView, canPerformPrimaryActionForRowAt indexPath: IndexPath
    ) -> Bool {
      isAction(at: indexPath)
    }

    override func tableView(
      _ tableView: UITableView, performPrimaryActionForRowAt indexPath: IndexPath
    ) {
      tableView.deselectRow(at: indexPath, animated: false)
      if let id = source.itemIdentifier(for: indexPath) { _ = activate(id) }
    }
  }

  extension NestPickerEntry {
    fileprivate var isAction: Bool {
      switch self {
      case .destination, .page: true
      case .searching, .empty: false
      }
    }

    fileprivate var accessibilityID: String? {
      switch self {
      case .destination(let row): "nest-destination-\(row.id)"
      case .page: "nest-search-more"
      case .searching, .empty: nil
      }
    }
  }

  private final class MobileNestPickerCell: UITableViewCell {
    private let symbol = UIImageView()
    private let title = UILabel()
    private let line = UIStackView()
    private var activity: UIActivityIndicatorView?
    private var activate: (() -> Bool)?
    private var isPage = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      title.font = .preferredFont(forTextStyle: .body)
      title.adjustsFontForContentSizeCategory = true
      title.lineBreakMode = .byTruncatingTail
      symbol.image = UIImage(
        systemName: "square.on.square",
        withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))
      symbol.adjustsImageSizeForAccessibilityContentSizeCategory = true
      symbol.tintColor = .secondaryLabel
      symbol.setContentHuggingPriority(.required, for: .horizontal)
      symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
      line.alignment = .center
      line.spacing = Theme.Spacing.small
      line.addArrangedSubview(symbol)
      line.addArrangedSubview(title)
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      let margins = contentView.layoutMarginsGuide
      let minimumHeight = contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
      minimumHeight.priority = .defaultHigh
      NSLayoutConstraint.activate([
        minimumHeight,
        line.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
        line.topAnchor.constraint(equalTo: margins.topAnchor),
        line.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
      ])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ entry: NestPickerEntry, activate: @escaping () -> Bool) {
      self.activate = entry.isAction ? activate : nil
      title.text = entry.title
      accessibilityLabel = entry.title
      accessibilityIdentifier = entry.accessibilityID
      accessibilityTraits = entry.isAction ? .button : .staticText
      selectionStyle = entry.isAction ? .default : .none
      isPage = entry.id == .page
      if case .destination = entry { symbol.isHidden = false } else { symbol.isHidden = true }
      title.textColor = isPage ? tintColor : (entry.isAction ? .label : .secondaryLabel)
      if entry.id == .searching {
        if activity == nil {
          let spinner = UIActivityIndicatorView(style: .medium)
          line.insertArrangedSubview(spinner, at: 0)
          activity = spinner
        }
        activity?.startAnimating()
      } else {
        activity?.stopAnimating()
      }
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      if isPage { title.textColor = tintColor }
    }

    override func accessibilityActivate() -> Bool { activate?() ?? false }

    override func prepareForReuse() {
      super.prepareForReuse()
      activate = nil
      activity?.stopAnimating()
    }
  }
#endif
