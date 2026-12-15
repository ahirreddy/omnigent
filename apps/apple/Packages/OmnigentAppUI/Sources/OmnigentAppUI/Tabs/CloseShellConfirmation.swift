import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores

/// "Close shell?" before a shell tab closes, as the web asks: closing ends the shell and any
/// process in it, so Close Shell deletes the terminal as well as the tab.
struct CloseShellConfirmation {
  let session: ServerSession
  /// Reports a terminal that could not be ended.
  let fail: @MainActor (String) -> Void

  /// The shown session's tabs, where a shell close is asked.
  private var tabs: TabStore? { session.tabs.current }

  func present(in context: NativeViewContext) async {
    guard let group = tabs else { return }
    let prompt = ShellClosePrompt(
      pending: NativeValue(
        get: { tabs === group ? group.closingShell : nil },
        set: { group.closingShell = $0 }),
      targets: { id in
        group.requestedTabs(id).filter {
          if case .terminal = $0.content { true } else { false }
        }.map { tab in
          guard case .terminal(let sessionID, let terminalID) = tab.content,
            let store = session.terminals(of: sessionID)
          else { return nil }
          return ShellCloseTarget(store: store, terminalID: terminalID, name: tab.title)
        }
      }, close: { id in if tabs === group, group.closingShell == id { closeShell() } })
    await prompt.present(in: context)
  }

  func closeShell() {
    guard let tabs, let id = tabs.closingShell else { return }
    let requested = tabs.requestedTabs(id)
    for tab in requested {
      guard let shell = tabs.closeShell(tab.id),
        let terminals = session.terminals(of: shell.sessionID)?.terminals
      else { continue }
      Task {
        await terminals.delete(shell.terminalID)
        if let error = terminals.lastError {
          fail("The shell could not be closed: \(error.message)")
        }
      }
    }
    tabs.closingShell = nil
  }
}
