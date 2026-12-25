import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Combines the workspace inspector panel and active document viewer.
public struct WorkspaceBrowserView: WorkspaceScreen {
  let model: WorkspaceBrowserModel, actions: WorkspaceActions
  /// Creates a workspace browser screen.
  public init(model: WorkspaceBrowserModel, actions: WorkspaceActions = .none) { (self.model, self.actions) = (model, actions) }
  /// Creates the native browser.
  public func makeView() -> NativeView { makeBoundView(WorkspaceBrowserPane(frame: .zero)) }
  /// Updates an existing browser in place.
  public func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: WorkspaceBrowserPane.self, context: context) { $0.show(self) } }
}
private final class WorkspaceBrowserPane: WorkspaceSurface {
  private let panel = WorkspacePage(frame: .zero), document = WorkspacePage(frame: .zero), divider = WorkspaceRule()
  private var browser: WorkspaceBrowserModel?, showsDocument = false
  func show(_ next: WorkspaceBrowserView) {
    (browser, showsDocument) = (next.model, next.model.document != nil)
    panel.show(WorkspacePanel(model: next.model, actions: next.actions), context: context)
    document.show(WorkspaceDocumentView(model: next.model, actions: next.actions), context: context)
    updateBackButton(for: next.model)
  }
  override func placeContents() {
    guard bounds.width > 0, !placeCompactIfNeeded() else { return }
    display(divider, when: true)
    let width = max(0, bounds.width - 321)
    position(document, leading: 0, top: 0, width: width, height: bounds.height)
    position(divider, leading: width, top: 0, width: 1, height: bounds.height)
    position(panel, leading: width + 1, top: 0, width: 320, height: bounds.height)
  }
  #if os(macOS)
    private let back = WorkspaceButton("Back", symbol: "chevron.backward", id: "workspace.panel.back")
    private func updateBackButton(for model: WorkspaceBrowserModel) {
      back.isEnabled = context.isEnabled
      back.invoke = { [weak model] in model?.close() }
    }
    private func placeCompactIfNeeded() -> Bool {
      let compact = bounds.width < 640
      display(panel, when: !compact || !showsDocument)
      display(document, when: !compact || showsDocument)
      display(back, when: compact && showsDocument)
      guard compact else { return false }
      divider.removeFromSuperview()
      if showsDocument {
        position(back, leading: 8, top: 4, width: 84, height: 24)
        document.place(x: 0, y: 32, width: bounds.width, height: bounds.height - 32)
      } else { panel.place(in: bounds) }
      return true
    }
  #else
    private final class NavigationDelegate: NSObject, UINavigationControllerDelegate {
      var onPopToRoot: (@MainActor () -> Void)?
      weak var rootController: UIViewController?
      func navigationController(_ nav: UINavigationController, didShow controller: UIViewController, animated: Bool) {
        if controller === rootController, nav.topViewController === rootController { onPopToRoot?() }
      }
    }
    private var navigation: UINavigationController?
    private let navigationDelegate = NavigationDelegate(), panelController = UIViewController(), documentController = UIViewController()
    private func updateBackButton(for model: WorkspaceBrowserModel) {}
    private func placeCompactIfNeeded() -> Bool {
      if isCompactSizeClass {
        showNavigation()
        return true
      }
      removeNavigation()
      display([panel, document], when: true)
      return false
    }
    override func attached(_ visible: Bool) { if visible { requestLayout() } else { removeNavigation() } }
    private func showNavigation() {
      guard window != nil else { return }
      if navigation == nil {
        divider.removeFromSuperview()
        for (controller, page) in [(panelController, panel), (documentController, document)] {
          controller.view.backgroundColor = .systemBackground
          controller.view.pinToSafeArea(page)
        }
        panelController.title = "Workspace"
        let nav = UINavigationController(rootViewController: panelController)
        navigationDelegate.rootController = panelController
        navigationDelegate.onPopToRoot = { [weak self] in
          guard let self, showsDocument else { return }
          showsDocument = false
          browser?.close()
        }
        (navigation, nav.delegate) = (nav, navigationDelegate)
        attachChildController(nav)
      }
      guard let navigation else { return }
      navigation.view.place(in: bounds)
      if showsDocument, navigation.topViewController !== documentController { navigation.pushViewController(documentController, animated: WorkspaceTheme.animates) }
      else if !showsDocument, navigation.topViewController === documentController { navigation.popToRootViewController(animated: WorkspaceTheme.animates) }
    }
    private func removeNavigation() {
      guard let navigation else { return }
      navigation.delegate = nil
      detachChildController(navigation)
      for page in [panel, document] {
        page.removeFromSuperview()
        page.translatesAutoresizingMaskIntoConstraints = true
      }
      self.navigation = nil
    }
  #endif
}
/// Inspector panel hosting the Files, Search, and Changes workspace tabs.
public struct WorkspacePanel: WorkspaceScreen {
  fileprivate let model: WorkspaceBrowserModel, actions: WorkspaceActions
  /// Creates a workspace panel screen.
  public init(model: WorkspaceBrowserModel, actions: WorkspaceActions = .none) { (self.model, self.actions) = (model, actions) }
  /// Creates the native panel.
  public func makeView() -> NativeView { makeBoundView(WorkspacePanelPane(frame: .zero)) }
  /// Updates an existing panel in place.
  public func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: WorkspacePanelPane.self, context: context) { $0.show(self) } }
}
private final class WorkspacePanelPane: WorkspaceSurface {
  private let tabs = WorkspaceSegments(label: "Panel", id: "workspace.panel.tabs"), page = WorkspacePage(frame: .zero), divider = WorkspaceRule()
  private var model: WorkspaceBrowserModel?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([tabs, divider, page])
    tabs.choose = { [weak self] in self?.choose(WorkspaceTab.allCases[$0]) }
  }
  private func choose(_ tab: WorkspaceTab) {
    guard context.isEnabled else { return }
    model?.tab = tab
    refresh()
  }
  func show(_ next: WorkspacePanel) {
    let model = next.model, cases = WorkspaceTab.allCases
    self.model = model
    tabs.show(cases.map(\.title), selected: cases.firstIndex(of: model.tab) ?? 0)
    tabs.isEnabled = context.isEnabled
    tabs.setSegmentSymbols(cases.map(\.symbol))
    let screen: any WorkspaceScreen = switch model.tab {
      case .files: FileTreeView(model: model.tree, source: model.source, actions: next.actions)
      case .search: ContentSearchPanel(model: model.search, source: model.source, actions: next.actions) { match in Task { await model.open(.file(path: match.path, line: match.line)) } }
      case .changes: ChangedFilesList(model: model.changes, source: model.source, actions: next.actions) { file in Task { await model.open(.diff(path: file.path)) } }
      }
    page.show(screen, context: context)
  }
  override var workspaceKeyBindings: [WorkspaceKeyBinding] {
    guard context.isEnabled else { return [] }
    return [WorkspaceKeyBinding("f", shift: true, title: "Search File Contents", handleOnMac: true) { [weak self] in self?.choose(.search) }]
      + WorkspaceTab.allCases.enumerated().map { index, tab in WorkspaceKeyBinding(String(index + 1), option: true, title: tab.title, handleOnMac: true) { [weak self] in self?.choose(tab) } }
  }
  override func placeContents() {
    let size = tabs.intrinsicContentSize, width = min(max(0, bounds.width - 16), size.width), top = size.height + 16
    tabs.place(x: floor((bounds.width - width) / 2), y: 8, width: width, height: size.height)
    divider.place(x: 0, y: top, width: bounds.width, height: 1)
    page.place(x: 0, y: top + 1, width: bounds.width, height: bounds.height - top - 1)
  }
}
final class WorkspaceComparisonPicker: WorkspaceSurface {
  private let menuButton = WorkspaceMenuButton(), popover = WorkspacePopover()
  private let reload = WorkspaceButton("Refresh Changes", symbol: "arrow.clockwise", iconOnly: true)
  private var model: ChangesModel?
  var height: CGFloat { max(platformValue(mac: 32, touch: 44), menuButton.intrinsicContentSize.height + 10) }
  override init(frame: CGRect) {
    super.init(frame: frame)
    menuButton.identify("workspace.changes.comparison")
    menuButton.commands = { [weak self] in self?.commands() ?? [] }
    addSubviews([menuButton, reload])
  }
  func show(_ model: ChangesModel, context: NativeViewContext) {
    if self.model !== model { popover.closeAnimated() }
    self.model = model
    use(context)
    menuButton.show(model.choice.title, symbol: "arrow.triangle.branch", help: model.snapshot?.title ?? "Choose a Git comparison")
    setEnabled([menuButton, reload])
    reload.invoke = { Task { await model.reload() } }
  }
  private func commands() -> [WorkspaceCommand] {
    guard let model else { return [] }
    let presets: [WorkspaceComparisonChoice] = model.features.branchPoint ? [.automatic, .workingCopy, .branchPoint] : [.automatic, .workingCopy]
    return presets.map { choice in WorkspaceCommand(title: choice.title, isSelected: model.choice == choice) { Task { await model.choose(choice) } } } + (model.features.revisions ? [
      WorkspaceCommand(title: "Last Commit") { Task { await model.choose(.revisions(base: "HEAD~1", head: "HEAD")) } },
      WorkspaceCommand(title: "Custom Comparison…") { [weak self] in self?.compare(model) },
    ] : [])
  }
  private func compare(_ model: ChangesModel) {
    let form = RevisionForm(model: model) { [weak self] in self?.popover.closeAnimated() }
    form.use(context)
    popover.presentAnimated(form, size: form.preferredSize, from: menuButton)
  }
  override func attached(_ visible: Bool) { if !visible { popover.closeAnimated() } }
  override func placeContents() {
    let span = min(height, bounds.width / 3), menu = max(0, min(menuButton.intrinsicContentSize.width + 12, bounds.width - span - 20))
    position(menuButton, leading: 9, top: 5, width: menu, height: height - 10)
    position(reload, leading: bounds.width - span - 4, top: 0, width: span, height: height)
  }
}
final class RevisionForm: WorkspaceSurface {
  private let model: ChangesModel, close: () -> Void
  private let title = WorkspaceLabel("Compare Revisions", style: .heading), baseLabel = WorkspaceLabel("Base"), headLabel = WorkspaceLabel("Head")
  private let base = WorkspaceInput("Branch, tag or commit", id: "workspace.revision.base", label: "Base")
  private let head = WorkspaceInput("Working Copy", id: "workspace.revision.head", label: "Head")
  private let baseMenu = WorkspaceMenuButton(), headMenu = WorkspaceMenuButton(), issue = WorkspaceLabel(style: .caption, secondary: true)
  private let cancel = WorkspaceButton("Cancel", role: .cancel), compare = WorkspaceButton("Compare", role: .primary, id: "workspace.revision.compare")
  private var branches: [WorkspaceRevision] = [], commits: [WorkspaceRevision] = [], fetch: Task<Void, Never>?
  private var rowHeight: CGFloat { max(platformValue(mac: 26, touch: 44), base.intrinsicContentSize.height) }
  var preferredSize: CGSize { CGSize(width: 390, height: 104 + title.intrinsicContentSize.height + 3 * rowHeight) }
  init(model: ChangesModel, close: @escaping () -> Void) {
    (self.model, self.close) = (model, close)
    super.init(frame: .zero)
    (base.value, head.value) = (model.choice.base ?? "", model.choice.head)
    base.changed = { [weak self] _ in self?.validate() }
    cancel.invoke = { [weak self] in self?.close() }
    compare.invoke = { [weak self] in self?.choose() }
    for field in [base, head] { (field.escaped, field.submitted) = (close, { [weak self] in self?.choose() }) }
    for (menu, label, isHead) in [(baseMenu, "Choose base revision", false), (headMenu, "Choose head revision", true)] {
      menu.show(label, symbol: "list.bullet", iconOnly: true)
      menu.commands = { [weak self] in self?.commands(forHead: isHead) ?? [] }
    }
    addSubviews([title, baseLabel, base, headLabel, head, issue, cancel, compare])
    validate()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  private func validate() { compare.isEnabled = !base.value.trimmed.isEmpty }
  private func choose() {
    let trimmed = base.value.trimmed
    guard !trimmed.isEmpty else { return }
    let choice = WorkspaceComparisonChoice.revisions(base: trimmed, head: head.value.trimmed)
    close()
    Task { [model] in await model.choose(choice) }
  }
  override func attached(_ visible: Bool) {
    fetch?.cancel()
    guard visible else { return }
    fetch = Task { [weak self, model] in
      do throws(WorkspaceFailure) {
        for (enabled, isCommits) in [(model.features.refs, false), (model.features.commits, true)] where enabled {
          let loaded = try await model.suggestions(commits: isCommits)
          guard !Task.isCancelled else { return }
          if isCommits { self?.commits = loaded } else { self?.branches = loaded }
          self?.updateMenus()
        }
      } catch {
        guard !Task.isCancelled else { return }
        self?.issue.value = error.message
        self?.requestLayout()
      }
    }
  }
  private func updateMenus() {
    display([baseMenu, headMenu], when: !branches.isEmpty || !commits.isEmpty)
    requestLayout()
  }
  private func commands(forHead: Bool) -> [WorkspaceCommand] {
    func pick(_ title: String, value: String, group: String? = nil) -> WorkspaceCommand {
      WorkspaceCommand(title: title, group: group) { [weak self] in
        if forHead { self?.head.value = value } else { self?.base.value = value }
        self?.validate()
      }
    }
    return (forHead ? [pick("Working Copy", value: "")] : [])
      + branches.map { pick($0.revision, value: $0.revision, group: "Branches and Tags") }
      + commits.map { pick("\($0.revision.prefix(8))  \($0.subject)", value: $0.revision, group: "Commits") }
  }
  override func placeContents() {
    let (width, row) = (max(0, bounds.width - 28), rowHeight), heading = title.height(for: width)
    position(title, leading: 14, top: 14, width: width, height: heading)
    var top = 24 + heading, edge = width + 14
    let label = min(width / 3, max(baseLabel.intrinsicContentSize.width, headLabel.intrinsicContentSize.width))
    let option: CGFloat = branches.isEmpty && commits.isEmpty ? 0 : row
    for (name, field, menu) in [(baseLabel, base, baseMenu), (headLabel, head, headMenu)] {
      position(name, leading: 14, top: top, width: label, height: row)
      position(field, leading: 22 + label, top: top, width: width - label - option - 8, height: row)
      position(menu, leading: 14 + width - option, top: top, width: option, height: row)
      top += row + 10
    }
    let textHeight = min(issue.height(for: width), max(0, bounds.height - top - row - 22))
    position(issue, leading: 14, top: top, width: width, height: textHeight)
    top += textHeight + 8
    for button in [compare, cancel] {
      let span = min(width / 2 - 4, button.intrinsicContentSize.width + 10)
      edge -= span
      position(button, leading: edge, top: top, width: span, height: row)
      edge -= 8
    }
  }
}
/// Whether a managed sandbox can currently serve workspace lists.
public enum WorkspaceListSandbox: Sendable {
  /// Reads can proceed.
  case available
  /// Sending a message wakes the sandbox.
  case asleep
  /// The sandbox is connecting its runner.
  case starting
  func showsHint(loaded: Bool, failure: WorkspaceFailure?) -> Bool { self != .available && !loaded && (failure == nil || failure?.kind == .runnerOffline) }
}
final class WorkspaceListLoader {
  private weak var model: AnyObject?
  private var sandbox: WorkspaceListSandbox?, task: Task<Void, Never>?
  func update(_ next: WorkspaceListSandbox, model: AnyObject, load: @escaping @MainActor (Bool) async -> Void) {
    guard sandbox != next || self.model !== model else { return }
    let resumed = self.model === model && sandbox != nil && sandbox != .available
    task?.cancel()
    (self.model, sandbox) = (model, next)
    if next == .available { task = Task { if !Task.isCancelled { await load(resumed) } } }
  }
  func cancel() {
    task?.cancel()
    (sandbox, task) = (nil, nil)
  }
}
extension WorkspaceStatus {
  func sandbox(_ state: WorkspaceListSandbox) {
    switch state {
    case .starting:
      if platformValue(mac: true, touch: false) { show("Starting sandbox…", detail: "Files will load when it’s back online.", inline: true) }
      else { loading("Starting sandbox…") }
    case .asleep:
      show(platformValue(mac: "Sandbox is offline", touch: "Sandbox Is Asleep"), symbol: platformValue(mac: "icloud.slash", touch: "powersleep"),
        detail: platformValue(mac: "Send a message in the chat to start it again.", touch: "Send a message in the chat to wake the sandbox."),
        inline: platformValue(mac: true, touch: false))
    case .available: break
    }
  }
}
class WorkspaceDocumentHeader: WorkspaceSurface {
  private let symbol = WorkspaceSymbol(), title = WorkspaceLabel(style: .heading, lines: 1), controls = WorkspaceControlRow(frame: .zero)
  private let path = NativeSelectableText(font: .preferredFont(forTextStyle: .caption1), secondary: true)
  private var subtitle: NativeView?
  override init(frame: CGRect) {
    super.init(frame: frame)
    title.font = .preferredFont(forTextStyle: .headline)
    path.setLineLimit(1, lineBreakMode: .byTruncatingHead)
    controls.trailing = true
    addSubviews([symbol, title, path, controls])
  }
  func configure(symbol: String, name: String, path: String, subtitle: NativeView? = nil, actions: [NativeView], context: NativeViewContext) {
    use(context)
    self.symbol.show(symbol: symbol)
    (title.value, self.path.text, self.path.alignment) = (name, path, rtl ? .right : .left)
    title.align(rtl ? .right : .left)
    if self.subtitle !== subtitle {
      self.path.isHidden = subtitle != nil
      installChild(&self.subtitle, subtitle)
    }
    controls.use(context)
    controls.show(actions)
  }
  override func placeContents() { _ = arrange(width: bounds.width, place: true) }
  func arrange(width: CGFloat, place: Bool) -> CGFloat {
    let available = max(0, width - 24), titleSize = title.intrinsicContentSize
    let detail = subtitle?.intrinsicContentSize ?? path.preferredSize(in: .init(width: 10_000, height: 1_000))
    let (titleHeight, detailHeight) = (ceil(titleSize.height), ceil(detail.height)), height = titleHeight + 1 + detailHeight
    let inline = 24 + ceil(max(titleSize.width, detail.width)) + 16 + min(available, controls.preferredWidth) <= available
    let pair = barPairLayout(available: available, trailing: controls, stacked: !inline, leadingHeight: height, gap: 6, topPad: 8)
    let textWidth = max(0, available - 24 - (inline ? pair.trailingWidth + 16 : 0))
    if place {
      position(symbol, leading: 12, top: pair.leadingTop, width: 16, height: height)
      position(title, leading: 36, top: pair.leadingTop, width: textWidth, height: titleHeight)
      position(subtitle ?? path, leading: 36, top: pair.leadingTop + titleHeight + 1, width: textWidth, height: detailHeight)
      position(controls, leading: width - 12 - pair.trailingWidth, top: pair.trailingTop, width: pair.trailingWidth, height: pair.trailingHeight)
    }
    return pair.total + 16
  }
}
final class FileHeader: WorkspaceDocumentHeader {
  var choose: ((FileViewMode) -> Void)?, toggle: (() -> Void)?
  private lazy var crumbs = WorkspaceFileBreadcrumbs(frame: .zero)
  private let modeControl = WorkspaceSegments(label: "View", id: "workspace.viewer.mode")
  private let comments = WorkspaceButton("Comments", symbol: "text.bubble", id: "workspace.review.comments")
  private let menuButton = WorkspaceMenuButton(), details = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private var modes: [FileViewMode] = [], pathMenu: PathMenu?, link: RepositoryFileLink?, lookup: Task<Void, Never>?, visible = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    comments.invoke = { [weak self] in self?.toggle?() }
    modeControl.choose = { [weak self] in if let self, modes.indices.contains($0) { choose?(modes[$0]) } }
    menuButton.show("File actions", symbol: "ellipsis.circle", iconOnly: true)
    menuButton.commands = { [weak self] in self?.commands() ?? [] }
    comments.setBorderless(toggle: true)
    comments.setMacCaptionFont()
  }
  func show(_ next: FileViewerView, mode: FileViewMode, commentsVisible: Bool, table: Bool, context: NativeViewContext) {
    let (path, name) = (next.file.path, WorkspacePaths.name(of: next.file.path))
    let changed = pathMenu?.source !== next.source || pathMenu?.path != path
    pathMenu = PathMenu(path: path, source: next.source, actions: next.actions)
    if changed { loadLink() }
    var buttons: [NativeView] = []
    if let review = next.review, next.file.takesComments, !table, review.canComment || !review.comments.isEmpty {
      let count = review.openComments.count
      comments.rename(count > 0 ? String(count) : "Comments")
      comments.toggle(commentsVisible)
      comments.identify("workspace.review.comments", label: "Comments, \(count) open")
      comments.setHelp(commentsVisible ? "Hide comments" : "Show comments")
      buttons.append(comments)
    }
    modes = next.modes
    if modes.count > 1 {
      resetMode(mode)
      buttons.append(modeControl)
    } else {
      details.value = next.details
      buttons.append(details)
    }
    setEnabled([comments, modeControl, menuButton], context.isEnabled)
    buttons.append(menuButton)
    var subtitle: NativeView?
    if let browser = next.browser, case .file(let current, _) = browser.document, current == path {
      crumbs.show(browser, path: path, context: context)
      subtitle = crumbs
    }
    configure(symbol: FileIcons.symbol(forName: name), name: name, path: path, subtitle: subtitle, actions: buttons, context: context)
  }
  func resetMode(_ mode: FileViewMode) { modeControl.show(modes.map(\.title), selected: modes.firstIndex(of: mode) ?? 0) }
  override func attached(_ visible: Bool) {
    self.visible = visible
    loadLink()
  }
  private func loadLink() {
    lookup?.cancel()
    (lookup, link) = (nil, nil)
    guard visible, let pathMenu else { return }
    lookup = Task { [weak self] in
      let link = await pathMenu.source.repositoryLink(for: pathMenu.path)
      if !Task.isCancelled { self?.link = link }
    }
  }
  private func commands() -> [WorkspaceCommand] {
    var items = pathMenu?.menuItems ?? []
    let (title, symbol) = ("Open in GitHub", "arrow.up.right.square")
    switch link {
    case .available(let url): items.append(WorkspaceCommand(title: title, symbol: symbol) { [open = context.openURL] in open(url) })
    case .unavailable(let reason): items.append(WorkspaceCommand(title: title, symbol: symbol, isEnabled: false, help: reason) {})
    case nil: break
    }
    return items
  }
}
extension NativeView {
  func display(_ views: [NativeView], when visible: Bool) { for view in views { display(view, when: visible) } }
  func remove(_ views: [NativeView]) { for view in views { view.removeFromSuperview() } }
  func hideAccessibility(_ views: [NativeView]) { for view in views { view.configureAccessibility(isElement: false) } }
  func addHiddenChildren(_ views: [NativeView]) {
    hideAccessibility(views)
    addSubviews(views)
  }
  func reuseChild<Child: NativeView>(_ slot: inout Child?, make: () -> Child) -> Child {
    let child = slot ?? make()
    installChild(&slot, child)
    return child
  }
  func reuseChild<Child: NativeView>(_ slot: inout NativeView?, make: () -> Child) -> Child {
    let child = slot as? Child ?? make()
    installChild(&slot, child)
    return child
  }
  func stackRow(_ view: NativeView, top: inout CGFloat, width: CGFloat, height: CGFloat? = nil, gap: CGFloat = 0) {
    let rowHeight = height ?? (view as? any NativeMeasuring)?.preferredSize(in: .init(width: width)).height ?? view.contentSizeThatFits(width: width).height
    view.place(x: 0, y: top, width: width, height: rowHeight)
    top += rowHeight + gap
  }
  #if os(iOS)
    func pinToSafeArea(_ child: UIView) {
      addSubview(child)
      child.translatesAutoresizingMaskIntoConstraints = false
      let guide = safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        child.topAnchor.constraint(equalTo: guide.topAnchor), child.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        child.trailingAnchor.constraint(equalTo: guide.trailingAnchor), child.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
      ])
    }
  #endif
}
extension WorkspaceSurface {
  func setEnabled(_ controls: [NativeControl], _ enabled: Bool? = nil) {
    let flag = enabled ?? context.isEnabled
    for control in controls { control.isEnabled = flag }
  }
  func measuredHeight(width: CGFloat) -> CGFloat { preferredSize(in: .init(width: width)).height }
  func placePinned(viewport: CGFloat, in rect: CGRect) {
    let width = min(viewport, rect.width)
    place(x: rtl ? rect.width - width : 0, y: 0, width: width, height: rect.height)
  }
  func barPairLayout(available: CGFloat, trailing: WorkspaceControlRow, stacked: Bool, leadingHeight: CGFloat, gap: CGFloat, topPad: CGFloat = 6) -> (trailingWidth: CGFloat, trailingHeight: CGFloat, total: CGFloat, leadingTop: CGFloat, trailingTop: CGFloat) {
    let trailingWidth = min(available, trailing.preferredWidth), trailingHeight = trailing.height(for: trailingWidth)
    let total = stacked ? leadingHeight + gap + trailingHeight : max(leadingHeight, trailingHeight)
    return (trailingWidth, trailingHeight, total,
      topPad + (stacked ? 0 : floor((total - leadingHeight) / 2)),
      topPad + (stacked ? total - trailingHeight : floor((total - trailingHeight) / 2)))
  }
}
extension NativeListView {
  func configureSingleSelection(id: String, label: String, activation: NativeListActivationPolicy = .singleClick) {
    (selectionMode, activationPolicy, allowsInnerControlFocus, preserveScrollAnchor) = (.single(allowsEmpty: true), activation, true, true)
    tableView.configureAccessibility(id: id, label: label)
  }
}
extension NativeButton {
  func setLabel(_ title: String, symbol: String) {
    rename(title)
    setSymbol(symbol)
  }
}
extension NativePopover {
  func closeAnimated() { close(animated: WorkspaceTheme.animates) }
  func presentAnimated(_ view: NativeView, size: CGSize, from anchor: NativeView, dismiss: (@MainActor () -> Void)? = nil) {
    present(view, size: size, from: anchor, animated: WorkspaceTheme.animates, dismiss: dismiss)
  }
}
extension NativeLabel { func lineHeight(minimum: CGFloat) -> CGFloat { max(minimum, ceil(font?.lineHeight ?? minimum)) } }
extension String { nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
func prefixSums(starting: CGFloat = 0, _ values: [CGFloat], spacing: CGFloat = 0) -> [CGFloat] {
  var edges: [CGFloat] = [starting], total = starting
  edges.reserveCapacity(values.count + 1)
  for value in values {
    total += value + spacing
    edges.append(total)
  }
  return edges
}
