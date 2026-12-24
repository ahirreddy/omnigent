import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The whole browser: the document beside the panel, as an inspector would place it on a Mac.
/// On a compact width the panel fills the screen and the document is pushed on top.
public struct WorkspaceBrowserView: WorkspaceScreen {
  let model: WorkspaceBrowserModel
  let actions: WorkspaceActions

  /// A browser.
  /// - Parameters:
  ///   - model: The browser state.
  ///   - actions: Host hooks.
  public init(model: WorkspaceBrowserModel, actions: WorkspaceActions = .none) {
    self.model = model
    self.actions = actions
  }

  /// Creates the native browser.
  public func makeView() -> NativeView {
    let pane = WorkspaceBrowserPane(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing browser in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? WorkspaceBrowserPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

private final class WorkspaceBrowserPane: WorkspaceSurface {
  private let panel = WorkspacePage(frame: .zero)
  private let document = WorkspacePage(frame: .zero)
  private let divider = WorkspaceRule()
  private var browser: WorkspaceBrowserModel?
  private var showsDocument = false
  #if os(macOS)
    private let back = WorkspaceButton(
      "Back", symbol: "chevron.backward", id: "workspace.panel.back")
  #else
    private var navigation: UINavigationController?
    private let panelController = UIViewController()
    private let documentController = UIViewController()
  #endif

  func show(_ next: WorkspaceBrowserView) {
    browser = next.model
    showsDocument = next.model.document != nil
    panel.show(WorkspacePanel(model: next.model, actions: next.actions), context: context)
    document.show(WorkspaceDocumentView(model: next.model, actions: next.actions), context: context)
    #if os(macOS)
      back.invoke = { [weak model = next.model] in model?.close() }
      back.isEnabled = context.isEnabled
    #endif
  }

  override func placeContents() {
    guard bounds.width > 0 else { return }
    #if os(macOS)
      let compact = bounds.width < 640
      display(panel, when: !compact || !showsDocument)
      display(document, when: !compact || showsDocument)
      display(back, when: compact && showsDocument)
      if compact {
        divider.removeFromSuperview()
        if showsDocument {
          position(back, leading: 8, top: 4, width: 84, height: 24)
          document.place(x: 0, y: 32, width: bounds.width, height: bounds.height - 32)
        } else {
          panel.place(in: bounds)
        }
        return
      }
    #else
      if traitCollection.horizontalSizeClass == .compact {
        showNavigation()
        return
      }
      removeNavigation()
      display(panel, when: true)
      display(document, when: true)
    #endif
    display(divider, when: true)
    let width = max(0, bounds.width - 321)
    position(document, leading: 0, top: 0, width: width, height: bounds.height)
    position(divider, leading: width, top: 0, width: 1, height: bounds.height)
    position(panel, leading: width + 1, top: 0, width: 320, height: bounds.height)
  }

  #if os(iOS)
    override func attached(_ visible: Bool) {
      if !visible { removeNavigation() } else { requestLayout() }
    }

    private func showNavigation() {
      guard window != nil else { return }
      if navigation == nil {
        divider.removeFromSuperview()
        for (controller, page) in [(panelController, panel), (documentController, document)] {
          controller.view.backgroundColor = .systemBackground
          controller.view.addSubview(page)
          page.translatesAutoresizingMaskIntoConstraints = false
          let guide = controller.view.safeAreaLayoutGuide
          NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: guide.topAnchor),
            page.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
          ])
        }
        panelController.title = "Workspace"
        let navigation = UINavigationController(rootViewController: panelController)
        self.navigation = navigation
        attach(navigation)
        navigation.delegate = self
      }
      guard let navigation else { return }
      navigation.view.place(in: bounds)
      if showsDocument, navigation.topViewController !== documentController {
        navigation.pushViewController(documentController, animated: WorkspaceTheme.animates)
      } else if !showsDocument, navigation.topViewController === documentController {
        navigation.popToRootViewController(animated: WorkspaceTheme.animates)
      }
    }

    private func removeNavigation() {
      guard let navigation else { return }
      navigation.delegate = nil
      detach(navigation)
      for page in [panel, document] {
        page.removeFromSuperview()
        page.translatesAutoresizingMaskIntoConstraints = true
      }
      self.navigation = nil
    }
  #endif
}

