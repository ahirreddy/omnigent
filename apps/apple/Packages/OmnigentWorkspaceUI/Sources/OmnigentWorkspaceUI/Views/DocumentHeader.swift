import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class FileHeader: WorkspaceDocumentHeader {
  var choose: ((FileViewMode) -> Void)?
  var toggle: (() -> Void)?
  private lazy var crumbs = WorkspaceFileBreadcrumbs(frame: .zero)
  private let modeControl = WorkspaceSegments(label: "View", id: "workspace.viewer.mode")
  private let comments = WorkspaceButton(
    "Comments", symbol: "text.bubble",
    id: "workspace.review.comments")
  private let menuButton = WorkspaceMenuButton()
  private let details = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private var modes: [FileViewMode] = []
  private var pathMenu: PathMenu?
  private var link: RepositoryFileLink?
  private var lookup: Task<Void, Never>?
  private var visible = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    comments.invoke = { [weak self] in self?.toggle?() }
    modeControl.choose = { [weak self] index in
      guard let self, self.modes.indices.contains(index) else { return }
      self.choose?(self.modes[index])
    }
    menuButton.show("File actions", symbol: "ellipsis.circle", iconOnly: true)
    menuButton.commands = { [weak self] in self?.commands() ?? [] }
    #if os(macOS)
      comments.setButtonType(.toggle)
      comments.isBordered = false
      comments.font = .preferredFont(forTextStyle: .caption1)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ next: FileViewerView, mode: FileViewMode, commentsVisible: Bool,
    table: Bool, context: NativeViewContext
  ) {
    let path = next.file.path
    let name = WorkspacePaths.name(of: path)
    let changed = pathMenu?.source !== next.source || pathMenu?.path != path
    pathMenu = PathMenu(path: path, source: next.source, actions: next.actions)
    if changed { loadLink() }
    var buttons: [NativeView] = []
    if let review = next.review, next.file.takesComments, !table,
      review.canComment || !review.comments.isEmpty
    {
      showComments(count: review.openComments.count, visible: commentsVisible)
      comments.isEnabled = context.isEnabled
      buttons.append(comments)
    }
    modes = next.modes
    if modes.count > 1 {
      resetMode(mode)
      modeControl.isEnabled = context.isEnabled
      buttons.append(modeControl)
    } else {
      details.value = next.details
      buttons.append(details)
    }
    menuButton.isEnabled = context.isEnabled
    buttons.append(menuButton)
    var subtitle: NativeView?
    if let browser = next.browser, case .file(let current, _) = browser.document, current == path {
      crumbs.show(browser, path: path, context: context)
      subtitle = crumbs
    }
    configure(
      symbol: FileIcons.symbol(forName: name), name: name, path: path, subtitle: subtitle,
      actions: buttons, context: context)
  }

  func resetMode(_ mode: FileViewMode) {
    modeControl.show(modes.map(\.title), selected: modes.firstIndex(of: mode) ?? 0)
  }

  private func showComments(count: Int, visible: Bool) {
    comments.rename(count > 0 ? String(count) : "Comments")
    comments.toggle(visible)
    comments.identify("workspace.review.comments", label: "Comments, \(count) open")
    let help = visible ? "Hide comments" : "Show comments"
    #if os(macOS)
      comments.toolTip = help
    #else
      comments.accessibilityHint = help
    #endif
  }

  override func attached(_ visible: Bool) {
    self.visible = visible
    loadLink()
  }

  private func loadLink() {
    lookup?.cancel()
    lookup = nil
    link = nil
    guard visible, let pathMenu else { return }
    lookup = Task { [weak self] in
      let link = await pathMenu.source.repositoryLink(for: pathMenu.path)
      if !Task.isCancelled { self?.link = link }
    }
  }

  private func commands() -> [WorkspaceCommand] {
    var items = pathMenu?.commandGroups.flatMap { $0 } ?? []
    let title = "Open in GitHub"
    let symbol = "arrow.up.right.square"
    switch link {
    case .available(let url):
      items.append(
        WorkspaceCommand(title: title, symbol: symbol) { [open = context.openURL] in open(url) })
    case .unavailable(let reason):
      items.append(WorkspaceCommand(title: title, symbol: symbol, enabled: false, help: reason) {})
    case nil: break
    }
    return items
  }
}
