import Foundation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

struct WorkspacePanelSlots {
  let workspace: WorkspaceBrowserModel?
  var sessionURL: URL?
  let panel: SessionPanelStore?
  let terminals: TerminalStore?
  let tabRoutes: ConversationTabRoutes?
  let terminalNames: DeclaredTerminals
  let permissionLevel: Int64?
  var showsWorkspaceFiles = true
  var canEdit = true
  var pullRequestSandbox = PullRequestSandbox.awake
  var fileSandbox = WorkspaceListSandbox.available
  var newSideChat: (@MainActor () -> Void)?
  var agents: NativeView?
  var tasks: TasksSlot?
  let composer: ComposerStore?
  var report: @MainActor (String) -> Void = { _ in }
  var context = NativeViewContext()
  var views = WorkspacePanelViews()
  private func commitLauncher(_ panel: SessionPanelStore) -> (@MainActor (String) -> Void)? {
    guard panel.usesHostPullRequests, let url = panel.openPullRequest,
      let open = tabRoutes?.openPullRequestCommit
    else { return nil }
    return { open(url, $0) }
  }
  var slots: WorkspaceSlots {
    var slots = WorkspaceSlots()
    // Read when the panel draws, so terminal list changes redraw only the panel.
    if tabRoutes != nil { slots.openNew = { openNew } }
    (slots.agents, slots.tasks, slots.showsWorkspaceFiles) = (agents, tasks, showsWorkspaceFiles)
    guard showsWorkspaceFiles else { return slots }
    if let panel {
      slots.pullRequests = PullRequestAdapter.state(panel)
      slots.refreshPullRequests = asyncAction(panel.reloadPullRequests)
      slots.pullRequestPanel = PullRequestPanelSlots.extras(
        panel, canEdit: canEdit, sandbox: pullRequestSandbox,
        openCommitInTab: commitLauncher(panel), in: context)
      if panel.usesHostPullRequests, let open = tabRoutes?.openPullRequest {
        slots.pullRequestPanel.actions.select = { open($0) }
        slots.pullRequestPanel.openInTab = { open(panel.openPullRequest) }
      }
    }
    guard let workspace else { return slots }
    let mention: ((String) -> Void)? =
      if let composer { { composer.addMention($0) } } else { nil }
    var actions = WorkspaceActionsAdapter.actions(workspace, mention: mention, report: report)
    if let sessionURL {
      actions.commentLink = {
        OmnigentDeepLinks.DeepLinkRoute.fileCommentURL(session: sessionURL, path: $0, commentID: $1)
      }
    }
    actions.canEdit = canEdit
    if canEdit, let composer { actions.ask = { WorkspaceReviewAdapter.ask($0, composer) } }
    let source = WorkspaceDownloadDestination.Source(
      workspace: workspace, actions: actions, report: report)
    func mountPanel<Screen: WorkspaceScreen>(
      _ slot: ReferenceWritableKeyPath<WorkspacePanelViews, WorkspaceDownloadDestination?>,
      _ content: (WorkspaceActions) -> Screen
    ) -> NativeView {
      let host = WorkspaceDownloadDestination.panel(
        source, in: context, reusing: views[keyPath: slot], content: content)
      views[keyPath: slot] = host
      return host
    }
    slots.files = mountPanel(\.files) {
      FileTreeView(
        model: workspace.tree, source: workspace.source, actions: $0, sandbox: fileSandbox)
    }
    slots.changes = mountPanel(\.changes) {
      ChangedFilesList(
        model: workspace.changes, source: workspace.source, actions: $0, sandbox: fileSandbox,
        onOpen: asyncAction { await workspace.open(.diff(path: $0.path)) })
    }
    if panel?.offersContentSearch == true {
      mountContentSearch(
        into: &slots, workspace: workspace, actions: actions, mount: { mountPanel(\.search, $0) })
    }
    slots.documents = Self.documents(
      workspace, actions: actions, report: report, in: context, views: views)
    return slots
  }
  static func documents(
    _ workspace: WorkspaceBrowserModel, actions: WorkspaceActions,
    report: @escaping @MainActor (String) -> Void = { _ in },
    in context: NativeViewContext = .init(), views: WorkspacePanelViews = WorkspacePanelViews()
  ) -> InspectorDocuments {
    let values = context.setting(
      \.workspaceMarkdownRenderer, WorkspaceActionsAdapter.markdownRenderer)
    let viewer = WorkspaceDownloadDestination.panel(
      .init(workspace: workspace, actions: actions, report: report), in: values,
      reusing: views.documents
    ) { WorkspaceDocumentView(model: workspace, actions: $0) }
    views.documents = viewer
    let find = { (id: String) in workspace.openDocuments.first { $0.tabID == id } }
    return InspectorDocuments(
      tabs: workspace.openDocuments.map(tab), selected: workspace.document?.tabID,
      select: asyncAction { if let document = find($0) { await workspace.open(document) } },
      close: asyncAction { if let document = find($0) { await workspace.close(document) } },
      closeGroup: asyncAction { await workspace.closeDocuments(except: $0) },
      showPanel: { workspace.hideDocument() }, content: viewer)
  }
  static func tab(_ document: WorkspaceDocument) -> InspectorDocumentTab {
    let name = WorkspacePaths.name(of: document.path)
    switch document {
    case .file:
      return InspectorDocumentTab(
        id: document.tabID, title: name, detail: document.path,
        systemImage: FileIcons.symbol(forName: name))
    case .diff:
      return InspectorDocumentTab(
        id: document.tabID, title: name, detail: "\(document.path) (changes)",
        systemImage: "plus.forwardslash.minus")
    }
  }
  private var openNew: [InspectorMenuSection] {
    guard let tabRoutes else { return [] }
    var sections: [InspectorMenuSection] = []
    if let newSideChat {
      sections.append(
        InspectorMenuSection(
          id: "chat",
          items: [
            InspectorMenuItem(
              id: "side-chat", title: "Side Chat", systemImage: "bubble.left.and.bubble.right",
              action: newSideChat)
          ]))
    }
    if let terminals {
      var items: [InspectorMenuItem] = []
      if case .ready = terminals.terminals.harness {
        items.append(
          InspectorMenuItem(
            id: "harness", title: "Agent Terminal", systemImage: TabKind.agentTerminal.systemImage,
            action: tabRoutes.openHarness))
      }
      if let newTerminal = tabRoutes.newTerminal {
        let canStart = terminalCanType(permissionLevel: permissionLevel)
        items += terminalNames.choices.map { name in
          InspectorMenuItem(
            id: "new-\(name)", title: "Shell (\(name))", systemImage: "terminal",
            isEnabled: canStart, action: { newTerminal(name) })
        }
      }
      sections.append(InspectorMenuSection(id: "new", items: items))
      let running = terminals.terminals.userShells.map { row in
        InspectorMenuItem(
          id: "open-\(row.terminal.id)", title: row.terminal.displayLabel,
          systemImage: "apple.terminal", action: { tabRoutes.openTerminal(row.terminal.id) })
      }
      if !running.isEmpty {
        sections.append(InspectorMenuSection(id: "running", title: "Terminals", items: running))
      }
    }
    if let openBrowser = tabRoutes.openBrowser {
      sections.append(
        InspectorMenuSection(
          id: "browser",
          items: [
            InspectorMenuItem(
              id: "browser", title: "Browser", systemImage: "globe", action: openBrowser)
          ]))
    }
    return sections.filter { !$0.items.isEmpty }
  }
}
final class WorkspacePanelViews {
  weak var files: WorkspaceDownloadDestination?
  weak var changes: WorkspaceDownloadDestination?
  weak var search: WorkspaceDownloadDestination?
  weak var documents: WorkspaceDownloadDestination?
  weak var agents: NativeView?
}
final class WorkspaceDownloadDestination: NativeSlot {
  private var show: (() -> Void)?
  private weak var source: WorkspaceBrowserModel?
  fileprivate var download: Task<Void, Never>?
  deinit { download?.cancel() }
  struct Source {
    let workspace: WorkspaceBrowserModel
    let actions: WorkspaceActions
    let report: @MainActor (String) -> Void
  }
  static func panel<Screen: WorkspaceScreen>(
    _ source: Source, in context: NativeViewContext,
    reusing existing: WorkspaceDownloadDestination?,
    content: (WorkspaceActions) -> Screen
  ) -> WorkspaceDownloadDestination {
    let workspace = source.workspace
    let host =
      existing?.source === workspace ? existing ?? Self(content: nil) : Self(content: nil)
    if host.attachmentDidChange == nil {
      host.attachmentDidChange = { [weak host] attached in if attached { host?.show?() } }
    }
    host.source = workspace
    var local = source.actions
    host.configureDownload(for: workspace, into: &local, report: source.report)
    let screen = content(local)
    host.show = { [weak host] in
      guard let host else { return }
      let values = context.setting(\.presentationAnchor, host)
      if let current = host.content {
        screen.update(current, in: values)
      } else {
        host.content = screen.makeView(in: values)
      }
    }
    if host.contentIsAttached { host.show?() }
    return host
  }
}
#if os(macOS)
  extension WorkspacePanelSlots {
    fileprivate func mountContentSearch(
      into slots: inout WorkspaceSlots, workspace: WorkspaceBrowserModel,
      actions: WorkspaceActions, mount: ((WorkspaceActions) -> ContentSearchPanel) -> NativeView
    ) {
      slots.setContentSearch(
        ContentSearchPanel(
          model: workspace.search, source: workspace.source, actions: actions,
          onOpen: asyncAction { await workspace.open(.file(path: $0.path, line: $0.line)) }))
    }
  }
  extension WorkspaceDownloadDestination {
    fileprivate func configureDownload(
      for workspace: WorkspaceBrowserModel, into actions: inout WorkspaceActions,
      report: @escaping @MainActor (String) -> Void
    ) {}
  }
