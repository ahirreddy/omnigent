import OmnigentStores
import OmnigentTerminalStores
import SwiftUI

/// "Close shell?" before a shell tab closes, as the web asks: closing ends the shell and any
/// process in it, so Close Shell deletes the terminal as well as the tab.
struct CloseShellConfirmation: ViewModifier {
  let session: ServerSession
  /// Reports a terminal that could not be ended.
  let fail: @MainActor (String) -> Void

  /// The shown session's tabs, where a shell close is asked.
  private var tabs: TabStore? { session.tabs.current }

  func body(content: Content) -> some View {
    let tabs = tabs
    content.modifier(
      ShellClosePrompt(
        pending: Binding(get: { tabs?.closingShell }, set: { tabs?.closingShell = $0 }),
        targets: { id in
          (tabs?.requestedTabs(id) ?? []).filter {
            if case .terminal = $0.content { true } else { false }
          }.map { tab in
            guard case .terminal(let sessionID, let terminalID) = tab.content,
              let store = session.terminals(of: sessionID)
            else { return nil }
            return ShellCloseTarget(store: store, terminalID: terminalID, name: tab.title)
          }
        }, close: { id in if tabs?.closingShell == id { closeShell() } })
    )
    .onChange(of: session.tabs.sideChatStopFailure) { _, failure in
      if let failure {
        fail(failure)
        session.tabs.sideChatStopFailure = nil
      }
    }
  }

  func closeShell() {
    guard let tabs, let id = tabs.closingShell else { return }
    let requested = tabs.requestedTabs(id)
    for tab in requested {
      guard case .terminal = tab.content else {
        tabs.requestClose(tab.id)
        continue
      }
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
