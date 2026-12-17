import Foundation
import Observation
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// What a window keeps of a session's toolbar controls and right panel: whether the panel shows
/// and on which tab, and the session menu's Fork, Share and Export. Kept for the window's life,
/// so a session that shows again has its panel as it was left.
@Observable
final class SessionChromeState {
  /// Whether a window shows its session's toolbar controls and right panel around its tabs, as
  /// a Mac window does. Elsewhere each conversation shows its own: the panel is a column of the
  /// chat on iPad and a sheet on iPhone.
  static let isWindowHosted: Bool = {
    #if os(macOS)
      return true
    #else
      return false
    #endif
  }()

  /// Whether the right panel shows.
  let panel: ConversationPanelRoute
  let views = WorkspacePanelViews()
  /// Keep projecting the panel’s bindings from making the whole window follow its visibility.
  let panelIsShown: NativeValue<Bool>
  let panelWidth: NativeValue<CGFloat?>
  let panelChoice: NativeValue<WorkspacePanelDefault?>
  /// A linked file can belong to a child while the window shows its parent’s strip.
  var linkedFileSessionID: String?
  /// The right panel's tab.
  var inspectorTab = DefaultWorkspaceTab.stored().inspectorTab
  /// The session menu's Fork.
  let forkFlow = ForkFlow()
  /// What the session's alert reports.
  let failures = ConversationFailures()
  /// The transcript the save panel is asking where to put.
  var export: TranscriptExport?
  /// The Share sheet's grants, once the session is open.
  var shareStore: ShareStore?
  /// The right panel's pull requests were read once; after that a turn's end reads them.
  @ObservationIgnored var hasReadPullRequests = false
  /// The session chat's Chat or Terminal choice.
  private let viewChoice: SessionViewChoice
  /// Brings the session's chat on screen when no pane shows it.
  private let revealChat: @MainActor () -> Void

  /// Creates the state.
  /// - Parameters:
  ///   - viewChoice: The session chat's Chat or Terminal choice.
  ///   - revealChat: Brings the session's chat on screen when no pane shows it.
  init(viewChoice: SessionViewChoice, revealChat: @escaping @MainActor () -> Void) {
    self.viewChoice = viewChoice
    self.revealChat = revealChat
    let panel = ConversationPanelRoute()
    panel.startsShown(WorkspacePanelDefault.stored().showsPanel(isSheet: false))
    self.panel = panel
    panelIsShown = NativeValue(get: { panel.isShown }, set: { panel.isShown = $0 })
    panelWidth = NativeValue(get: { panel.preferredWidth }, set: { panel.preferredWidth = $0 })
    panelChoice = NativeValue(get: { panel.choice }, set: { panel.choice = $0 })
  }

  /// Whether the session's chat shows its transcript or its agent's terminal. Choosing one
  /// from another tab also shows the chat, so the choice is never made out of sight.
  var mode: SessionViewMode {
    get { viewChoice.mode ?? .chat }
    set {
      if viewChoice.mode != newValue { viewChoice.mode = newValue }
      revealChat()
    }
  }

  /// Shows the right panel on `tab`.
  func show(_ tab: InspectorTab) {
    if inspectorTab != tab { inspectorTab = tab }
    panel.isShown = true
  }
}

extension SessionTabGroups {
  /// A session's toolbar and right-panel state in this window, for the window's life.
  /// - Parameter sessionID: The session whose tabs the window shows.
  /// - Returns: The state.
  func chrome(_ sessionID: String) -> SessionChromeState {
    if let chrome = chromes[sessionID] { return chrome }
    let chrome = SessionChromeState(viewChoice: viewChoice(sessionID)) { [weak self] in
      self?.revealChat(sessionID)
    }
    chromes[sessionID] = chrome
    return chrome
  }

  /// The window panel's binding: the shown session's own choice, so whatever the panel writes
  /// back through it reaches that session and no other; on a page without a session, a panel
  /// that never shows.
  var shownPanel: NativeValue<Bool> {
    guard let sessionID = currentSessionID else { return .constant(false) }
    return chrome(sessionID).panelIsShown
  }

  /// Brings a session's chat on screen unless a pane already shows it.
  /// - Parameter sessionID: The session.
  func revealChat(_ sessionID: String) {
    if currentGrid?.sessions.contains(sessionID) == true {
      focusGridCell(sessionID)
      return
    }
    let chat = AppTabContent.chat(sessionID: sessionID)
    let isShown = groups[sessionID]?.shownTabs.contains { $0.content == chat } ?? false
    if !isShown { showChat(sessionID) }
  }
}
