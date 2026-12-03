import OmnigentAppUI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentTerminalUI
import OmnigentUIComponents
import OmnigentWorkspaceUI
import SwiftUI

/// The desktop menus, with Edit > Find reaching a data table that has the keyboard. The table's
/// focused value is read here rather than in a window's root, so a focus change in the window
/// redraws the menu bar, not the whole window.
struct DesktopMenuCommands: Commands {
  @WindowCommandValue(\.showHostManager) private var showHostManager
  @WindowCommandValue(\.serverWindow) private var serverWindow
  @WindowCommandValue(\.transcriptWindow) private var transcript
  @WindowCommandValue(\.transcriptFind) private var chatFind
  let actions: DesktopCommandActions
  @WindowCommandValue(\.dataTableFind) private var tableFind

  var body: some Commands {
    OmnigentDesktopCommands(
      actions: actions,
      find: tableFind.map(ServerWindowRoot.find)
        ?? chatFind.map { search in
          ServerWindowActions.Find(
            show: { search.show(selection: ServerWindowActions.Find.selectedText) },
            next: { search.step(forward: true) },
            previous: { search.step(forward: false) },
            useSelection: {
              if let text = ServerWindowActions.Find.selectedText { search.show(selection: text) }
            })
        })
    TranscriptCommands(textSizeShortcuts: serverWindow?.actions.zoom == nil)
    CommandGroup(before: .toolbar) {
      Button("Reset Text Size") {
        if let terminal = TerminalSurfaceController.focusedSurface {
          terminal.perform("reset_font_size")
        } else if let zoom = serverWindow?.actions.zoom {
          zoom.reset()
        } else {
          transcript?.resetTextSize()
        }
      }
      .keyboardShortcut("0", modifiers: .control)
      .disabled(
        transcript == nil && serverWindow?.actions.zoom == nil
          && TerminalSurfaceController.focusedSurface == nil)
    }
    if AppEdition.current == .developerID {
      CommandGroup(after: .newItem) {
        Button("Manage Hosts…") { showHostManager?.open() }.disabled(showHostManager == nil)
      }
    }
  }
}

struct HostManagerAction {
  let open: @MainActor () -> Void
}

extension FocusedValues {
  @Entry var showHostManager: HostManagerAction?
}

struct HostManagerPresentation: ViewModifier {
  let server: URL?
  @State private var presented = false
  @Environment(\.useThisMachine) private var useThisMachine

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: $presented) {
        if let server {
          ConnectHostSheet(serverURL: server.absoluteString, useThisMachine: connect(server)) {
            presented = false
          }
        }
      }
      .focusedSceneValue(\.showHostManager, show)
  }

  private var show: HostManagerAction? {
    guard server != nil else { return nil }
    return HostManagerAction { presented = true }
  }

  private func connect(_ server: URL) -> (@MainActor () async -> String?)? {
    guard let useThisMachine else { return nil }
    return { await useThisMachine(server) }
  }
}