#else
  extension WorkspacePanelSlots {
    fileprivate func mountContentSearch(
      into slots: inout WorkspaceSlots, workspace: WorkspaceBrowserModel,
      actions: WorkspaceActions, mount: ((WorkspaceActions) -> ContentSearchPanel) -> NativeView
    ) {
      slots.search = mount {
        ContentSearchPanel(
          model: workspace.search, source: workspace.source, actions: $0,
          onOpen: asyncAction { await workspace.open(.file(path: $0.path, line: $0.line)) })
      }
    }
  }
  extension WorkspaceDownloadDestination {
    fileprivate func configureDownload(
      for workspace: WorkspaceBrowserModel, into actions: inout WorkspaceActions,
      report: @escaping @MainActor (String) -> Void
    ) {
      actions.download = { [weak self] path in
        self?.prepare(workspace, path: path, report: report)
      }
    }
    private func prepare(
      _ workspace: WorkspaceBrowserModel, path: String,
      report: @escaping @MainActor (String) -> Void
    ) {
      download?.cancel()
      download = Task { [weak self] in
        do {
          let file = try await workspace.source.download(path)
          guard !Task.isCancelled, let self, isAttachedToWindow else { return }
          try exportDocument(file.data, filename: WorkspaceFileExport.completeName(for: file))
        } catch {
          guard !Task.isCancelled else { return }
          report((error as? WorkspaceFailure)?.message ?? String(describing: error))
        }
      }
    }
  }