#if os(iOS)
  extension WorkspaceBrowserPane: UINavigationControllerDelegate {
    func navigationController(
      _ navigationController: UINavigationController,
      didShow viewController: UIViewController, animated: Bool
    ) {
      if viewController === panelController,
        navigationController.topViewController === panelController, showsDocument
      {
        showsDocument = false
        browser?.close()
      }
    }
  }
#endif

// MARK: - Workspace Panel

/// The inspector panel: Files, Search and Changes tabs in a column narrow enough for an
/// inspector (about 280 to 360 points). Opening something sets the browser's document, which
/// `WorkspaceDocumentView` shows.
public struct WorkspacePanel: WorkspaceScreen {
  fileprivate let model: WorkspaceBrowserModel
  fileprivate let actions: WorkspaceActions

  /// A panel.
  /// - Parameters:
  ///   - model: The browser state.
  ///   - actions: Host hooks.
  public init(model: WorkspaceBrowserModel, actions: WorkspaceActions = .none) {
    self.model = model
    self.actions = actions
  }

  /// Creates the native panel.
  public func makeView() -> NativeView {
    let pane = WorkspacePanelPane(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing panel in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? WorkspacePanelPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

private final class WorkspacePanelPane: WorkspaceSurface {
  private let tabs = WorkspaceSegments(label: "Panel", id: "workspace.panel.tabs")
  private let page = WorkspacePage(frame: .zero)
  private let divider = WorkspaceRule()
  private var model: WorkspaceBrowserModel?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(tabs)
    addSubview(divider)
    addSubview(page)
    tabs.choose = { [weak self] index in self?.choose(WorkspaceTab.allCases[index]) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private func choose(_ tab: WorkspaceTab) {
    guard context.isEnabled else { return }
    model?.tab = tab
    refresh()
  }

  func show(_ next: WorkspacePanel) {
    let model = next.model
    self.model = model
    let cases = WorkspaceTab.allCases
    tabs.show(cases.map(\.title), selected: cases.firstIndex(of: model.tab) ?? 0)
    tabs.isEnabled = context.isEnabled
    #if os(macOS)
      for (index, tab) in cases.enumerated() {
        tabs.setImage(
          NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil),
          forSegment: index)
      }
    #endif
    let screen: any WorkspaceScreen
    switch model.tab {
    case .files:
      screen = FileTreeView(model: model.tree, source: model.source, actions: next.actions)
    case .search:
      screen = ContentSearchPanel(model: model.search, source: model.source, actions: next.actions)
      { match in
        Task { await model.open(.file(path: match.path, line: match.line)) }
      }
    case .changes:
      screen = ChangedFilesList(
        model: model.changes, source: model.source, actions: next.actions
      ) { file in
        Task { await model.open(.diff(path: file.path)) }
      }
    }
    page.show(screen, context: context)
  }

  override func placeContents() {
    let size = tabs.intrinsicContentSize
    let width = min(max(0, bounds.width - 16), size.width)
    tabs.place(x: floor((bounds.width - width) / 2), y: 8, width: width, height: size.height)
    let top = size.height + 16
    divider.place(x: 0, y: top, width: bounds.width, height: 1)
    page.place(x: 0, y: top + 1, width: bounds.width, height: bounds.height - top - 1)
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard context.isEnabled, !isHiddenOrHasHiddenAncestor,
        let key = event.charactersIgnoringModifiers?.lowercased()
      else { return super.performKeyEquivalent(with: event) }
      let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
      if flags == [.command, .shift], key == "f" {
        choose(.search)
        return true
      }
      if flags == [.command, .option], let index = Int(key),
        WorkspaceTab.allCases.indices.contains(index - 1)
      {
        choose(WorkspaceTab.allCases[index - 1])
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    override var keyCommands: [UIKeyCommand] {
      guard context.isEnabled else { return [] }
      let search = UIKeyCommand(
        input: "f", modifierFlags: [.command, .shift],
        action: #selector(selectTab(_:)))
      search.discoverabilityTitle = "Search File Contents"
      return [search]
        + WorkspaceTab.allCases.enumerated().map { index, tab in
          let key = UIKeyCommand(
            input: String(index + 1), modifierFlags: [.command, .alternate],
            action: #selector(selectTab(_:)))
          key.discoverabilityTitle = tab.title
          return key
        }
    }

    @objc private func selectTab(_ command: UIKeyCommand) {
      if command.input == "f" {
        choose(.search)
      } else if let index = command.input.flatMap(Int.init),
        WorkspaceTab.allCases.indices.contains(index - 1)
      {
        choose(WorkspaceTab.allCases[index - 1])
      }
    }
  #endif
}

// MARK: - Comparison Picker

/// Revision choices shared by the docked rail and its popover.
final class WorkspaceComparisonPicker: WorkspaceSurface {
  private let menuButton = WorkspaceMenuButton()
  private let reload = WorkspaceButton("Refresh Changes", symbol: "arrow.clockwise", iconOnly: true)
  private let popover = WorkspacePopover()
  private var model: ChangesModel?

  override init(frame: CGRect) {
    super.init(frame: frame)
    menuButton.identify("workspace.changes.comparison")
    menuButton.commands = { [weak self] in self?.commands() ?? [] }
    addSubview(menuButton)
    addSubview(reload)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ model: ChangesModel, context: NativeViewContext) {
    if self.model !== model { popover.close(animated: WorkspaceTheme.animates) }
    self.model = model
    use(context)
    menuButton.show(
      model.choice.title, symbol: "arrow.triangle.branch",
      help: model.snapshot?.title ?? "Choose a Git comparison")
    menuButton.isEnabled = context.isEnabled
    reload.isEnabled = context.isEnabled
    reload.invoke = { Task { await model.reload() } }
  }

  private func commands() -> [WorkspaceCommand] {
    guard let model else { return [] }
    let presets: [WorkspaceComparisonChoice] =
      model.features.branchPoint
      ? [.automatic, .workingCopy, .branchPoint] : [.automatic, .workingCopy]
    var commands = presets.map { choice in
      WorkspaceCommand(title: choice.title, selected: model.choice == choice) {
        Task { await model.choose(choice) }
      }
    }
    if model.features.revisions {
      commands.append(
        WorkspaceCommand(title: "Last Commit") {
          Task { await model.choose(.revisions(base: "HEAD~1", head: "HEAD")) }
        })
      commands.append(
        WorkspaceCommand(title: "Custom Comparison…") { [weak self] in self?.compare(model) })
    }
    return commands
  }

  private func compare(_ model: ChangesModel) {
    let form = RevisionForm(model: model) { [weak self] in
      self?.popover.close(animated: WorkspaceTheme.animates)
    }
    form.use(context)
    popover.present(
      form, size: form.preferredSize, from: menuButton, animated: WorkspaceTheme.animates)
  }

  override func attached(_ visible: Bool) {
    if !visible { popover.close(animated: WorkspaceTheme.animates) }
  }

  var height: CGFloat {
    #if os(macOS)
      max(32, menuButton.intrinsicContentSize.height + 10)
    #else
      max(44, menuButton.intrinsicContentSize.height + 10)
    #endif
  }

  override func placeContents() {
    let span = min(height, bounds.width / 3)
    let menu = max(0, min(menuButton.intrinsicContentSize.width + 12, bounds.width - span - 20))
    position(menuButton, leading: 9, top: 5, width: menu, height: height - 10)
    position(reload, leading: bounds.width - span - 4, top: 0, width: span, height: height)
  }
}

final class RevisionForm: WorkspaceSurface {
  private let model: ChangesModel
  private let close: () -> Void
  private let title = WorkspaceLabel("Compare Revisions", style: .heading)
  private let baseLabel = WorkspaceLabel("Base")
  private let headLabel = WorkspaceLabel("Head")
  private let base = WorkspaceInput(
    "Branch, tag or commit", id: "workspace.revision.base", label: "Base")
  private let head = WorkspaceInput("Working Copy", id: "workspace.revision.head", label: "Head")
  private let baseMenu = WorkspaceMenuButton()
  private let headMenu = WorkspaceMenuButton()
  private let issue = WorkspaceLabel(style: .caption, secondary: true)
  private let cancel = WorkspaceButton("Cancel")
  private let compare = WorkspaceButton("Compare", id: "workspace.revision.compare")
  private var branches: [WorkspaceRevision] = []
  private var commits: [WorkspaceRevision] = []
  private var fetch: Task<Void, Never>?

  init(model: ChangesModel, close: @escaping () -> Void) {
    self.model = model
    self.close = close
    super.init(frame: .zero)
    base.value = model.choice.base ?? ""
    head.value = model.choice.head
    base.changed = { [weak self] _ in self?.validate() }
    cancel.invoke = { [weak self] in self?.close() }
    compare.invoke = { [weak self] in self?.choose() }
    #if os(macOS)
      cancel.keyEquivalent = "\u{1b}"
      compare.keyEquivalent = "\r"
    #endif
    for field in [base, head] {
      field.escaped = close
      field.submitted = { [weak self] in self?.choose() }
    }
    baseMenu.show("Choose base revision", symbol: "list.bullet", iconOnly: true)
    headMenu.show("Choose head revision", symbol: "list.bullet", iconOnly: true)
    baseMenu.commands = { [weak self] in self?.commands(forHead: false) ?? [] }
    headMenu.commands = { [weak self] in self?.commands(forHead: true) ?? [] }
    for child in [title, baseLabel, base, headLabel, head, issue, cancel, compare] as [NativeView] {
      addSubview(child)
    }
    validate()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private var trimmedBase: String { base.value.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func validate() { compare.isEnabled = !trimmedBase.isEmpty }

  private func choose() {
    guard !trimmedBase.isEmpty else { return }
    let choice = WorkspaceComparisonChoice.revisions(
      base: trimmedBase, head: head.value.trimmingCharacters(in: .whitespacesAndNewlines))
    close()
    Task { [model] in await model.choose(choice) }
  }

  override func attached(_ visible: Bool) {
    fetch?.cancel()
    guard visible else { return }
    fetch = Task { [weak self, model] in
      do throws(WorkspaceFailure) {
        if model.features.refs {
          let refs = try await model.suggestions(commits: false)
          guard !Task.isCancelled else { return }
          self?.branches = refs
          self?.updateMenus()
        }
        if model.features.commits {
          let commits = try await model.suggestions(commits: true)
          guard !Task.isCancelled else { return }
          self?.commits = commits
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
    let available = !branches.isEmpty || !commits.isEmpty
    display(baseMenu, when: available)
    display(headMenu, when: available)
    requestLayout()
  }

  private func commands(forHead: Bool) -> [WorkspaceCommand] {
    func pick(_ title: String, value: String, group: String? = nil) -> WorkspaceCommand {
      WorkspaceCommand(title: title, group: group) { [weak self] in
        if forHead { self?.head.value = value } else { self?.base.value = value }
        self?.validate()
      }
    }
    var items = forHead ? [pick("Working Copy", value: "")] : []
    items += branches.map { pick($0.revision, value: $0.revision, group: "Branches and Tags") }
    items += commits.map {
      pick("\($0.revision.prefix(8))  \($0.subject)", value: $0.revision, group: "Commits")
    }
    return items
  }

  private var rowHeight: CGFloat {
    #if os(macOS)
      max(26, base.intrinsicContentSize.height)
    #else
      max(44, base.intrinsicContentSize.height)
    #endif
  }

  var preferredSize: CGSize {
    CGSize(width: 390, height: 104 + title.intrinsicContentSize.height + 3 * rowHeight)
  }

  override func placeContents() {
    let width = max(0, bounds.width - 28)
    let row = rowHeight
    let heading = title.height(for: width)
    position(title, leading: 14, top: 14, width: width, height: heading)
    var top = 24 + heading
    let label = min(
      width / 3, max(baseLabel.intrinsicContentSize.width, headLabel.intrinsicContentSize.width))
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
    var edge = width + 14
    for button in [compare, cancel] {
      let span = min(width / 2 - 4, button.intrinsicContentSize.width + 10)
      edge -= span
      position(button, leading: edge, top: top, width: span, height: row)
      edge -= 8
    }
  }
}

// MARK: - List Sandbox

/// Whether a managed sandbox can currently serve workspace lists.
public enum WorkspaceListSandbox: Sendable {
  /// Reads can proceed.
  case available
  /// Sending a message wakes the sandbox.
  case asleep
  /// The sandbox is connecting its runner.
  case starting

  func showsHint(loaded: Bool, failure: WorkspaceFailure?) -> Bool {
    self != .available && !loaded && (failure == nil || failure?.kind == .runnerOffline)
  }
}

/// Starts a single list read per appearance and supersedes reads from a previous runner.
final class WorkspaceListLoader {
  private weak var model: AnyObject?
  private var sandbox: WorkspaceListSandbox?
  private var task: Task<Void, Never>?

  func update(
    _ next: WorkspaceListSandbox, model: AnyObject, load: @escaping @MainActor (Bool) async -> Void
  ) {
    guard sandbox != next || self.model !== model else { return }
    let resumed = self.model === model && sandbox != nil && sandbox != .available
    task?.cancel()
    self.model = model
    sandbox = next
    if next == .available {
      task = Task {
        guard !Task.isCancelled else { return }
        await load(resumed)
      }
    }
  }

  func cancel() {
    sandbox = nil
    task?.cancel()
    task = nil
  }
}

extension WorkspaceStatus {
  func sandbox(_ state: WorkspaceListSandbox) {
    switch state {
    #if os(macOS)
      case .starting:
        show("Starting sandbox…", detail: "Files will load when it’s back online.", inline: true)
      case .asleep:
        show(
          "Sandbox is offline", symbol: "icloud.slash",
          detail: "Send a message in the chat to start it again.", inline: true)
    #else
      case .starting: loading("Starting sandbox…")
      case .asleep:
        show(
          "Sandbox Is Asleep", symbol: "powersleep",
          detail: "Send a message in the chat to wake the sandbox.")
    #endif
    case .available: break
    }
  }
}

// MARK: - Document Headers

/// Name and selectable path with document controls alongside, or underneath at narrow widths.
class WorkspaceDocumentHeader: WorkspaceSurface {
  private let symbol = WorkspaceSymbol()
  private let title = WorkspaceLabel(style: .heading, lines: 1)
  private let controls = WorkspaceControlRow(frame: .zero)
  private var subtitle: NativeView?
  #if os(macOS)
    private let path = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  #else
    private let path = UITextView()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      title.font = .preferredFont(forTextStyle: .headline)
      path.font = .preferredFont(forTextStyle: .caption1)
      path.lineBreakMode = .byTruncatingHead
      path.isSelectable = true
    #else
      path.font = .preferredFont(forTextStyle: .caption1)
      path.adjustsFontForContentSizeCategory = true
      path.textColor = .secondaryLabel
      path.backgroundColor = .clear
      path.textContainer.maximumNumberOfLines = 1
      path.textContainer.lineBreakMode = .byTruncatingHead
      path.textContainerInset = .zero
      path.textContainer.lineFragmentPadding = 0
      path.isEditable = false
      path.isSelectable = true
      path.isScrollEnabled = false
    #endif
    controls.trailing = true
    for child in [symbol, title, path, controls] as [NativeView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func configure(
    symbol: String, name: String, path: String, subtitle: NativeView? = nil,
    actions: [NativeView], context: NativeViewContext
  ) {
    use(context)
    self.symbol.show(symbol: symbol)
    title.value = name
    title.align(rtl ? .right : .left)
    #if os(macOS)
      self.path.value = path
      self.path.align(rtl ? .right : .left)
    #else
      if self.path.text != path { self.path.text = path }
      self.path.textAlignment = rtl ? .right : .left
    #endif
    if self.subtitle !== subtitle {
      self.subtitle?.removeFromSuperview()
      self.subtitle = subtitle
      self.path.isHidden = subtitle != nil
      if let subtitle { addSubview(subtitle) }
    }
    controls.use(context)
    controls.show(actions)
  }

  override func placeContents() { _ = arrange(width: bounds.width, place: true) }

  func arrange(width: CGFloat, place: Bool) -> CGFloat {
    let available = max(0, width - 24)
    let titleSize = title.intrinsicContentSize
    #if os(macOS)
      let pathSize = path.intrinsicContentSize
    #else
      let pathSize = path.sizeThatFits(CGSize(width: 10_000, height: 1_000))
    #endif
    let detail = subtitle?.intrinsicContentSize ?? pathSize
    let titleHeight = ceil(titleSize.height)
    let height = titleHeight + 1 + ceil(detail.height)
    let natural = 24 + ceil(max(titleSize.width, detail.width))
    let strip = min(available, controls.preferredWidth)
    let buttons = controls.height(for: strip)
    let inline = natural + 16 + strip <= available
    let textWidth = max(0, available - 24 - (inline ? strip + 16 : 0))
    let combined = inline ? max(buttons, height) : height + 6 + buttons
    if place {
      let top = 8 + (inline ? floor((combined - height) / 2) : 0)
      position(symbol, leading: 12, top: top, width: 16, height: height)
      position(title, leading: 36, top: top, width: textWidth, height: titleHeight)
      position(
        subtitle ?? path, leading: 36, top: top + titleHeight + 1, width: textWidth,
        height: ceil(detail.height))
      position(
        controls, leading: width - 12 - strip,
        top: 8 + (inline ? floor((combined - buttons) / 2) : height + 6), width: strip,
        height: buttons)
    }
    return combined + 16
  }
}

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
