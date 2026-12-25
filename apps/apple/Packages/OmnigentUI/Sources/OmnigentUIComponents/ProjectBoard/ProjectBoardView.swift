import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Project board grouping sessions into five live status lanes with drag-and-drop and quick view.
public struct ProjectBoardView {
  let state: ProjectBoardViewState
  let actions: ProjectBoardActions
  let projectActions: SidebarActions
  let composer: () -> NativeView
  let quickView: (String) -> NativeView

  /// Creates the project board page with its lanes, actions, floating composer, and quick view.
  public init(
    state: ProjectBoardViewState, actions: ProjectBoardActions, projectActions: SidebarActions,
    composer: @escaping () -> NativeView, quickView: @escaping (String) -> NativeView
  ) {
    self.state = state
    self.actions = actions
    self.projectActions = projectActions
    self.composer = composer
    self.quickView = quickView
  }

  /// Creates the native board preserving the current lane and visible conversations.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ProjectBoardPane(self, in: context)
  }

  /// Applies the latest columns and actions in place.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ProjectBoardPane)?.show(self, in: context)
  }

  func menu(for card: ProjectBoardCard, prompts: SessionDialogState) -> SessionRowMenu {
    var sessions = actions.sessions
    sessions.setPinned = nil
    sessions.share = nil
    sessions.createAutomation = nil
    sessions.addNestedAgent = nil
    sessions.openInSplit = nil
    if let setUnread = actions.setUnread {
      sessions.setUnread = { _, unread in setUnread(card, unread) }
    }
    return SessionRowMenu(
      session: card.session, isUnread: card.isUnread, isShared: card.info.isShared,
      pinLimitReached: false, projects: state.projects, actions: sessions,
      rename: {
        prompts.renameText = card.session.title
        prompts.renaming = card.session
      },
      confirmDelete: { prompts.confirmingDelete = card.session },
      confirmLeave: { prompts.confirmingLeave = card.session },
      confirmStop: { prompts.confirmingStop = card.session }, project: state.project)
  }

  var rowInfo: [String: SessionRowInfo] {
    Dictionary(
      state.columns.flatMap(\.cards).map { ($0.id, $0.info) },
      uniquingKeysWith: { first, _ in first })
  }
}

final class ProjectBoardPane: NativeLayoutView {
  private(set) var model: ProjectBoardView
  private(set) var context: NativeViewContext
  let prompts = SessionDialogState()
  let dragging = NativeValue<String?>.local(nil)
  let targeted = NativeValue<ProjectBoardLane?>.local(nil)
  let lanes = ProjectBoardLanes()
  private let backdrop = ThemeBackdrop(.canvas, in: .init())
  private let header = ProjectBoardHeader()
  private let overlay = NativeSlot(frame: .zero)
  private let panel = ProjectBoardQuickView()
  private let status = NativeSlot(frame: .zero)
  private let more = ContentAction("Load More Sessions", in: .init()) {}
  private var panelID: String?
  private var focusedID: String?
  private var width = ProjectBoardQuickView.storedWidth()

  var state: ProjectBoardViewState { model.state }
  var actions: ProjectBoardActions { model.actions }

  init(_ source: ProjectBoardView, in environment: NativeViewContext) {
    model = source
    context = environment
    super.init(frame: .zero)
    for child in [backdrop, header, lanes, more, overlay, panel, status] as [NativeView] {
      addSubview(child)
    }
    identify("project-board")
    more.identify("project-board-load-more")
    overlay.identify("project-board-composer")
    more.invoke = { [weak self] in self?.actions.loadMore?() }
    prompts.present = { [weak self] in
      guard let self else { return }
      self.prompts.show(
        in: self.context, rowInfo: self.model.rowInfo,
        sessions: self.actions.sessions, projects: self.model.projectActions)
    }
    panel.resize = { [weak self] delta in
      guard let self else { return }
      self.width = ProjectBoardQuickView.resizeWidth(
        self.width, delta: delta, rtl: self.context.isRightToLeft,
        containerWidth: self.bounds.width)
      self.requestLayout()
    }
    installTraitObserver()
    show(source, in: environment)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ source: ProjectBoardView, in environment: NativeViewContext) {
    if model.state.project.id != source.state.project.id {
      overlay.content = nil
      panelID = nil
      focusedID = nil
      lanes.reset()
      finishDrag()
    }
    model = source
    context = environment
    context.presentationAnchor = self
    backdrop.configure(.canvas, in: context)
    context.pagePaletteActions(on: self) { [weak self] in self?.commands ?? [] }
    updateContent()
  }

  private var commands: [PagePaletteAction] {
    ProjectMenu.managementActions(
      for: state.project, actions: model.projectActions,
      start: state.isComposerShown ? nil : actions.toggleComposer,
      rename: { [weak self] in self?.rename() }, confirmDelete: { [weak self] in self?.delete() })
  }

