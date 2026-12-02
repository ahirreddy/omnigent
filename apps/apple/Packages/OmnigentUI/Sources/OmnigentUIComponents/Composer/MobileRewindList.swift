#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileRewindList: UIViewControllerRepresentable {
    let prompts: [RewindPickerState.Prompt]
    let query: String
    let olderTitle: String?
    let loadingOlder: Bool
    let actions: RewindPickerActions

    func makeUIViewController(context: Context) -> Controller { Controller(style: .plain) }

    func updateUIViewController(_ controller: Controller, context: Context) {
      controller.show(
        self, locale: context.environment.locale, enabled: context.environment.isEnabled)
    }

    final class Controller: UITableViewController {
      private var source: MobileRewindList?
      private var matches: [RewindPickerState.Prompt] = []
      private var locale = Locale.current
      private var enabled = true

      override func viewDidLoad() {
        super.viewDidLoad()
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

      func show(_ next: MobileRewindList, locale: Locale, enabled: Bool) {
        loadViewIfNeeded()
        let previous = source
        let styleChanged = self.locale != locale || self.enabled != enabled
        self.locale = locale
        self.enabled = enabled
        source = next
        let queryChanged = previous?.query != next.query
        let rowsChanged = queryChanged || previous?.prompts != next.prompts
        let olderChanged =
          previous?.olderTitle != next.olderTitle || previous?.loadingOlder != next.loadingOlder
        guard rowsChanged || olderChanged || styleChanged else { return }
        let oldRows = matches
        if rowsChanged { matches = RewindPickerState.matching(next.prompts, query: next.query) }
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
        source?.olderTitle == nil ? 1 : 2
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
          canChoose = enabled && !source.loadingOlder
          content.textProperties.color = canChoose ? tableView.tintColor : .tertiaryLabel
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
        return path.section == 1 && source.olderTitle != nil && !source.loadingOlder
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
