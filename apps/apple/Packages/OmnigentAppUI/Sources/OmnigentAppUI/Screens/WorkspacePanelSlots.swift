import Foundation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The right panel's content for one conversation, as the web's workspace rail has it: Files,
/// Changes and Search over the core's workspace reads, files and diffs opening as panel tabs,
/// the stored pull requests, and "Open new" for terminals and browsers, which open as window
/// tabs.
struct WorkspacePanelSlots {
  let workspace: WorkspaceBrowserModel?
  /// The web page of the session whose workspace these slots show.
  var sessionURL: URL?
  let panel: SessionPanelStore?
  let terminals: TerminalStore?
  let tabRoutes: ConversationTabRoutes?
  let terminalNames: DeclaredTerminals
  let permissionLevel: Int64?
  /// The tabs backed by the viewer’s workspace file access.
  var showsWorkspaceFiles = true
  /// The caller can change the session, so the Pull Requests tab offers its changes.
  var canEdit = true
  /// The session's managed sandbox, for the Pull Requests tab's offline wording.
  var pullRequestSandbox = PullRequestSandbox.awake
  /// Availability of the runner that serves the session’s file lists.
  var fileSandbox = WorkspaceListSandbox.available
  /// Starts a side chat; `nil` hides it.
  var newSideChat: (@MainActor () -> Void)?
  /// The Agents tab; `nil` lists the conversation's own sub-agents.
  var agents: NativeView?
  /// The Tasks tab; `nil` hides it.
  var tasks: TasksSlot?
  /// The conversation's composer, for path references and "Ask About This".
  let composer: ComposerStore?
  /// Shows a failure, such as a path that would not open.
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
    slots.agents = agents
    slots.tasks = tasks
    slots.showsWorkspaceFiles = showsWorkspaceFiles
    guard showsWorkspaceFiles else { return slots }
    if let panel {
      slots.pullRequests = PullRequestAdapter.state(panel)
      slots.refreshPullRequests = { Task { await panel.reloadPullRequests() } }
      slots.pullRequestPanel = PullRequestPanelSlots.extras(
        panel, canEdit: canEdit, sandbox: pullRequestSandbox,
        openCommitInTab: commitLauncher(panel), in: context
      )
      if panel.usesHostPullRequests, let open = tabRoutes?.openPullRequest {
        slots.pullRequestPanel.actions.select = { open($0) }
        slots.pullRequestPanel.openInTab = { open(panel.openPullRequest) }
      }
    }
    guard let workspace else { return slots }
    let mention = composer.map { composer in { (path: String) in composer.addMention(path) } }
    var actions = WorkspaceActionsAdapter.actions(workspace, mention: mention, report: report)
    if let sessionURL {
      actions.commentLink = { path, id in
        OmnigentDeepLinks.DeepLinkRoute.fileCommentURL(
          session: sessionURL, path: path, commentID: id)
      }
    }
    actions.canEdit = canEdit
    if canEdit, let composer {
      actions.ask = { span in WorkspaceReviewAdapter.ask(span, composer) }
    }
    let source = WorkspaceDownloadDestination.Source(
      workspace: workspace, actions: actions, report: report)
    slots.files = WorkspaceDownloadDestination.panel(
      source, in: context, reusing: views.files
    ) {
      FileTreeView(
        model: workspace.tree, source: workspace.source, actions: $0, sandbox: fileSandbox)
    }
    views.files = slots.files as? WorkspaceDownloadDestination
    let openDiff: (ChangedFile) -> Void = { file in
      Task { await workspace.open(.diff(path: file.path)) }
    }
    slots.changes = WorkspaceDownloadDestination.panel(
      source, in: context, reusing: views.changes
    ) {
      ChangedFilesList(
        model: workspace.changes, source: workspace.source, actions: $0, sandbox: fileSandbox,
        onOpen: openDiff)
    }
    views.changes = slots.changes as? WorkspaceDownloadDestination
    if panel?.offersContentSearch == true {
      let openMatch: (OmnigentWorkspaceUI.ContentMatch) -> Void = { match in
        Task { await workspace.open(.file(path: match.path, line: match.line)) }
      }
      func search(_ actions: WorkspaceActions) -> ContentSearchPanel {
        ContentSearchPanel(
          model: workspace.search, source: workspace.source, actions: actions, onOpen: openMatch)
      }
      #if os(macOS)
        slots.setContentSearch(search(actions))
      #else
        slots.search = WorkspaceDownloadDestination.panel(
          source, in: context, reusing: views.search,
          content: search)
        views.search = slots.search as? WorkspaceDownloadDestination
      #endif
    }
    slots.documents = Self.documents(
      workspace, actions: actions, report: report, in: context, views: views)
    return slots
  }

  /// The open files and diffs as panel tabs.
  static func documents(
    _ workspace: WorkspaceBrowserModel, actions: WorkspaceActions,
    report: @escaping @MainActor (String) -> Void = { _ in },
    in context: NativeViewContext = .init(), views: WorkspacePanelViews = WorkspacePanelViews()
  ) -> InspectorDocuments {
    var values = context
    values.workspaceMarkdownRenderer = WorkspaceActionsAdapter.markdownRenderer
    let viewer = WorkspaceDownloadDestination.panel(
      .init(workspace: workspace, actions: actions, report: report),
      in: values, reusing: views.documents
    ) {
      WorkspaceDocumentView(model: workspace, actions: $0)
    }
    views.documents = viewer
    let find = { (id: String) in workspace.openDocuments.first { $0.tabID == id } }
    return InspectorDocuments(
      tabs: workspace.openDocuments.map(tab),
      selected: workspace.document?.tabID,
      select: { id in
        guard let document = find(id) else { return }
        Task { await workspace.open(document) }
      },
      close: { id in
        guard let document = find(id) else { return }
        Task { await workspace.close(document) }
      },
      closeGroup: { kept in Task { await workspace.closeDocuments(except: kept) } },
      showPanel: { workspace.hideDocument() },
      content: viewer)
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

  /// "Open new": the agent's terminal (the chat's Terminal view), a new shell per declared
  /// terminal, the session's running shells, and a browser, each in a window tab.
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
        for name in terminalNames.choices {
          items.append(
            InspectorMenuItem(
              id: "new-\(name)", title: "Shell (\(name))", systemImage: "terminal",
              isEnabled: canStart
            ) { newTerminal(name) })
        }
      }
      sections.append(InspectorMenuSection(id: "new", items: items))
      let running = terminals.terminals.userShells.map { row in
        InspectorMenuItem(
          id: "open-\(row.terminal.id)", title: row.terminal.displayLabel,
          systemImage: "apple.terminal"
        ) { tabRoutes.openTerminal(row.terminal.id) }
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
          ]
        ))
    }
    return sections.filter { !$0.items.isEmpty }
  }
}