  func rename() {
    prompts.projectName = state.project.name
    prompts.projectPrompt = .rename(state.project)
  }

  func delete() { prompts.confirmingProjectDelete = state.project }

  private func updateContent() {
    header.show(self)
    let loaded = state.phase == .loaded
    if loaded {
      status.content = nil
      lanes.show(self)
    } else {
      lanes.reset()
      status.content = placeholder()
    }
    status.isHidden = loaded
    lanes.isHidden = !loaded
    more.isHidden = !loaded || !state.hasMore || actions.loadMore == nil
    more.isEnabled = context.isEnabled && !state.isLoadingMore
    let label = state.isLoadingMore ? "Loading…" : "Load More Sessions"
    more.setPresentation(title: label)
    more.configureAccessibility(label: label)
    updatePanels(loaded: loaded)
    invalidateMeasurement()
  }

  private func updatePanels(loaded: Bool) {
    if loaded && !isPaged && state.isComposerShown {
      if overlay.content == nil {
        let box = NativeStack(insets: .init(Theme.Spacing.small), views: [model.composer()])
        box.backdrop = ThemeBackdrop(.glass(), in: context, radius: Theme.Radius.composer + 8)
        overlay.content = box
      }
    } else {
      overlay.content = nil
    }
    overlay.isHidden = overlay.content == nil
    let desired = loaded && !isPaged && actions.quickView != nil ? state.quickViewID : nil
    if panelID != desired {
      panelID = desired
      panel.content.content = desired.map(model.quickView)
    }
    panel.isHidden = desired == nil
    if let desired { panel.show(desired, board: self) }
  }

  private func placeholder() -> NativeView {
    guard case .failed(let error) = state.phase else {
      return LoadingCaptionView(title: "Loading sessions…").named("project-board-loading")
    }
    return contentErrorState(
      symbol: "exclamationmark.triangle", title: "Couldn’t Load Sessions",
      message: "Couldn’t load this project’s sessions.\n\(error)", retryTitle: "Try Again",
      retryID: "project-board-retry", in: context, retry: actions.retry)
  }

  override func arrange(in rect: CGRect) {
    backdrop.place(in: rect)
    let (heading, body) = rect.divided(
      atDistance: header.contentSizeThatFits(width: rect.width).height, from: .minYEdge)
    header.place(in: heading)
    status.place(in: body)
    guard !lanes.isHidden else { return }
    let (peek, board) = body.divided(
      atDistance: panel.isHidden ? 0 : min(width, max(0, body.width - 120)),
      from: context.isRightToLeft ? .minXEdge : .maxXEdge)
    if !panel.isHidden { panel.place(in: peek) }
    let size = more.contentSizeThatFits()
    let (footer, main) = board.divided(
      atDistance: more.isHidden ? 0 : size.height + Theme.Spacing.large, from: .maxYEdge)
    let moreWidth = min(footer.width, size.width)
    more.place(
      x: footer.midX - moreWidth / 2, y: footer.minY, width: moreWidth, height: size.height)
    lanes.place(in: main)
    guard overlay.content != nil else { return }
    let available = ContentInsets(
      horizontal: Theme.Spacing.large, vertical: Theme.Spacing.extraLarge
    ).inset(board, rtl: false)
    let panelWidth = min(available.width, NewSessionPage.composerWidth)
    let panelHeight = min(available.height, overlay.contentSizeThatFits(width: panelWidth).height)
    overlay.place(
      x: available.midX - panelWidth / 2, y: available.maxY - panelHeight,
      width: panelWidth, height: panelHeight)
  }

  func target(_ lane: ProjectBoardLane) -> ProjectBoardLaneDrop {
    ProjectBoardLaneDrop(
      lane: lane, state: state, actions: actions, dragging: dragging, targeted: targeted)
  }

  func drag(_ id: String?) {
    guard dragging.value != id else { return }
    dragging.value = id
    lanes.refreshHighlights()
  }

  func highlight(_ lane: ProjectBoardLane?) {
    guard targeted.value != lane else { return }
    targeted.value = lane
    lanes.refreshHighlights()
  }

  func finishDrag() {
    dragging.value = nil
    targeted.value = nil
    lanes.refreshHighlights()
  }

  func moveFocus(to id: String) {
    focusedID = id
    lanes.focus(id)
  }

