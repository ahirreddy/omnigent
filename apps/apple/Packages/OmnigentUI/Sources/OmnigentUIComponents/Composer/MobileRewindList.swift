#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileRewindList: UIViewControllerRepresentable {
    let state: RewindPickerState
    let olderTitle: String?
    let actions: RewindPickerActions

    func makeUIViewController(context: Context) -> UINavigationController {
      UINavigationController(rootViewController: Controller(style: .plain))
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {
      guard let controller = navigation.viewControllers.first as? Controller else { return }
      controller.show(self, environment: context.environment)
    }

    final class Controller: UITableViewController {
      private var source: MobileRewindList?
      private var matches: [RewindPickerState.Prompt] = []
      private var query = ""
      private var locale = Locale.current
      private var enabled = true

      override func viewDidLoad() {
        super.viewDidLoad()
        installNavigation()
        tableView.register(Cell.self, forCellReuseIdentifier: "rewind-row")
        tableView.allowsFocus = true
        tableView.selectionFollowsFocus = false
        tableView.estimatedRowHeight = 0
        updateRowHeight()
        registerForTraitChanges(
          [UITraitPreferredContentSizeCategory.self], action: #selector(updateRowHeight))
      }

      @objc private func updateRowHeight() {
        let line = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
          .lineHeight
        tableView.rowHeight = max(52, ceil(line) + 2 * Theme.Spacing.medium)
      }

      func show(_ next: MobileRewindList, environment: EnvironmentValues) {
        loadViewIfNeeded()
        let previous = source
        let styleChanged = locale != environment.locale || enabled != environment.isEnabled
        locale = environment.locale
        enabled = environment.isEnabled
        source = next
        if previous == nil || styleChanged { updateNavigation(locale: locale, enabled: enabled) }
        let phaseChanged = previous?.state.phase != next.state.phase
        if let notice = RewindPickerNotice(phase: next.state.phase) {
          if phaseChanged {
            matches.removeAll()
            tableView.reloadData()
          }
          let background = UIHostingConfiguration {
            notice.environment(\.self, environment)
          }.margins(.all, 0).makeContentView()
          background.isAccessibilityElement = true
          background.accessibilityLabel = notice.text
          background.accessibilityTraits = .staticText
          tableView.backgroundView = background
          tableView.accessibilityElements = [background]
          return
        }
        if phaseChanged {
          tableView.backgroundView = nil
          tableView.accessibilityElements = nil
        }
        updateRows(
          next, previous: previous, queryChanged: false, styleChanged: styleChanged || phaseChanged)
      }

      func search(_ text: String) {
        guard text != query else { return }
        query = text
        guard let source, source.state.phase == .loaded else { return }
        updateRows(source, previous: source, queryChanged: true, styleChanged: false)
      }

      func submitSearch() {
        if enabled, let first = matches.first { source?.actions.choose(first.id) }
      }

      func cancel() {
        if enabled { source?.actions.dismiss() }
      }

      private func updateRows(
        _ next: MobileRewindList, previous: MobileRewindList?, queryChanged: Bool,
        styleChanged: Bool
      ) {
        let rowsChanged =
          queryChanged || previous?.state.phase != next.state.phase
          || previous?.state.prompts != next.state.prompts
        let olderChanged = previous?.state.older != next.state.older
        guard rowsChanged || olderChanged || styleChanged else { return }
        let oldRows = matches
        if rowsChanged { matches = RewindPickerState.matching(next.state.prompts, query: query) }
        if !styleChanged, !olderChanged, oldRows == matches, previous != nil { return }
        guard !styleChanged, !queryChanged, !oldRows.isEmpty, matches.starts(with: oldRows),
          (previous?.olderTitle == nil) == (next.olderTitle == nil)
        else {
          tableView.reloadData()
          return
        }
        if matches.count > oldRows.count {
          let paths = (oldRows.count..<matches.count).map { IndexPath(row: $0, section: 0) }
          UIView.performWithoutAnimation { tableView.insertRows(at: paths, with: .none) }
        }
        if olderChanged,
          let footer = tableView.cellForRow(at: IndexPath(row: 0, section: 1)) as? Cell
        {
          configure(footer, at: IndexPath(row: 0, section: 1))
        }
      }

      override func numberOfSections(in tableView: UITableView) -> Int {
        guard source?.state.phase == .loaded else { return 0 }
        return source?.olderTitle == nil ? 1 : 2
      }

      override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? max(1, matches.count) : 1
      }

      override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
        -> String?
      {
        section == 0 && !matches.isEmpty
          ? String(localized: "Continue from just before", locale: locale) : nil
      }

      override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
        -> UITableViewCell
      {
        let cell = tableView.dequeueReusableCell(withIdentifier: "rewind-row", for: path)
        if let row = cell as? Cell {
          configure(row, at: path)
          row.activate = { [weak self, weak row] in
            guard let self, let row, let path = self.tableView.indexPath(for: row) else {
              return false
            }
            return choose(at: path)
          }
        }
        return cell
      }

      private func configure(_ cell: Cell, at path: IndexPath) {
        var content = cell.defaultContentConfiguration()
        content.textProperties.numberOfLines = 1
        content.textProperties.lineBreakMode = .byTruncatingTail
        let canChoose: Bool
        if path.section == 1, let source {
          content.text = source.olderTitle
          content.image = UIImage(systemName: "clock.arrow.circlepath")
          canChoose = enabled && source.state.older != .loading
          content.textProperties.color = canChoose ? .tintColor : .tertiaryLabel
          content.imageProperties.tintColor = content.textProperties.color
          cell.accessibilityIdentifier = "rewind-load-older"
        } else if matches.indices.contains(path.row) {
          let prompt = matches[path.row]
          content.text = RewindPickerSheet.label(prompt)
          let symbol = RewindPickerSheet.isAttachmentOnly(prompt) ? "paperclip" : "text.bubble"
          content.image = UIImage(systemName: symbol)
          content.imageProperties.tintColor = .secondaryLabel
          canChoose = enabled
          content.textProperties.color = enabled ? .label : .tertiaryLabel
          cell.accessibilityIdentifier = "rewind-prompt-\(prompt.id)"
        } else {
          content.text = String(localized: "No prompts to rewind to", locale: locale)
          content.textProperties.color = .secondaryLabel
          canChoose = false
          cell.accessibilityIdentifier = nil
        }
        cell.contentConfiguration = content
        cell.accessibilityLabel = content.text
        cell.accessibilityTraits =
          content.image == nil ? .staticText : (canChoose ? .button : [.button, .notEnabled])
        cell.selectionStyle = canChoose ? .default : .none
      }

      private func canChoose(at path: IndexPath) -> Bool {
        guard enabled, let source else { return false }
        if path.section == 0 { return matches.indices.contains(path.row) }
        return path.section == 1 && source.olderTitle != nil && source.state.older != .loading
      }

      @discardableResult private func choose(at path: IndexPath) -> Bool {
        guard canChoose(at: path), let source else { return false }
        if path.section == 0 {
          source.actions.choose(matches[path.row].id)
        } else {
          source.actions.loadOlder()
        }
        return true
      }

      override func tableView(_ tableView: UITableView, canFocusRowAt path: IndexPath) -> Bool {
        canChoose(at: path)
      }

      override func tableView(
        _ tableView: UITableView, canPerformPrimaryActionForRowAt path: IndexPath
      ) -> Bool {
        canChoose(at: path)
      }

      override func tableView(
        _ tableView: UITableView, performPrimaryActionForRowAt path: IndexPath
      ) {
        tableView.deselectRow(at: path, animated: false)
        choose(at: path)
      }
    }

    final class Cell: UITableViewCell {
      var activate: (() -> Bool)?
      override func accessibilityActivate() -> Bool { activate?() ?? false }
    }
  }
#endif