// MARK: - Download Destination

/// The current inspector owns its views. These references don't keep a closed panel alive.
final class WorkspacePanelViews {
  weak var files: WorkspaceDownloadDestination?
  weak var changes: WorkspaceDownloadDestination?
  weak var search: WorkspaceDownloadDestination?
  weak var documents: WorkspaceDownloadDestination?
  weak var agents: NativeView?
}

/// Delay building a native tree or viewer until the user opens that tab.
final class WorkspaceDownloadDestination: NativeSlot {
  private var show: (() -> Void)?
  private weak var source: WorkspaceBrowserModel?
  #if os(iOS)
    private var download: Task<Void, Never>?
    deinit { download?.cancel() }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] attached in
      if attached { self?.show?() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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
    let host = existing?.source === workspace ? existing ?? Self(frame: .zero) : Self(frame: .zero)
    host.source = workspace
    var local = source.actions
    #if os(iOS)
      local.download = { [weak host, report = source.report] path in
        host?.prepare(workspace, path: path, report: report)
      }
    #endif
    let screen = content(local)
    host.show = { [weak host] in
      guard let host else { return }
      var context = context
      context.presentationAnchor = host
      if let current = host.content {
        screen.update(current, in: context)
      } else {
        host.content = screen.makeView(in: context)
      }
    }
    if host.contentIsAttached { host.show?() }
    return host
  }

  #if os(iOS)
    private func prepare(
      _ workspace: WorkspaceBrowserModel, path: String,
      report: @escaping @MainActor (String) -> Void
    ) {
      download?.cancel()
      download = Task { [weak self] in
        do {
          let file = try await workspace.source.download(path)
          guard !Task.isCancelled, let self, self.window != nil else { return }
          try self.exportDocument(file.data, filename: WorkspaceFileExport.completeName(for: file))
        } catch {
          guard !Task.isCancelled else { return }
          report((error as? WorkspaceFailure)?.message ?? String(describing: error))
        }
      }
    }
  #endif
}

// MARK: - Panel Defaults

/// A user choice sets the next chat’s default. Opening a file also reveals its panel.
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

// MARK: - Panel Reader

extension ConversationContainer {
  var showsWorkspaceFiles: Bool {
    conversation.header?.workspaceFilesAllowed == true
      && workspaceStore?.environmentIsAbsent != true
  }

  fileprivate var workspaceStore: WorkspaceStore? { workspace?.source as? WorkspaceStore }
}

/// Discovers the current session's workspace once permissions have loaded, in either panel placement.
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