  func perform(_ key: ShortcutKey) -> Bool {
    if key == .escape {
      if panelID != nil {
        actions.quickView?(nil)
        return true
      }
      if overlay.content != nil {
        actions.toggleComposer?()
        return true
      }
    }
    if let direction = ProjectBoardFocus.Direction(key),
      let id = ProjectBoardFocus.next(from: focusedID, direction, in: state.columns)
    {
      moveFocus(to: id)
      return true
    }
    guard let focusedID, state.card(focusedID) != nil else { return false }
    if key == .return {
      actions.open(focusedID)
      return true
    }
    if key == .space, !isPaged, let quickView = actions.quickView {
      quickView(state.quickViewID == focusedID ? nil : focusedID)
      return true
    }
    return false
  }

  #if os(macOS)
    var isPaged: Bool { false }
    private func installTraitObserver() {}
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
      if let character = event.charactersIgnoringModifiers?.first, perform(ShortcutKey(character)) {
        return
      }
      super.keyDown(with: event)
    }
    override func cancelOperation(_ sender: Any?) {
      if !perform(.escape) { super.cancelOperation(sender) }
    }
  #else
    var isPaged: Bool { traitCollection.horizontalSizeClass == .compact }
    private func installTraitObserver() {
      registerForTraitChanges(
        [UITraitHorizontalSizeClass.self]
      ) { (view: Self, _: UITraitCollection) in view.updateContent() }
    }
    override var canBecomeFirstResponder: Bool { true }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if let code = presses.first?.key?.keyCode {
        let keys: [UIKeyboardHIDUsage: ShortcutKey] = [
          .keyboardUpArrow: .upArrow, .keyboardDownArrow: .downArrow,
          .keyboardLeftArrow: .leftArrow, .keyboardRightArrow: .rightArrow,
          .keyboardReturnOrEnter: .return, .keyboardSpacebar: .space, .keyboardEscape: .escape,
        ]
        if let key = keys[code], perform(key) { return }
      }
      super.pressesBegan(presses, with: event)
    }
  #endif
}

final class ProjectBoardHeader: NativeLayoutView {
  private let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
  private let icon = NativeSlot(frame: .zero)
  private let title = contentLabel("", font: NativeViewContext().font(.headline), lines: 1)
  private let settings = ContentAction(
    "Project settings", symbol: "slider.horizontal.3", iconOnly: true, in: .init()
  ) {}
  private let actionsButton = ContentAction(
    "Project actions", symbol: "ellipsis.circle", iconOnly: true, in: .init()
  ) {}
  private let search = BoardSearch(frame: .zero)
  private let create = ContentAction("New Session", symbol: "plus.bubble", in: .init()) {}
  private weak var board: ProjectBoardPane?

  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    addSubview(row)
    row.append(icon)
    row.append(title, share: 1)
    row.append(settings)
    row.append(actionsButton)
    row.append(search, share: 1)
    row.append(create)
    settings.identify("project-board-settings")
    actionsButton.identify("project-board-actions")
    create.identify("project-board-new-session")
    title.configureAccessibility(role: .header)
    installPlatformMenu()
  }

  func show(_ board: ProjectBoardPane) {
    self.board = board
    let context = board.context
    let project = board.state.project
    let actions = board.model.projectActions
    title.font = context.font(.headline)
    title.setContent(project.name)
    icon.content =
      project.icon.map { contentLabel($0, font: context.font(.title2)) }
      ?? contentIcon("folder.fill", size: 20, color: context.controlAccent)
    settings.isHidden = board.isPaged || actions.openProjectSettings == nil
    settings.invoke = { actions.openProjectSettings?(project) }
    create.isHidden = board.actions.toggleComposer == nil
    create.invoke = board.actions.toggleComposer ?? {}
    create.explain(
      board.state.isComposerShown ? "Hide the composer" : "Start a session in this project")
    for button in [settings, create, actionsButton] { button.isEnabled = context.isEnabled }
    actionsButton.configureAccessibility(label: "Project actions for \(project.name)")
    create.configureAccessibility(value: board.state.isComposerShown ? "Shown" : "Hidden")
    create.applyProminentChrome(primary: true, in: context)
    syncPlatformChrome(board)
    if !board.isPaged, let filter = board.actions.setFilter {
      let text = NativeValue(get: { [value = board.state.filter] in value }, set: filter)
      search.mount(
        SearchField("Filter sessions", text: text, identifier: "project-board-filter"), in: context)
    } else {
      search.content = nil
    }
    search.isHidden = search.content == nil
    row.invalidateMeasurement()
  }

  private func menuModel(for board: ProjectBoardPane) -> ProjectMenu {
    var actions = board.model.projectActions
    actions.newSessionInProject = nil
    actions.setGroupSort = nil
    actions.reorderProjects = nil
    if !board.isPaged { actions.openProjectSettings = nil }
    return ProjectMenu(
      project: board.state.project, projects: [], sort: .recent, actions: actions,
      rename: { [weak board] in board?.rename() },
      confirmDelete: { [weak board] in board?.delete() })
  }

  #if os(macOS)
    private func installPlatformMenu() {
      actionsButton.invoke = { [weak self] in self?.showMenu() }
    }
    private func syncPlatformChrome(_ board: ProjectBoardPane) {}
    private func showMenu() {
      guard let board else { return }
      menuModel(for: board).nativeMenu(in: board.context).popUp(
        positioning: nil, at: CGPoint(x: 0, y: actionsButton.bounds.maxY), in: actionsButton)
    }
  #else
    private func installPlatformMenu() { actionsButton.showsMenuAsPrimaryAction = true }
    private func syncPlatformChrome(_ board: ProjectBoardPane) {
      create.configuration?.title = board.isPaged ? nil : "New Session"
      create.tintColor = board.context.controlAccent
      let projectID = board.state.project.id
      actionsButton.menu = menuModel(for: board).nativeMenu(in: board.context) { [weak board] in
        board?.state.project.id == projectID
      }
    }
  #endif

  private var insets: ContentInsets {
    .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 720
    let height = max(30, row.contentSizeThatFits(width: width - insets.horizontal).height)
    return CGSize(width: width, height: height + insets.vertical)
  }

  override func arrange(in rect: CGRect) {
    row.place(in: insets.inset(rect, rtl: isLayoutRightToLeft))
  }
}

