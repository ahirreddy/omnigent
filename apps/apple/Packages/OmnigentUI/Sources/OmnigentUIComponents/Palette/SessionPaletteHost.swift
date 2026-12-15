public import OmnigentPlatform

extension NativeViewContext {
  /// Offers session actions throughout a window, even when its sidebar is hidden.
  public func sessionPaletteActions(
    state: @escaping @MainActor () -> SidebarViewState,
    actions: SidebarActions, row: @escaping @MainActor (String) -> SidebarRowContent?
  ) {
    guard let sources = pagePaletteSources else { return }
    let host = SessionPaletteHost(
      state: state, actions: actions, row: row, context: setting(\.pagePaletteSources, nil))
    let source = sources.windowSessions ?? PagePaletteSource()
    source.sessionActions = host.commands
    sources.windowSessions = source
  }
}

private final class SessionPaletteHost {
  let state: @MainActor () -> SidebarViewState
  let actions: SidebarActions
  let row: @MainActor (String) -> SidebarRowContent?
  private let context: NativeViewContext
  private var renaming: SessionSummary?
  private var renameText = ""
  private var deleting: SessionSummary?
  private var leaving: SessionSummary?
  private var stopping: SessionSummary?
  private var projectPrompt: ProjectPrompt?
  private var projectName = ""

  init(
    state: @escaping @MainActor () -> SidebarViewState, actions: SidebarActions,
    row: @escaping @MainActor (String) -> SidebarRowContent?, context: NativeViewContext
  ) {
    self.state = state
    self.actions = actions
    self.row = row
    self.context = context
  }

  /// The sheet retains these values through dismissal, even if the sidebar gets a new model.
  private func value<Value>(_ field: ReferenceWritableKeyPath<SessionPaletteHost, Value>)
    -> NativeValue<Value>
  {
    NativeValue(get: { self[keyPath: field] }, set: { self[keyPath: field] = $0 })
  }

  private func presentSession() {
    let info = [deleting, stopping].compactMap { $0 }.reduce(into: [String: SessionRowInfo]()) {
      $0[$1.id] = row($1.id)?.info
    }
    SessionDialogs(
      renaming: value(\.renaming), renameText: value(\.renameText),
      confirmingDelete: value(\.deleting),
      confirmingBulkDelete: .constant([]), confirmingLeave: value(\.leaving),
      confirmingStop: value(\.stopping),
      rowInfo: info, actions: actions.sessions, deletedMany: {}
    ).present(in: context)
  }

  private func presentProject() {
    ProjectDialogs(
      prompt: value(\.projectPrompt), name: value(\.projectName),
      confirmingDelete: .constant(nil), actions: actions
    ).present(in: context)
  }

  func commands(_ id: String) -> [PagePaletteAction] {
    guard let row = row(id) else { return [] }
    let state = state()
    guard state.nestedDrafts[id] == nil else { return [] }
    let session = row.session
    let menu = SessionRowMenu(
      session: session, isUnread: row.isUnread, isShared: row.info.isShared,
      pinLimitReached: state.pinnedCount >= state.pinLimit, projects: state.filingProjects,
      actions: actions.sessions,
      rename: { [self] in
        renameText = session.title
        renaming = session
        presentSession()
      },
      confirmDelete: {
        self.deleting = session
        self.presentSession()
      },
      confirmLeave: {
        self.leaving = session
        self.presentSession()
      },
      confirmStop: {
        self.stopping = session
        self.presentSession()
      },
      project: state.filingProjects.first {
        $0.sessionIds.contains(id)
          || (row.info.projectID != nil && row.info.projectID == $0.projectID)
          || (row.info.projectID == nil && row.info.projectLabel == $0.name)
      },
      newProject: actions.createProject.map { _ in
        { [self] in
          projectName = ""
          projectPrompt = .create(moving: session)
          presentProject()
        }
      },
      shareUnavailableReason: actions.sessions.shareUnavailableReason)
    return menu.paletteActions(ownerIsUnknown: row.info.ownerIsUnknown)
  }
}
