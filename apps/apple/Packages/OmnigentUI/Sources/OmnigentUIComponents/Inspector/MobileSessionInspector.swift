#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileSessionInspector: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileSessionInspectorController
    let sections: SessionInspectorSections
    let wrap: NativeValue<Bool>

    func makeControl(context: Context) -> MobileSessionInspectorController {
      MobileSessionInspectorController(style: .insetGrouped)
    }

    func refresh(
      _ controller: MobileSessionInspectorController, context: Context
    ) {
      let preference = wrap
      controller.update(sections, environment: context.environment, wrapsCode: wrap.value) {
        preference.wrappedValue = $0
      }
    }
  }

  private final class SessionDataSource:
    UITableViewDiffableDataSource<MobileSessionRows.Section, MobileSessionRows.ID>
  {
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    {
      sectionIdentifier(for: section)?.title
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int)
      -> String?
    {
      guard case .files(_, let summary) = sectionIdentifier(for: section) else { return nil }
      return summary
    }
  }

  final class MobileSessionInspectorController: UITableViewController {
    private typealias ID = MobileSessionRows.ID
    private var expanded: Set<ID> = []
    private var sections: SessionInspectorSections?
    private var content: [ID: MobileSessionRows.Content] = [:]
    private let context = MobileSessionContext()
    private lazy var source = SessionDataSource(
      tableView: tableView
    ) { [weak self] table, path, id in
      guard let self, let row = content[id] else { return nil }
      return row.cell(in: table, at: path, context: context)
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.dataSource = source
      tableView.accessibilityIdentifier = "session-inspector"
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = Theme.Control.target
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "info")
      tableView.register(MobileSessionDetailCell.self, forCellReuseIdentifier: "detail")
      tableView.register(MobileSessionTextCell.self, forCellReuseIdentifier: "text")
      tableView.register(MobileSessionProgressCell.self, forCellReuseIdentifier: "progress")
    }

    func update(
      _ next: SessionInspectorSections, environment: NativeViewContext,
      wrapsCode: Bool = true, setCodeWrap: @escaping (Bool) -> Void = { _ in }
    ) {
      loadViewIfNeeded()
      let previous = context.environment
      let detailChange = context.update(environment, wrapsCode: wrapsCode, setCodeWrap: setCodeWrap)
      let refresh =
        previous.colorScheme != environment.colorScheme
        || previous.colorSchemeContrast != environment.colorSchemeContrast
        || previous.omnigentTheme != environment.omnigentTheme
        || previous.dynamicTypeSize != environment.dynamicTypeSize
        || previous.legibilityWeight != environment.legibilityWeight
        || previous.layoutDirection != environment.layoutDirection
        || previous.displayScale != environment.displayScale
      let switched = sections?.sessionID != next.sessionID
      let canOpen = environment.conversationActions.openSession != nil
      guard
        detailChange || refresh || sections != next
          || canOpen != (previous.conversationActions.openSession != nil)
      else { return }
      if switched { expanded.removeAll() }
      sections = next
      display(next, refresh: refresh, reset: switched, detailChange: detailChange)
    }

    private func display(
      _ sections: SessionInspectorSections, refresh: Bool = false, reset: Bool = false,
      detailChange: Bool = false
    ) {
      var next = MobileSessionRows(
        sections, expanded: expanded,
        canOpen: context.environment.conversationActions.openSession != nil)
      expanded = expanded.filter { next.content[$0]?.selectable == true }
      let previous = content
      content = next.content
      if reset {
        source.applySnapshotUsingReloadData(next.snapshot)
        tableView.setContentOffset(
          CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
        return
      }
      let changed = content.keys.filter { id in
        guard previous[id] != nil else { return false }
        if detailChange, case .detail = content[id] { return true }
        return refresh || previous[id] != content[id]
      }
      next.snapshot.reconfigureItems(changed)
      source.apply(next.snapshot, animatingDifferences: false)
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt path: IndexPath) -> Bool
    {
      guard let id = source.itemIdentifier(for: path) else { return false }
      return content[id]?.selectable == true
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: false)
      guard let sections, let id = source.itemIdentifier(for: path), let row = content[id],
        row.selectable
      else { return }
      switch row {
      case .child(let child, _):
        if let session = child.sessionId {
          context.environment.conversationActions.openSession?(session)
        }
      case .resource, .history:
        expanded.formSymmetricDifference([id])
        display(sections)
      default: break
      }
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let id = source.itemIdentifier(for: path), case .file(let file) = content[id] else {
        return nil
      }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        UIMenu(children: [
          UIAction(
            title: String(localized: "Copy Path"), image: UIImage(systemName: "doc.on.doc")
          ) { _ in Pasteboard.copy(file.path) }
        ])
      }
    }
  }
#endif
