#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileShortcutGuide: NativeControlConfiguration {
    let groups: [ShortcutGroup]
    let dismiss: () -> Void
    let standalone: Bool

    typealias Coordinator = Controller
    func makeCoordinator() -> Controller { Controller(style: .insetGrouped) }

    typealias Control = UIViewController
    func makeControl(context: Context) -> UIViewController {
      guard standalone else { return context.coordinator }
      let navigation = UINavigationController(rootViewController: context.coordinator)
      navigation.navigationBar.prefersLargeTitles = true
      return navigation
    }

    func refresh(_ navigation: UIViewController, context: Context) {
      context.coordinator.update(groups, dismiss: dismiss)
    }

    final class Controller: UITableViewController {
      private var groups: [ShortcutGroup] = []
      private var close: (() -> Void)?

      override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Keyboard shortcuts")
        let done = UIBarButtonItem(
          systemItem: .done,
          primaryAction: UIAction { [weak self] _ in
            self?.close?()
          })
        done.accessibilityIdentifier = "shortcuts-done"
        navigationItem.rightBarButtonItem = done
        tableView.accessibilityIdentifier = "keyboard-shortcuts"
        tableView.register(ShortcutCell.self, forCellReuseIdentifier: "shortcut")
        tableView.allowsSelection = false
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 44
      }

      func update(_ next: [ShortcutGroup], dismiss: @escaping () -> Void) {
        close = dismiss
        guard next != groups else { return }
        let previous = groups
        groups = next
        guard isViewLoaded else { return }
        if previous.map(\.id) != next.map(\.id) {
          tableView.reloadData()
        } else {
          let changed = IndexSet(next.indices.filter { previous[$0] != next[$0] })
          tableView.reloadSections(changed, with: .none)
        }
      }

      override func numberOfSections(in tableView: UITableView) -> Int { groups.count }

      override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        groups[section].rows.count
      }

      override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
        -> String?
      {
        let group = groups[section]
        return group.note.map { "\(group.title) · \($0)" } ?? group.title
      }

      override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int)
        -> String?
      {
        section == groups.indices.last
          ? String(localized: "With a touch keyboard, Return inserts a new line.") : nil
      }

      override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
        -> UITableViewCell
      {
        let cell = tableView.dequeueReusableCell(withIdentifier: "shortcut", for: path)
        (cell as? ShortcutCell)?.show(groups[path.section].rows[path.row])
        return cell
      }
    }

    private final class ShortcutCell: UITableViewCell {
      private var shortcut: ShortcutRow?

      func show(_ row: ShortcutRow) {
        shortcut = row
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = row.title
        accessibilityValue = row.keys
        setNeedsUpdateConfiguration()
      }

      override func updateConfiguration(using state: UICellConfigurationState) {
        guard let shortcut else { return }
        var content = UIListContentConfiguration.valueCell().updated(for: state)
        content.text = shortcut.title
        content.secondaryText = shortcut.keys
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.numberOfLines = 0
        content.secondaryTextProperties.color = .secondaryLabel
        let callout = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traitCollection)
        content.secondaryTextProperties.font = .monospacedSystemFont(
          ofSize: callout.pointSize, weight: .regular)
        content.prefersSideBySideTextAndSecondaryText = !traitCollection
          .preferredContentSizeCategory.isAccessibilityCategory
        contentConfiguration = content
      }
    }
  }
#endif
