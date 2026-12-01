#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobilePaletteResults: UIViewControllerRepresentable {
    let content: PaletteResultList

    func makeUIViewController(context: Context) -> MobilePaletteController {
      MobilePaletteController(style: .plain)
    }

    func updateUIViewController(_ controller: MobilePaletteController, context: Context) {
      controller.update(
        content, color: UIColor(ThemeColor.selection.resolve(in: context.environment)))
    }
  }

  final class MobilePaletteController: UITableViewController {
    private var results: PaletteResultList?
    private var selectionColor = UIColor.clear
    private var pendingSelection: String?

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.backgroundColor = .clear
      tableView.accessibilityIdentifier = "palette-results"
      tableView.register(MobilePaletteCell.self, forCellReuseIdentifier: "result")
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "status")
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 56
      tableView.selectionFollowsFocus = false
    }

    func update(_ next: PaletteResultList, color: UIColor) {
      loadViewIfNeeded()
      let previous = results
      let colorChanged = selectionColor != color
      selectionColor = color
      results = next
      let changed = previous?.sections != next.sections
      let statusChanged = (previous?.status == nil) != (next.status == nil)
      if changed {
        tableView.reloadData()
      } else {
        if statusChanged {
          let section = IndexSet(integer: next.sections.count)
          if next.status == nil {
            tableView.deleteSections(section, with: .none)
          } else {
            tableView.insertSections(section, with: .none)
          }
        }
        refreshVisible(from: previous, to: next, colorChanged: colorChanged)
      }
      if next.selection != previous?.selection { pendingSelection = next.selection }
      revealSelection()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      revealSelection()
    }

    private func revealSelection() {
      guard let id = pendingSelection, let results, tableView.window != nil,
        tableView.bounds.height > 0, tableView.bounds.width > 0
      else { return }
      pendingSelection = nil
      for (section, group) in results.sections.enumerated() {
        if let row = group.entries.firstIndex(where: { $0.id == id }) {
          let path = IndexPath(row: row, section: section)
          if !(tableView.indexPathsForVisibleRows ?? []).contains(path) {
            tableView.scrollToRow(at: path, at: .none, animated: false)
          }
          return
        }
      }
    }

    private func refreshVisible(
      from previous: PaletteResultList?, to next: PaletteResultList, colorChanged: Bool
    ) {
      let highlightChanged =
        previous?.query != next.query || previous?.quickPick != next.quickPick
      for path in tableView.indexPathsForVisibleRows ?? [] {
        guard let cell = tableView.cellForRow(at: path) else { continue }
        if let cell = cell as? MobilePaletteCell, let entry = entry(at: path) {
          if highlightChanged {
            configure(cell, entry)
          } else if colorChanged
            || (previous?.selection != next.selection
              && (previous?.selection == entry.id || next.selection == entry.id))
          {
            cell.mark(next.selection == entry.id, color: selectionColor)
          }
        } else if let status = next.status {
          show(status, in: cell)
        }
      }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
      guard let results else { return 0 }
      return results.sections.count + (results.status == nil ? 0 : 1)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      guard let results else { return 0 }
      return results.sections.indices.contains(section)
        ? results.sections[section].entries.count : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    {
      guard let results, results.sections.indices.contains(section) else { return nil }
      return results.sections[section].title
    }

    private func entry(at path: IndexPath) -> PaletteEntry? {
      guard let results, results.sections.indices.contains(path.section) else { return nil }
      let entries = results.sections[path.section].entries
      return entries.indices.contains(path.row) ? entries[path.row] : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
      -> UITableViewCell
    {
      if let entry = entry(at: indexPath),
        let cell = tableView.dequeueReusableCell(withIdentifier: "result", for: indexPath)
          as? MobilePaletteCell
      {
        configure(cell, entry)
        return cell
      }
      let cell = tableView.dequeueReusableCell(withIdentifier: "status", for: indexPath)
      if let status = results?.status { show(status, in: cell) }
      return cell
    }

    private func show(_ status: PaletteSearchStatus, in cell: UITableViewCell) {
      cell.backgroundColor = .clear
      cell.selectionStyle = .none
      cell.contentConfiguration = UIHostingConfiguration { status }.background(.clear)
    }

    private func configure(_ cell: MobilePaletteCell, _ entry: PaletteEntry) {
      guard let results else { return }
      cell.show(entry, highlighted: results.highlighted(entry)) { [weak self, weak cell] in
        guard let self, let cell, let path = tableView.indexPath(for: cell) else { return false }
        return activate(at: path)
      }
      cell.mark(results.selection == entry.id, color: selectionColor)
    }

    private func activate(at path: IndexPath) -> Bool {
      guard let entry = entry(at: path), entry.isEnabled, let results else { return false }
      results.activate(entry)
      return true
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath)
      -> Bool
    { entry(at: indexPath)?.isEnabled == true }

    override func tableView(
      _ tableView: UITableView, canPerformPrimaryActionForRowAt indexPath: IndexPath
    ) -> Bool { entry(at: indexPath)?.isEnabled == true }

    override func tableView(
      _ tableView: UITableView, performPrimaryActionForRowAt indexPath: IndexPath
    ) {
      tableView.deselectRow(at: indexPath, animated: false)
      _ = activate(at: indexPath)
    }
  }
#endif
