import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Provides session inputs without observing them in the whole window.
@MainActor
final class SessionChromeWiring {
  /// A session's chat as the window builds it; `nil` while the session is not open.
  var chat: @MainActor (String) -> ConversationContainer? = { _ in nil }
}

/// The shown session's toolbar controls and right panel, around the window's tabs
/// (``SessionChrome``): they show whichever tab or pane has the focus, the panel at the
/// window's trailing edge, and act on the session whose tabs the window shows.
final class SessionChromeContainer: NativeLayoutView {
  private let session: ServerSession
  private let wiring: SessionChromeWiring
  private let chrome: SessionChromeView
  private let commands = FocusedActionsRelay<SessionCommandActions>()
  private let display = NativeObservation()
  private let panel = ConversationPanelEffects()
  private let dialogs = ConversationDialogs()
  private var context = NativeViewContext()
  private var onContextChanged: (@MainActor (NativeViewContext) -> Void)?
  private var visibleSession: String?
  private var hasChat = false

  init(session: ServerSession, wiring: SessionChromeWiring, content: NativeView) {
    self.session = session
    self.wiring = wiring
    chrome = SessionChromeView(content: content)
    super.init(frame: .zero)
    addSubview(chrome)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        refresh()
      } else {
        display.cancel()
        panel.stop()
        dialogs.stop()
        _ = commands.publish(nil)
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(
    in context: NativeViewContext,
    onContextChanged: @escaping @MainActor (NativeViewContext) -> Void
  ) {
    self.context = context
    self.context.presentationAnchor = self
    self.onContextChanged = onContextChanged
    if contentIsAttached { refresh() }
  }

  private func refresh() {
    let tabs = session.tabs
    var initial = true
    display.start { [weak self] in
      let surface = self?.surface
      let active = surface != nil && (tabs.selected?.content.showsConversation ?? true)
      let model = surface?.chrome
      let shortcuts = active ? nil : surface?.commands(for: model)
      return (surface, active, model, shortcuts)
    } deliver: { [weak self] state in
      guard let self else { return }
      #if DEBUG
        FrameMonitor.count("chrome")
      #endif
      let (surface, active, model, shortcuts) = state
      var values = context
      let published = commands.publish(shortcuts)
      if !active {
        values.sessionCommands = published
        context.workspaceCommands?(values)
      }
      chrome.update(model, panelShown: tabs.shownPanel, in: values)
      if let surface {
        dialogs.update(surface.chat, kept: surface.kept, in: context)
      } else {
        dialogs.stop()
      }
      panel.update(surface?.chat, kept: surface?.kept)
      let id = surface?.chat.conversation.sessionID
      if initial || visibleSession != id || hasChat != active {
        visibleSession = id
        hasChat = active
        initial = false
        onContextChanged?(chrome.childContext)
      }
    }
  }

  private var surface: SessionSurface? {
    guard let sessionID = session.tabs.currentSessionID, var chat = wiring.chat(sessionID)
    else { return nil }
    let kept = session.tabs.chrome(sessionID)
    if let account = TabRestorationBinding.scope(for: session) {
      kept.panel.remember(
        sessionID: sessionID, account: account, defaults: context.settingsDefaults)
    }
    chat.context = context
    chat.workspaceViews = kept.views
    var linked: ConversationContainer?
    if let child = kept.linkedFileSessionID,
      session.tabs.selected?.content.discoverableChildID == child,
      var target = wiring.chat(child), target.workspace?.document != nil
    {
      target.context = context
      target.workspaceViews = session.tabs.chrome(child).views
      linked = target
    }
    return SessionSurface(chat: chat, kept: kept, linkedFileChat: linked)
  }
}

/// One session's chrome: its chat as the window builds it, read for what the toolbar and the
/// right panel show, over the state the window keeps for the session.
@MainActor
struct SessionSurface {
  /// The session's chat, for its inputs only: it is not the view on screen.
  let chat: ConversationContainer
  let kept: SessionChromeState
  let linkedFileChat: ConversationContainer?
  /// The session without its transcript: what the toolbar and the right panel read.
  let state: ConversationViewState

  init(
    chat: ConversationContainer, kept: SessionChromeState,
    linkedFileChat: ConversationContainer? = nil
  ) {
    self.linkedFileChat = linkedFileChat
    self.chat = chat
    self.kept = kept
    state = chat.adorned(ConversationAdapter.chromeState(chat.conversation, summary: chat.summary))
  }

  var chrome: SessionChrome {
    SessionChrome(
      state: state, extras: extras, actions: actions,
      mode: NativeValue(get: { kept.mode }, set: { kept.mode = $0 }),
      showsInspector: kept.panelIsShown, inspectorWidth: kept.panelWidth,
      inspectorTab: NativeValue(get: { kept.inspectorTab }, set: { kept.inspectorTab = $0 }),
      fork: NativeValue(get: { kept.forkFlow.sheet }, set: { kept.forkFlow.sheet = $0 }))
  }

  private var report: @MainActor (String) -> Void {
    { [failures = kept.failures] in failures.messages.append($0) }
  }

  private var open: @MainActor (String) -> Void { chat.tabRoutes?.openSession ?? chat.openSession }