#endif
final class WorkspacePanelDefaults {
  private let choices = NativeObservation()
  private let documents = NativeObservation()
  private weak var owner: WorkspaceBrowserModel?
  func update(
    workspace: WorkspaceBrowserModel?, choice: NativeValue<WorkspacePanelDefault?>,
    defaults: UserDefaults = .standard
  ) {
    var initial = true
    choices.bind {
      choice.value
    } update: { selected in
      defer { initial = false }
      guard !initial, let selected, WorkspacePanelDefault.stored(in: defaults) != selected else {
        return
      }
      defaults.set(selected.rawValue, forKey: InterfacePreferences.workspacePanelKey)
    }
    guard workspace !== owner else { return }
    owner = workspace
    var attaching = true
    documents.bind {
      workspace?.document?.tabID
    } update: { opened in
      defer { attaching = false }
      // Returning to a session with a retained document is not a new open request.
      if attaching, choice.value == .collapsed { return }
      if opened != nil, choice.value != .open { choice.value = .open }
    }
  }
  func stop() {
    owner = nil
    choices.cancel()
    documents.cancel()
  }
}
extension ConversationContainer {
  var showsWorkspaceFiles: Bool {
    conversation.header?.workspaceFilesAllowed == true
      && workspaceStore?.environmentIsAbsent != true
  }
  fileprivate var workspaceStore: WorkspaceStore? { workspace?.source as? WorkspaceStore }
}
final class WorkspacePanelReader {
  private let changes = NativeObservation()
  private let loading = ConversationRead<Read>()
  private struct Read: Equatable {
    let session: ObjectIdentifier
    let reconnections: Int
  }
  func update(chat: ConversationContainer?, kept: SessionChromeState? = nil) {
    changes.bind { () -> Read? in
      chat.flatMap { chat in
        guard chat.conversation.header?.workspaceFilesAllowed == true,
          chat.connectionHealth?.reachability.isDisrupted != true
        else { return nil }
        return Read(
          session: ObjectIdentifier(chat.conversation),
          reconnections: chat.connectionHealth?.reconnections ?? 0)
      }
    } update: { [weak self] key in
      self?.loading.update(key) { read in
        guard let chat else { return }
        await chat.workspaceStore?.checkPanelEnvironment(reconnections: read.reconnections)
        guard !Task.isCancelled, chat.showsWorkspaceFiles, kept?.hasReadPullRequests != true else {
          return
        }
        kept?.hasReadPullRequests = true
        await chat.panel?.reloadPullRequests()
      }
    }
  }
  func stop() {
    loading.stop()
    changes.cancel()
  }
}
