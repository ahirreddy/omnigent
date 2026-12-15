import Foundation
import OmnigentPlatform

extension PlaygroundModel {
  var paletteState: PaletteViewState {
    PaletteViewState(
      scope: "Mac Studio",
      sessions: sidebar.list.sessions.map {
        PaletteEntry(
          id: $0.id, title: $0.title, detail: "\($0.agentName) · \($0.preview)",
          symbol: "bubble.left.and.text.bubble.right", target: .session($0.id))
      },
      servers: [
        PaletteEntry(
          id: "studio", title: "Mac Studio", detail: "Current server", symbol: "server.rack",
          target: .server("studio")),
        PaletteEntry(
          id: "build", title: "Build Mac", detail: "Development", symbol: "server.rack",
          target: .server("build")),
      ], hasNextRequest: true)
  }

  var paletteActions: PaletteActions {
    PaletteActions { [weak self] target in
      guard let self else { return }
      switch target {
      case .recentSessions, .pickSession, .sessionCommand, .pageCommand, .focusedCommand,
        .sidebarView,
        .pullRequests, .finishReview, .discardReview, .pullRequestCommand, .featureOverrides,
        .enableQuickPick:
        break
      case .newSession: selection = .newSession
      case .session(let id): selection = .session(id)
      case .inbox: scenario = .inboxTriage
      case .nextRequest: scenario = .approvals
      case .server: scenario = .serverSettings
      case .findSession, .switchServer, .changes, .composer, .toggleTerminal, .settings,
        .searchSettings,
        .toggleSidebar, .toggleInspector, .automations, .workflows, .usage:
        break
      }
    }
  }
}

extension PlaygroundModel {
  func palette(in context: NativeViewContext) -> CommandPalette {
    let commands = SessionCommandActions(
      focusComposer: {},
      toggleViewMode: { [weak self] in
        guard let self else { return }
        self.mode = self.mode == .chat ? .terminal : .chat
      },
      openChanges: { [weak self] in
        self?.inspectorTab = .changes
        self?.showsInspector = true
      })
    let entries = PaletteCatalog.entries(state: paletteState, commands: commands)
    return CommandPalette(
      state: paletteState, commands: entries, context: context
    ) { [weak self] target in
      context.dismiss()
      self?.paletteActions.perform(target)
    }
  }
}
