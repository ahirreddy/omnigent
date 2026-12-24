import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The open document: a file viewer or a diff viewer, with loading and failure states.
public struct WorkspaceDocumentView: WorkspaceScreen {
  let model: WorkspaceBrowserModel
  let actions: WorkspaceActions
  private let defaults: UserDefaults

  /// A document view.
  /// - Parameters:
  ///   - model: The browser state.
  ///   - actions: Host hooks.
  ///   - defaults: Storage for the viewer's mode and comment visibility.
  public init(
    model: WorkspaceBrowserModel, actions: WorkspaceActions = .none,
    defaults: UserDefaults = .standard
  ) {
    self.model = model
    self.actions = actions
    self.defaults = defaults
  }

  /// Creates the native document browser.
  public func makeView() -> NativeView {
    let pane = WorkspaceDocumentBrowser(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing document browser in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? WorkspaceDocumentBrowser else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
  func showDocument(in page: WorkspacePage, context: NativeViewContext) {
    guard let document = model.document else {
      page.status(context).show(
        "No File Selected", symbol: "doc.text.magnifyingglass",
        detail: "Choose a file, a search result or a changed file.")
      return
    }
    if document.path.hasPrefix("/"), !model.source.canBrowseHost {
      page.status(context).show(
        "Owner access required", symbol: "lock",
        detail: "Only the session owner can view files outside the working folder.")
      return
    }
    switch document {
    case .file(_, let line):
      switch model.file {
      case .idle, .loading: page.status(context).loading("Loading file…")
      case .failed(let failure): page.status(context).failure(failure, retry: reopen)
      case .loaded(let file):
        var screen = FileViewerView(
          file: file, line: line, source: model.source, actions: actions,
          editor: actions.canEdit ? model.editors[file.path] : nil, review: review(for: file),
          linkedCommentID: model.linkedCommentID)
        screen.browser = model
        screen.defaults = defaults
        page.show(screen, path: file.path, context: context)
      }
    case .diff:
      switch model.diff {
      case .idle, .loading: page.status(context).loading("Loading changes…")
      case .failed(let failure): page.status(context).failure(failure, retry: reopen)
      case .loaded(let diff):
        page.show(
          DiffViewerView(diff: diff, source: model.source, actions: actions),
          path: diff.path, context: context)
      }
    }
  }

  private func reopen() {
    guard let document = model.document else { return }
    let commentID = model.linkedCommentID
    Task { await model.open(document, commentID: commentID) }
  }

  /// Comments, and handing spans to the agent through the host's hooks.
  private func review(for file: WorkspaceFile) -> FileReviewContext? {
    guard
      actions.canEdit || actions.mention != nil || actions.ask != nil || actions.commentLink != nil
        || model.linkedCommentID != nil
    else { return nil }
    let model = model
    let mention = actions.mention
    let ask = actions.ask
    let path = file.path
    var review = FileReviewContext(
      comments: model.comments[file.path]?.value ?? [], canComment: actions.canEdit,
      add: { body, span throws(WorkspaceFailure) in try await model.addComment(body, on: span) },
      reveal: { line in model.reveal(line: line) },
      attach: mention.map { mention in { span in mention(span.reference) } },
      ask: ask)
    if let id = model.linkedCommentID {
      switch model.comments[path] {
      case .loaded(let rows) where !rows.contains(where: { $0.id == id }):
        review.linkedCommentNotice = "This comment is no longer available."
      case .failed(let failure): review.linkedCommentNotice = failure.message
      default: break
      }
    }
    review.commentLink = actions.commentLink.map { make in { id in make(path, id) } }
    guard actions.canEdit else { return review }
    review.update = { comment, body, open throws(WorkspaceFailure) in
      try await model.updateComment(comment.id, on: path, body: body, open: open)
    }
    review.delete = { comment throws(WorkspaceFailure) in
      try await model.deleteComment(comment.id, on: path)
    }
    review.sendAll = { () throws(WorkspaceFailure) in try await model.sendOpenComments(on: path) }
    return review
  }
}

// MARK: - Document Browser

/// The browsing rail docks beside the document on wide screens and opens in a popover otherwise.
final class WorkspaceDocumentBrowser: WorkspaceSurface {
  private let filesDocked = StoredPreference("workspace.filesTreeDocked", default: true)
  private let changesDocked = StoredPreference("workspace.changedFilesDocked", default: true)
  private let page = WorkspacePage(frame: .zero)
  private let rail = WorkspacePage(frame: .zero)
  private let popover = WorkspacePopover()
  private let rule = WorkspaceRule()
  private let sidebar = WorkspaceButton(
    "Files tree", symbol: "sidebar.leading",
    id: "workspace.document.sidebar", iconOnly: true)
  private let back = WorkspaceButton(
    "Back", symbol: "chevron.backward",
    id: "workspace.document.back", iconOnly: true)
  private let forward = WorkspaceButton(
    "Forward", symbol: "chevron.forward",
    id: "workspace.document.forward", iconOnly: true)
  private let alternate = WorkspaceButton(
    "Show Changes", symbol: "plus.forwardslash.minus",
    id: "workspace.document.alternate", iconOnly: true)
  private var model: WorkspaceDocumentView?
  private var wide = false
  private var docked = false
  private var active = false
  private var prompting = false
  private var showsPopover = false
  private var showsDiff = false
  #if os(macOS)
    private let split = NSSplitView()
    private var railWidth: CGFloat = 240
  #else
    private let divider = WorkspaceRule()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      split.isVertical = true
      split.dividerStyle = .thin
      split.delegate = self
      split.addArrangedSubview(page)
      addSubview(split)
    #else
      addSubview(page)
    #endif
    sidebar.invoke = { [weak self] in self?.toggleRail() }
    back.invoke = { [weak self] in self?.navigate(forward: false) }
    forward.invoke = { [weak self] in self?.navigate(forward: true) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ next: WorkspaceDocumentView) {
    let diff = next.showsDiff
    if showsDiff != diff || model?.model !== next.model || next.model.document == nil {
      popover.close(animated: WorkspaceTheme.animates)
    }
    model = next
    showsDiff = diff
    next.showDocument(in: page, context: context)
    updateToolbar(next)
    setDocked(wide && shouldDock && next.model.document != nil)
    if docked || showsPopover { showRail(next) }
    presentPendingQuestion()
  }

  override func attached(_ visible: Bool) {
    active = visible
    if visible { presentPendingQuestion() } else { popover.close(animated: WorkspaceTheme.animates) }
  }

  private var shouldDock: Bool { showsDiff ? changesDocked.value : filesDocked.value }

  private func navigate(forward: Bool) {
    guard let browser = model?.model else { return }
    Task { await browser.moveFileHistory(forward: forward) }
  }

  private func updateToolbar(_ next: WorkspaceDocumentView) {
    let browser = next.model
    let hasDocument = browser.document != nil
    display(rule, when: hasDocument)
    display(sidebar, when: hasDocument)
    display(back, when: hasDocument && !showsDiff)
    display(forward, when: hasDocument && !showsDiff)
    let destination = next.alternate
    display(alternate, when: destination != nil)
    guard hasDocument else { return }
    let label = showsDiff ? "Changed files" : "Files tree"
    sidebar.rename(label)
    sidebar.isEnabled = context.isEnabled
    let help = ((wide && shouldDock) || showsPopover ? "Hide " : "Show ") + label.lowercased()
    #if os(macOS)
      sidebar.toolTip = help
    #else
      sidebar.accessibilityHint = help
    #endif
    back.isEnabled = context.isEnabled && browser.currentFileVisits?.canGoBack == true
    forward.isEnabled = context.isEnabled && browser.currentFileVisits?.canGoForward == true
    alternate.isEnabled = context.isEnabled
    alternate.rename(showsDiff ? "View File" : "Show Changes")
    alternate.setSymbol(showsDiff ? "doc" : "plus.forwardslash.minus")
    alternate.invoke = {
      if let destination { Task { await browser.open(destination) } }
    }
  }

  private func toggleRail() {
    guard let next = model else { return }
    if wide {
      if showsDiff { changesDocked.value.toggle() } else { filesDocked.value.toggle() }
      refresh()
    } else if showsPopover {
      popover.close(animated: WorkspaceTheme.animates)
    } else {
      showRail(next)
      showsPopover = true
      updateToolbar(next)
      popover.present(
        rail, size: CGSize(width: 320, height: 400), from: sidebar, animated: WorkspaceTheme.animates
      ) { [weak self] in
        self?.showsPopover = false
        self?.refresh()
      }
    }
  }

  private func showRail(_ next: WorkspaceDocumentView) {
    let browser = next.model
    let screen: any WorkspaceScreen
    if showsDiff {
      screen = ChangedFilesList(
        model: browser.changes, source: browser.source, actions: next.actions
      ) { [weak self] file in
        self?.popover.close(animated: WorkspaceTheme.animates)
        Task { await browser.open(.diff(path: file.path)) }
      }
    } else {
      screen = FileTreeView(
        model: browser.tree, source: browser.source, actions: next.actions
      ) { [weak self] entry in
        self?.popover.close(animated: WorkspaceTheme.animates)
        Task { await browser.chooseFile(entry.path) }
      }
    }
    rail.show(screen, context: context)
  }

  private func setDocked(_ visible: Bool) {
    guard visible != docked else { return }
    docked = visible
    #if os(macOS)
      if visible {
        split.insertArrangedSubview(rail, at: 0)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setPosition(railWidth, ofDividerAt: 0)
      } else {
        railWidth = min(390, max(175, rail.frame.width))
        split.removeArrangedSubview(rail)
        rail.removeFromSuperview()
      }
    #else
      display(rail, when: visible)
      display(divider, when: visible)
    #endif
  }

  override func placeContents() {
    let hasDocument = model?.model.document != nil
    #if os(macOS)
      let edge: CGFloat = 26
    #else
      let edge: CGFloat = 40
    #endif
    let top = hasDocument ? edge + 11 : 0
    let width = bounds.width
    let height = max(0, bounds.height - top)
    if hasDocument {
      for (index, control) in [sidebar, back, forward].enumerated() {
        position(
          control, leading: 12 + CGFloat(index) * (edge + 6), top: 5, width: edge, height: edge)
      }
      position(alternate, leading: width - edge - 12, top: 5, width: edge, height: edge)
      rule.place(x: 0, y: top - 1, width: width, height: 1)
    }
    #if os(macOS)
      split.place(x: 0, y: top, width: width, height: height)
    #endif
    if wide != (width >= 720) {
      wide = width >= 720
      if wide { popover.close() }
      refresh()
    }
    #if os(iOS)
      let leading: CGFloat = docked ? 241 : 0
      if docked {
        position(rail, leading: 0, top: top, width: 240, height: height)
        position(divider, leading: 240, top: top, width: 1, height: height)
      }
      position(page, leading: leading, top: top, width: width - leading, height: height)
    #endif
  }

  private func presentPendingQuestion() {
    guard active, !prompting, let browser = model?.model else { return }
    let prompt: WorkspaceSavePrompt
    if let request = browser.closeRequest {
      prompt = WorkspaceSavePrompt(request, browser: browser)
    } else if let visit = browser.pendingFileVisit {
      prompt = WorkspaceSavePrompt(visit, browser: browser)
    } else {
      return
    }
    prompting = true
    let presented = askToSave(prompt.title, message: prompt.message) { [weak self] response in
      Task {
        await prompt.complete(response)
        self?.prompting = false
        self?.presentPendingQuestion()
      }
    }
    if !presented { prompting = false }
  }
}

#if os(macOS)
  extension WorkspaceDocumentBrowser: NSSplitViewDelegate {
    func splitView(
      _ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
      ofSubviewAt dividerIndex: Int
    ) -> CGFloat { 175 }

    func splitView(
      _ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
      ofSubviewAt dividerIndex: Int
    ) -> CGFloat { 390 }
  }
#endif

extension WorkspaceDocumentView {
  fileprivate var showsDiff: Bool {
    if case .diff = model.document { return true }
    return false
  }

  fileprivate var alternate: WorkspaceDocument? {
    if showsDiff {
      guard let diff = model.diff.value else { return nil }
      let path = model.changes.snapshot?.workingCopy == false ? model.document?.path : diff.newPath
      return path.map { .file(path: $0, line: nil) }
    }
    guard let path = model.document?.path, !path.hasPrefix("/"),
      SpreadsheetFormat.of(path: path) == nil
    else { return nil }
    return .diff(path: path)
  }
}

// MARK: - File Breadcrumbs

/// Each path component opens a tree with that item selected beside its siblings.
final class WorkspaceFileBreadcrumbs: WorkspaceSurface {
  private let strip = NativeScrollPane(content: NativeLayoutView(frame: .zero), axis: .horizontal)
  private let popover = WorkspacePopover()
  private var reveal: Task<Void, Never>?
  private var items: [(String, WorkspaceButton)] = []
  private var components: [NativeView] = []
  private var browser: WorkspaceBrowserModel?
  private var path = ""

  static func segments(_ path: String) -> [String] {
    var prefix = path.hasPrefix("/") ? "/" : ""
    return path.split(separator: "/").map { name in
      prefix = prefix.isEmpty || prefix == "/" ? prefix + name : "\(prefix)/\(name)"
      return prefix
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(strip)
    strip.alignsToEnd = true
    identify("workspace.breadcrumbs", label: "File path")
    #if os(macOS)
      strip.scrollView.hasHorizontalScroller = false
    #else
      strip.scrollView.showsHorizontalScrollIndicator = false
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func attached(_ visible: Bool) {
    if !visible { popover.close(animated: WorkspaceTheme.animates) }
  }

  func show(_ model: WorkspaceBrowserModel, path: String, context: NativeViewContext) {
    use(context)
    strip.use(context)
    if browser !== model || self.path != path {
      popover.close(animated: WorkspaceTheme.animates)
      browser = model
      self.path = path
      for view in components { view.removeFromSuperview() }
      components = []
      items = []
      for segment in Self.segments(path) { add(segment) }
    }
    for (segment, button) in items {
      button.isEnabled = context.isEnabled
      #if os(macOS)
        let menu = NSMenu()
        for command in commands(segment) {
          menu.addItem(WorkspaceMenuItem(title: command.title, perform: command.perform))
        }
        button.menu = menu
      #endif
    }
    invalidateIntrinsicContentSize()
  }

  private func add(_ segment: String) {
    if segment.contains("/") {
      let chevron = WorkspaceSymbol()
      chevron.show(symbol: "chevron.forward")
      strip.content.addSubview(chevron)
      components.append(chevron)
    }
    let name = WorkspacePaths.name(of: segment)
    let button = WorkspaceButton(name, id: "workspace.breadcrumb." + segment)
    button.invoke = { [weak self, weak button] in
      guard let button else { return }
      self?.open(segment, from: button)
    }
    let help = "Show items beside " + name
    #if os(macOS)
      button.toolTip = help
      button.isBordered = false
      button.font = .preferredFont(forTextStyle: .caption1)
      button.contentTintColor = .secondaryLabelColor
    #else
      button.accessibilityHint = help
      button.configuration?.contentInsets = .zero
      button.configuration?.titleTextAttributesTransformer =
        UIConfigurationTextAttributesTransformer { input in
          var attributes = input
          attributes.font = .preferredFont(forTextStyle: .caption1)
          return attributes
        }
      button.addInteraction(UIContextMenuInteraction(delegate: self))
    #endif
    items.append((segment, button))
    components.append(button)
    strip.content.addSubview(button)
  }

  private func commands(_ segment: String) -> [WorkspaceCommand] {
    let title = segment.hasPrefix("/") ? "Copy Path" : "Copy Relative Path"
    var commands = [WorkspaceCommand(title: title) { Pasteboard.copy(segment) }]
    if let browser, segment != path && segment != browser.tree.root {
      commands.append(
        WorkspaceCommand(title: "Show Folder as Tree Root") {
          Task { await browser.tree.showFolder(segment) }
        })
    }
    return commands
  }

  private func open(_ segment: String, from button: WorkspaceButton) {
    guard let browser else { return }
    let tree = FileTreeModel(source: browser.source, root: WorkspacePaths.directory(of: segment))
    let menu = FileTreeView(
      model: tree, source: browser.source, actions: .none
    ) { [weak self] entry in
      self?.popover.close(animated: WorkspaceTheme.animates)
      Task { await browser.chooseFile(entry.path) }
    }
    popover.present(
      menu.makeView(in: context), size: CGSize(width: 320, height: 360),
      from: button, animated: WorkspaceTheme.animates
    ) { [weak self] in
      self?.reveal?.cancel()
      self?.reveal = nil
    }
    reveal = Task { await tree.reveal(segment) }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = components.reduce(CGFloat(0)) { $0 + itemWidth($1) + 3 }
    let height = items.map { $0.1.intrinsicContentSize.height }.max() ?? 0
    return CGSize(width: max(0, width - 3), height: max(16, ceil(height)))
  }

  private func itemWidth(_ view: NativeView) -> CGFloat {
    view is WorkspaceButton ? ceil(view.intrinsicContentSize.width) : 9
  }

  override func placeContents() {
    let contentWidth = max(bounds.width, intrinsicContentSize.width)
    strip.documentWidth = contentWidth
    strip.place(in: bounds)
    var left: CGFloat = 0
    for view in components {
      let width = itemWidth(view)
      view.place(
        x: rtl ? contentWidth - left - width : left,
        y: 0, width: width, height: bounds.height)
      left += width + 3
    }
  }
}

#if os(iOS)
  extension WorkspaceFileBreadcrumbs: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction,
      configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let (segment, _) = items.first(where: { $0.1 === interaction.view }) else { return nil }
      let actions = commands(segment)
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        UIMenu(
          children: actions.map { command in
            UIAction(title: command.title) { _ in command.perform() }
          })
      }
    }
  }
#endif
