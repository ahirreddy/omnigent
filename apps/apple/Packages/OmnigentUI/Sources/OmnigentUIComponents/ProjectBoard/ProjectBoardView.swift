public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A project's board (the web's project home): its sessions as cards in five status lanes, Draft,
/// Needs attention, Working, Unread and Done. Lanes follow live status; dragging a card between
/// Unread and Done marks it read or unread, and any other drop snaps back. The header names the
/// project with its settings and menu, filters the cards and floats New session's composer over
/// the lanes. A card opens its session; its quick view opens the session beside the lanes. On a
/// phone one lane shows at a time, and New session opens the full composer.
public struct ProjectBoardView {
  let state: ProjectBoardViewState
  let actions: ProjectBoardActions
  let projectActions: SidebarActions
  let composer: () -> NativeView
  let quickView: (String) -> NativeView

  /// Creates the page.
  /// - Parameters:
  ///   - state: The project, its lanes and what is open.
  ///   - actions: What the board does.
  ///   - projectActions: The sidebar's project actions: settings, rename and delete.
  ///   - composer: New session's composer, filed in the project, floated over the lanes.
  ///   - quickView: A session's chat, beside the lanes.
  public init(
    state: ProjectBoardViewState, actions: ProjectBoardActions, projectActions: SidebarActions,
    composer: @escaping () -> NativeView,
    quickView: @escaping (String) -> NativeView
  ) {
    self.state = state
    self.actions = actions
    self.projectActions = projectActions
    self.composer = composer
    self.quickView = quickView
  }

  /// A phone shows one lane at a time.
  /// The native board preserves the current lane and the visible conversations.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ProjectBoardPane(self, in: context)
  }

  /// Applies the latest columns and actions in place.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ProjectBoardPane)?.show(self, in: context)
  }

  /// A card's menu: the sidebar row's actions that change the board, with read and unread for
  /// every unread session it stands for.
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
