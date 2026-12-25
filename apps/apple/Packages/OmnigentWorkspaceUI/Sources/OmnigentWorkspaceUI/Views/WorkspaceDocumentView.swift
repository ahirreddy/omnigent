import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// The open document: a file viewer or a diff viewer, with loading and failure states.
public struct WorkspaceDocumentView: WorkspaceScreen {
  let model: WorkspaceBrowserModel, actions: WorkspaceActions
  private let defaults: UserDefaults
  /// Creates a workspace document view.
  public init(model: WorkspaceBrowserModel, actions: WorkspaceActions = .none, defaults: UserDefaults = .standard) { (self.model, self.actions, self.defaults) = (model, actions, defaults) }
  /// Creates the native document browser.
  public func makeView() -> NativeView { makeBoundView(WorkspaceDocumentBrowser(frame: .zero)) }
  /// Updates an existing document browser in place.
  public func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: WorkspaceDocumentBrowser.self, context: context) { $0.show(self) } }
  func showDocument(in page: WorkspacePage, context: NativeViewContext) {
    guard let document = model.document else {
      page.status(context).show("No File Selected", symbol: "doc.text.magnifyingglass", detail: "Choose a file, a search result or a changed file.")
      return
    }
    if document.path.hasPrefix("/"), !model.source.canBrowseHost {
      page.status(context).show("Owner access required", symbol: "lock", detail: "Only the session owner can view files outside the working folder.")
      return
    }
    switch document {
    case .file(_, let line):
      switch model.file {
      case .idle, .loading: page.status(context).loading("Loading file…")
      case .failed(let failure): page.status(context).failure(failure, retry: reopen)
      case .loaded(let file):
        var screen = FileViewerView(file: file, line: line, source: model.source, actions: actions,
          editor: actions.canEdit ? model.editors[file.path] : nil, review: review(for: file), linkedCommentID: model.linkedCommentID)
        (screen.browser, screen.defaults) = (model, defaults)
        page.show(screen, path: file.path, context: context)
      }
    case .diff:
      switch model.diff {
      case .idle, .loading: page.status(context).loading("Loading changes…")
      case .failed(let failure): page.status(context).failure(failure, retry: reopen)
      case .loaded(let diff): page.show(DiffViewerView(diff: diff, source: model.source, actions: actions), path: diff.path, context: context)
      }
    }
  }
  private func reopen() {
    guard let document = model.document else { return }
    let commentID = model.linkedCommentID
    Task { await model.open(document, commentID: commentID) }
  }
  private func review(for file: WorkspaceFile) -> FileReviewContext? {
    guard actions.canEdit || actions.mention != nil || actions.ask != nil || actions.commentLink != nil || model.linkedCommentID != nil else { return nil }
    let (model, path) = (model, file.path)
    var review = FileReviewContext(comments: model.comments[path]?.value ?? [], canComment: actions.canEdit,
      add: { body, span throws(WorkspaceFailure) in try await model.addComment(body, on: span) }, reveal: { model.reveal(line: $0) },
      attach: actions.mention.map { mention in { mention($0.reference) } }, ask: actions.ask)
    if let id = model.linkedCommentID {
      switch model.comments[path] {
      case .loaded(let rows) where !rows.contains(where: { $0.id == id }): review.linkedCommentNotice = "This comment is no longer available."
      case .failed(let failure): review.linkedCommentNotice = failure.message
      default: break
      }
    }
    if let make = actions.commentLink { review.commentLink = { make(path, $0) } }
    guard actions.canEdit else { return review }
    review.update = { comment, body, open throws(WorkspaceFailure) in try await model.updateComment(comment.id, on: path, body: body, open: open) }
    review.delete = { comment throws(WorkspaceFailure) in try await model.deleteComment(comment.id, on: path) }
    review.sendAll = { () throws(WorkspaceFailure) in try await model.sendOpenComments(on: path) }
    return review
  }
  fileprivate var showsDiff: Bool { if case .diff = model.document { true } else { false } }
  fileprivate var alternate: WorkspaceDocument? {
    if showsDiff {
      guard let diff = model.diff.value else { return nil }
      return (model.changes.snapshot?.workingCopy == false ? model.document?.path : diff.newPath).map { .file(path: $0, line: nil) }
    }
    guard let path = model.document?.path, !path.hasPrefix("/"), SpreadsheetFormat.of(path: path) == nil else { return nil }
    return .diff(path: path)
  }
}
private final class WorkspaceDocumentBrowser: WorkspaceSurface {
  private let filesDocked = StoredPreference("workspace.filesTreeDocked", default: true), changesDocked = StoredPreference("workspace.changedFilesDocked", default: true)
  private let page = WorkspacePage(frame: .zero), rail = WorkspacePage(frame: .zero), popover = WorkspacePopover(), rule = WorkspaceRule()
  private let sidebar = WorkspaceButton("Files tree", symbol: "sidebar.leading", id: "workspace.document.sidebar", iconOnly: true)
  private let back = WorkspaceButton("Back", symbol: "chevron.backward", id: "workspace.document.back", iconOnly: true)
  private let forward = WorkspaceButton("Forward", symbol: "chevron.forward", id: "workspace.document.forward", iconOnly: true)
  private let alternate = WorkspaceButton("Show Changes", symbol: "plus.forwardslash.minus", id: "workspace.document.alternate", iconOnly: true)
  private var model: WorkspaceDocumentView?, wide = false, docked = false, active = false, prompting = false, showsPopover = false, showsDiff = false
  private var shouldDock: Bool { showsDiff ? changesDocked.value : filesDocked.value }
  override init(frame: CGRect) {
    super.init(frame: frame)
    setupDocumentContainer()
    sidebar.invoke = { [weak self] in self?.toggleRail() }
    back.invoke = { [weak self] in self?.navigate(forward: false) }
    forward.invoke = { [weak self] in self?.navigate(forward: true) }
  }
  func show(_ next: WorkspaceDocumentView) {
    let diff = next.showsDiff
    if showsDiff != diff || model?.model !== next.model || next.model.document == nil { popover.closeAnimated() }
    (model, showsDiff) = (next, diff)
    next.showDocument(in: page, context: context)
    updateToolbar(next)
    setDocked(wide && shouldDock && next.model.document != nil)
    if docked || showsPopover { showRail(next) }
    presentPendingQuestion()
  }
  override func attached(_ visible: Bool) {
    active = visible
    if visible { presentPendingQuestion() } else { popover.closeAnimated() }
  }
  private func navigate(forward: Bool) { if let browser = model?.model { Task { await browser.moveFileHistory(forward: forward) } } }
  private func updateToolbar(_ next: WorkspaceDocumentView) {
    let (browser, destination) = (next.model, next.alternate), hasDocument = browser.document != nil
    display([rule, sidebar], when: hasDocument)
    display([back, forward], when: hasDocument && !showsDiff)
    display(alternate, when: destination != nil)
    guard hasDocument else { return }
    let label = showsDiff ? "Changed files" : "Files tree"
    sidebar.rename(label)
    sidebar.setHelp(((wide && shouldDock) || showsPopover ? "Hide " : "Show ") + label.lowercased())
    setEnabled([sidebar, alternate])
    (back.isEnabled, forward.isEnabled) = (context.isEnabled && browser.currentFileVisits?.canGoBack == true, context.isEnabled && browser.currentFileVisits?.canGoForward == true)
    alternate.setLabel(showsDiff ? "View File" : "Show Changes", symbol: showsDiff ? "doc" : "plus.forwardslash.minus")
    alternate.invoke = { if let destination { Task { await browser.open(destination) } } }
  }
  private func toggleRail() {
    guard let next = model else { return }
    if wide {
      if showsDiff { changesDocked.value.toggle() } else { filesDocked.value.toggle() }
      refresh()
    } else if showsPopover { popover.closeAnimated() }
    else {
      showRail(next)
      showsPopover = true
      updateToolbar(next)
      popover.presentAnimated(rail, size: CGSize(width: 320, height: 400), from: sidebar) { [weak self] in
        self?.showsPopover = false
        self?.refresh()
      }
    }
  }
  private func showRail(_ next: WorkspaceDocumentView) {
    let browser = next.model
    let screen: any WorkspaceScreen = showsDiff
      ? ChangedFilesList(model: browser.changes, source: browser.source, actions: next.actions) { [weak self] file in
        self?.popover.closeAnimated()
        Task { await browser.open(.diff(path: file.path)) }
      }
      : FileTreeView(model: browser.tree, source: browser.source, actions: next.actions) { [weak self] entry in
        self?.popover.closeAnimated()
        Task { await browser.chooseFile(entry.path) }
      }
    rail.show(screen, context: context)
  }
  private func setDocked(_ visible: Bool) {
    guard visible != docked else { return }
    docked = visible
    updateDockedRail(visible)
  }
  override func placeContents() {
    let hasDocument = model?.model.document != nil, edge: CGFloat = platformValue(mac: 26, touch: 40), (top, width) = (hasDocument ? edge + 11 : 0, bounds.width)
    if hasDocument {
      for (index, control) in [sidebar, back, forward].enumerated() { position(control, leading: 12 + CGFloat(index) * (edge + 6), top: 5, width: edge, height: edge) }
      position(alternate, leading: width - edge - 12, top: 5, width: edge, height: edge)
      rule.place(x: 0, y: top - 1, width: width, height: 1)
    }
    if wide != (width >= 720) {
      wide = width >= 720
      if wide { popover.close() }
      refresh()
    }
    placeDocumentArea(top: top, width: width, height: max(0, bounds.height - top))
  }
  #if os(macOS)
    private final class SplitLimitDelegate: NSObject, NSSplitViewDelegate {
      func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { 175 }
      func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { 390 }
    }
    private let split = NSSplitView(), splitDelegate = SplitLimitDelegate()
    private var railWidth: CGFloat = 240
    private func setupDocumentContainer() {
      (split.isVertical, split.dividerStyle, split.delegate) = (true, .thin, splitDelegate)
      split.addArrangedSubview(page)
      addSubview(split)
    }
    private func updateDockedRail(_ visible: Bool) {
      if visible {
        split.insertArrangedSubview(rail, at: 0)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setPosition(railWidth, ofDividerAt: 0)
      } else {
        railWidth = min(390, max(175, rail.frame.width))
        split.removeArrangedSubview(rail)
        rail.removeFromSuperview()
      }
    }
    private func placeDocumentArea(top: CGFloat, width: CGFloat, height: CGFloat) { split.place(x: 0, y: top, width: width, height: height) }
  #else
    private let divider = WorkspaceRule()
    private func setupDocumentContainer() { addSubview(page) }
    private func updateDockedRail(_ visible: Bool) { display([rail, divider], when: visible) }
    private func placeDocumentArea(top: CGFloat, width: CGFloat, height: CGFloat) {
      let leading: CGFloat = docked ? 241 : 0
      if docked {
        position(rail, leading: 0, top: top, width: 240, height: height)
        position(divider, leading: 240, top: top, width: 1, height: height)
      }
      position(page, leading: leading, top: top, width: width - leading, height: height)
    }
  #endif
  private func presentPendingQuestion() {
    guard active, !prompting, let browser = model?.model else { return }
    let prompt: WorkspaceSavePrompt
    if let request = browser.closeRequest { prompt = WorkspaceSavePrompt(request, browser: browser) }
    else if let visit = browser.pendingFileVisit { prompt = WorkspaceSavePrompt(visit, browser: browser) }
    else { return }
    prompting = true
    if !askToSave(prompt.title, message: prompt.message, answer: { [weak self] response in
      Task {
        await prompt.complete(response)
        self?.prompting = false
        self?.presentPendingQuestion()
      }
    }) { prompting = false }
  }
}
final class WorkspaceFileBreadcrumbs: WorkspaceSurface {
  private let strip = NativeScrollPane(content: NativeLayoutView(frame: .zero), axis: .horizontal), popover = WorkspacePopover()
  private var reveal: Task<Void, Never>?, items: [(String, WorkspaceButton)] = [], components: [NativeView] = []
  private var browser: WorkspaceBrowserModel?, path = ""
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
    strip.hideHorizontalScroller()
  }
  override func attached(_ visible: Bool) { if !visible { popover.closeAnimated() } }
  func show(_ model: WorkspaceBrowserModel, path: String, context: NativeViewContext) {
    use(context)
    strip.use(context)
    if browser !== model || self.path != path {
      popover.closeAnimated()
      (browser, self.path) = (model, path)
      remove(components)
      (components, items) = ([], [])
      for segment in Self.segments(path) { add(segment) }
    }
    setEnabled(items.map(\.1))
    invalidateIntrinsicContentSize()
  }
  private func add(_ segment: String) {
    if segment.contains("/") {
      let chevron = NativeIcon(symbol: "chevron.forward")
      strip.content.addSubview(chevron)
      components.append(chevron)
    }
    let name = WorkspacePaths.name(of: segment), button = WorkspaceButton(name, id: "workspace.breadcrumb." + segment)
    button.invoke = { [weak self, weak button] in if let button { self?.open(segment, from: button) } }
    button.setHelp("Show items beside " + name)
    button.attachContextMenu { [weak self] in self?.commands(segment) ?? [] }
    button.styleBreadcrumb()
    items.append((segment, button))
    components.append(button)
    strip.content.addSubview(button)
  }
  private func commands(_ segment: String) -> [WorkspaceCommand] {
    var commands = [WorkspaceCommand(title: segment.hasPrefix("/") ? "Copy Path" : "Copy Relative Path") { Pasteboard.copy(segment) }]
    if let browser, segment != path && segment != browser.tree.root {
      commands.append(WorkspaceCommand(title: "Show Folder as Tree Root") { Task { await browser.tree.showFolder(segment) } })
    }
    return commands
  }
  private func open(_ segment: String, from button: WorkspaceButton) {
    guard let browser else { return }
    let tree = FileTreeModel(source: browser.source, root: WorkspacePaths.directory(of: segment))
    let menu = FileTreeView(model: tree, source: browser.source, actions: .none) { [weak self] entry in
      self?.popover.closeAnimated()
      Task { await browser.chooseFile(entry.path) }
    }
    popover.presentAnimated(menu.makeView(in: context), size: CGSize(width: 320, height: 360), from: button) { [weak self] in
      self?.reveal?.cancel()
      self?.reveal = nil
    }
    reveal = Task { await tree.reveal(segment) }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = components.reduce(CGFloat(0)) { $0 + itemWidth($1) + 3 }
    return CGSize(width: max(0, width - 3), height: max(16, ceil(items.map { $0.1.intrinsicContentSize.height }.max() ?? 0)))
  }
  private func itemWidth(_ view: NativeView) -> CGFloat { view is WorkspaceButton ? ceil(view.intrinsicContentSize.width) : 9 }
  override func placeContents() {
    let contentWidth = max(bounds.width, intrinsicContentSize.width)
    strip.documentWidth = contentWidth
    strip.place(in: bounds)
    var left: CGFloat = 0
    for view in components {
      let width = itemWidth(view)
      view.place(x: rtl ? contentWidth - left - width : left, y: 0, width: width, height: bounds.height)
      left += width + 3
    }
  }
}
