import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Without a workspace, use the same changed-file rows as Session Info.
struct ChangedFilesFallback {
  let state: ConversationViewState

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let pane = NativeSlot(frame: .zero)
    update(pane, in: context)
    return pane
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let pane = view as? NativeSlot else { return }
    let files = state.sections.filter { $0.id.hasPrefix("files-") }.flatMap(
      SectionReading.changedFiles)
    if files.isEmpty {
      pane.content = inspectorEmpty("No changes", symbol: "plus.forwardslash.minus", in: context)
      return
    }
    #if os(macOS)
      if let scroll = pane.content as? NSScrollView,
        let table = scroll.documentView as? MacSessionFileTable
      {
        table.show(files)
      } else {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let table = MacSessionFileTable()
        table.autoresizingMask = [.width]
        scroll.documentView = table
        table.show(files)
        pane.content = scroll
      }
    #else
      let rows = FileList(files: files)
      if let list = pane.content as? BoundControl<FileList> {
        list.apply(rows, in: context)
      } else {
        pane.content = rows.makeView(in: context)
      }
    #endif
  }
}

#if os(iOS)
  private struct FileList: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = FileTable
    let files: [SectionReading.ChangedFile]

    func makeControl(context: Context) -> FileTable { FileTable(style: .plain) }

    func refresh(_ table: FileTable, context: Context) {
      _ = table.styleContext.update(context.environment, wrapsCode: false, setCodeWrap: { _ in })
      guard files != table.files else { return }
      table.files = files
      table.tableView.reloadData()
    }
  }

  private final class FileTable: UITableViewController {
    var files: [SectionReading.ChangedFile] = []
    let styleContext = MobileSessionContext()

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "info")
      tableView.allowsSelection = false
      tableView.accessibilityLabel = "Changed Files"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      files.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
      -> UITableViewCell
    {
      MobileSessionRows.Content.file(files[indexPath.row])
        .cell(in: tableView, at: indexPath, context: styleContext)
    }
  }
#endif

/// Flat agent list for sessions without a full spawn tree.
struct AgentsPanel {
  let state: ConversationViewState
  let open: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let content = AgentRows(frame: .zero)
    content.show(self, in: context)
    return NativeScrollPane(content: content)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    ((view as? NativeScrollPane)?.content as? AgentRows)?.show(self, in: context)
  }
}

private final class AgentRows: NativeSlot {
  private let rows = NativeStack(insets: .init(Theme.Spacing.medium))
  private var hadParent = false
  private var links: [PressableContent] = []
  private var targets: [String] = []
  private var open: (@MainActor (String) -> Void)?

  func show(_ source: AgentsPanel, in context: NativeViewContext) {
    let state = source.state
    let parent = state.header.settings?.parentId.flatMap { $0 == state.header.id ? nil : $0 }
    open = source.open
    let children = SubagentGroup(state: state)?.children ?? []
    let ids = [parent].compactMap { $0 } + children.map(\.id)
    if content == nil || ids != targets || hadParent != (parent != nil) {
      hadParent = parent != nil
      targets = ids
      links = ids.map { id in
        PressableContent(NativeView(), label: "", in: context) { [weak self] in self?.open?(id) }
      }
      rows.reset()
      if parent == nil { rows.append(NativeSlot(frame: .zero).named("agents.main")) }
      for link in links { rows.append(link) }
      if children.isEmpty { rows.append(NativeSlot(frame: .zero)) }
      content = rows
    }
    if parent != nil, let first = links.first {
      first.content = mainRow("Parent session", symbol: "arrow.turn.left.up", in: context)
      first.button.describeContent("Parent session")
      first.button.identify("agents.parent")
      first.button.isEnabled = open != nil && context.isEnabled
    } else {
      (rows.subviews.first as? NativeSlot)?.content =
        mainRow(state.agentInfo?.name ?? "main", symbol: "cpu", in: context)
    }
    if children.isEmpty {
      (rows.subviews.last as? NativeSlot)?.content = contentLabel(
        "Sub-agents this session starts appear here.", font: context.font(.caption1),
        color: .secondaryText)
    }
    for (child, link) in zip(children, links.suffix(children.count)) {
      link.content = agentRow(child, in: context)
      link.button.identify("agents.child-\(child.id)")
      link.button.isEnabled = open != nil && context.isEnabled
      link.button.describeContent("\(child.title), \(child.statusLabel)")
      link.button.explain("Open \(child.title)")
    }
  }

  private func mainRow(_ name: String, symbol: String, in context: NativeViewContext) -> NativeView
  {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: Theme.Spacing.small))
    row.append(contentIcon(symbol))
    row.append(contentLabel(name, font: context.font(.callout, weight: .semibold)), share: 1)
    return row
  }

  private func agentRow(_ child: SubagentChild, in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        top: Theme.Spacing.small, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small),
      alignment: .start)
    let tile = AgentStatusTile(activity: child.status).makeView(in: context)
    tile.explain(child.statusLabel)
    row.append(tile)
    let heading = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    heading.append(contentLabel(child.title, font: context.font(.body), lines: 1), share: 1)
    if let agent = child.agent {
      heading.append(
        contentLabel(agent, font: context.font(.caption1), color: .secondaryText, lines: 1),
        share: 1)
    }
    let text = NativeStack(spacing: Theme.Spacing.tiny, views: [heading])
    if let line = child.error ?? child.activity ?? child.goal {
      let color: NativeColor =
        child.error == nil ? .secondaryText : Theme.failure.resolve(in: context)
      text.append(contentLabel(line, font: context.font(.caption1), color: color, lines: 2))
    }
    row.append(text, share: 1)
    if child.status == .done || child.status == .idle {
      #if os(macOS)
        row.alphaValue = 0.75
      #else
        row.alpha = 0.75
      #endif
    }
    return row
  }
}