  private var extras: ConversationExtras {
    let (kept, conversation, report) = (kept, chat.conversation, report)
    var sessionActions = chat.sessionActions
    if let fork = forkSession { sessionActions.fork = { _ in fork() } }
    var slots = chat.workspaceSlots(routes: toolRoutes)
    if let linkedFileChat {
      slots.documents = nil
      slots.linkedDocuments =
        linkedFileChat.workspaceSlots(routes: linkedFileChat.toolRoutes).documents
    }
    var extras = ConversationExtras(
      sessionActions: sessionActions, slots: slots,
      sandbox: chat.sandboxActions,
      share: chat.share(over: kept.shareStore),
      forkActions: { [flow = kept.forkFlow, open] in flow.actions(open: open, report: report) },
      menuContext: chat.menuContext,
      exportTranscript: {
        TranscriptExport.read(conversation, into: { kept.export = $0 }, report: report)
      },
      shareOpened: { Task { await kept.shareStore?.load() } })
    extras.agentCosts = AgentTreeAdapter.costSource(conversation)
    extras.overviewChanges = slots.showsWorkspaceFiles ? chat.workspace?.changes : nil
    extras.terminalSplit = chat.terminalSplitControls(isRegularWidth: true, report: report)
    extras.chooseBrowserTarget = BrowserTargetAdapter.chooser(chat.panel, report: report)
    return extras
  }

  /// The session menu's Fork copies the whole session; `nil` when this app cannot fork it.
  private var forkSession: (@MainActor () -> Void)? {
    guard let source = chat.forkSource, let makeStore = chat.makeForkStore else { return nil }
    let context = ForkContext(source: source, upToResponseID: nil, kind: .session)
    let route = ForkResultRoute(open: open, report: report)
    return { [flow = kept.forkFlow, requests = chat.forkRequests] in
      Task { await flow.begin(context, requests: requests, route: route, makeStore: makeStore) }
    }
  }

  /// What the right panel's "Open new" starts and where it reports.
  private var toolRoutes: SessionToolsAdapter.Routes {
    SessionToolsAdapter.Routes(
      openSession: open, openNewSideChat: chat.tabRoutes?.openNewSideChat,
      awaitForkedSideChat: chat.tabRoutes?.awaitForkedSideChat,
      showPullRequests: { [kept] in
        if chat.panel?.usesHostPullRequests == true, let open = chat.tabRoutes?.openPullRequest {
          open(nil)
        } else {
          kept.show(.pullRequests)
        }
      }, showGoal: {}, report: report,
      showPullRequest: { [kept, panel = chat.panel] url in
        if panel?.usesHostPullRequests == true, let open = chat.tabRoutes?.openPullRequest {
          open(url)
          return
        }
        kept.show(.pullRequests)
        Task { await panel?.showPullRequest(url) }
      })
  }

  /// What the right panel opens.
  private var actions: ConversationActions {
    let (conversation, opener, report) = (chat.conversation, chat.opener, report)
    return ConversationActions(
      openSession: open,
      openURL: { url in
        Task { if !(await opener.open(url)) { report("Could not open \(url.absoluteString).") } }
      },
      dismissError: { conversation.dismissErrors() })
  }

  /// The menu commands the session answers while the focused tab is not a conversation, which
  /// publishes its own: the right panel, Chat or Terminal, and the sessions beside this one.
  var commands: SessionCommandActions { commands(for: chrome) }

  func commands(for model: SessionChrome?) -> SessionCommandActions {
    let kept = kept
    var toggleMode: (@MainActor () -> Void)?
    if state.terminalAvailable {
      toggleMode = { kept.mode = kept.mode == .chat ? .terminal : .chat }
    }
    var openChanges: (@MainActor () -> Void)?
    if chat.showsWorkspaceFiles, let panel = chat.tabRoutes?.windowPanel {
      openChanges = { panel.show(.changes) }
    }
    var commands = SessionCommandActions(
      toggleInspector: { kept.panel.isShown.toggle() },
      previousSession: chat.navigation.previousSession, nextSession: chat.navigation.nextSession,
      toggleViewMode: toggleMode, openChanges: openChanges)
    commands.addNestedAgent = model?.addNestedAgentCommand
    return commands
  }

  /// The save panel closed: a file that couldn't be written goes in the session's alert.
  func exportFinished(_ result: Result<URL, any Error>) {
    TranscriptExport.finished(result, report: report)
  }

  /// Prepares the window’s session sharing controls and browser target.
  func load() async {
    if kept.shareStore == nil { kept.shareStore = chat.makeShareStore?() }
    await chat.panel?.loadBrowserTarget()
  }
}

/// Publishes the session's menu commands while the focused tab is not a conversation: the
/// focused pane's conversation publishes its own. The focused tab is read here, so a tab
/// switch runs this body and not the chrome's.
extension AppTabContent {
  /// Whether the tab shows a conversation, which answers the Conversation menu itself.
  var showsConversation: Bool {
    switch self {
    case .chat, .harness, .subagent: true
    case .sideChatSession(_, let childID): childID != nil
    case .newTab, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage,
      .extensionPage, .project, .grid, .terminal, .sideChat, .browser, .agentBrowser,
      .remoteBrowser, .pullRequest:
      false
    }
  }
}