private final class BoardSearch: NativeSlot {
  override func arrange(in rect: CGRect) {
    let edge: CGRectEdge = isLayoutRightToLeft ? .minXEdge : .maxXEdge
    content?.place(in: rect.divided(atDistance: min(240, rect.width), from: edge).slice)
  }
}

final class ProjectBoardQuickView: NativeLayoutView {
  static let widthKey = "omnigent:project-session-panel-width"
  static let minimum: CGFloat = 360
  var resize: (CGFloat) -> Void = { _ in }
  let content = NativeSlot(frame: .zero)
  private let title = contentLabel("", font: NativeViewContext().font(.headline), lines: 1)
  private let open = ContentAction(
    "Open full session", symbol: "arrow.up.left.and.arrow.down.right", iconOnly: true, in: .init()
  ) {}
  private let close = ContentAction("Close", symbol: "xmark", iconOnly: true, in: .init()) {}
  private let main = NativeStack()
  private let grip = NativeLayoutView(frame: .zero)
  private let divider = contentDivider(vertical: true)

  static func storedWidth() -> CGFloat {
    let saved = UserDefaults.standard.double(forKey: widthKey)
    return saved < minimum ? 460 : saved
  }

  static func resizeWidth(
    _ current: CGFloat, delta: CGFloat, rtl: Bool, containerWidth: CGFloat
  ) -> CGFloat {
    let next = max(minimum, min(current + (rtl ? delta : -delta), containerWidth - 120))
    UserDefaults.standard.set(next, forKey: widthKey)
    return next
  }

  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    let header = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: 0))
    header.append(title, share: 1)
    header.append(open)
    header.append(close)
    main.append(header, fixed: 40)
    main.append(contentDivider())
    main.append(content, share: 1)
    addSubview(main)
    addSubview(divider)
    addSubview(grip)
    grip.addGestureRecognizer(Pan(target: self, action: #selector(panned(_:))))
    configureAccessibility(
      id: "project-board-quick-view", label: "Session quick view", role: .group)
    open.identify("project-board-quick-view-open")
    close.identify("project-board-quick-view-close")
  }

  func show(_ id: String, board: ProjectBoardPane) {
    show(
      title: board.state.card(id)?.session.title ?? "Session", in: board.context,
      open: { [weak board] in board?.actions.open(id) },
      close: { [weak board] in board?.actions.quickView?(nil) })
  }

  func show(
    title: String, in context: NativeViewContext, open: @escaping @MainActor () -> Void,
    close: @escaping @MainActor () -> Void
  ) {
    self.title.setContent(title)
    self.title.font = context.font(.headline)
    self.open.invoke = open
    self.close.invoke = close
    main.backdrop = ThemeBackdrop(.canvas, in: context)
  }

  override func arrange(in rect: CGRect) {
    main.place(in: rect)
    let start: CGRectEdge = isLayoutRightToLeft ? .maxXEdge : .minXEdge
    divider.place(in: rect.divided(atDistance: 1, from: start).slice)
    grip.place(in: rect.divided(atDistance: 8, from: start).slice)
  }

  #if os(macOS)
    private typealias Pan = NSPanGestureRecognizer
    override func resetCursorRects() { addCursorRect(grip.frame, cursor: .resizeLeftRight) }
  #else
    private typealias Pan = UIPanGestureRecognizer
  #endif

  @objc private func panned(_ pan: Pan) {
    guard let parent = parentView else { return }
    resize(pan.translation(in: parent).x)
    pan.setTranslation(.zero, in: parent)
  }
}
