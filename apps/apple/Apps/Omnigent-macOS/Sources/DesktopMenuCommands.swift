import AppKit
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentBrowser
import OmnigentDesktop
import OmnigentPlatform
import OmnigentTerminalUI
import OmnigentUIComponents
import OmnigentWorkspaceUI

struct DesktopMenuCommands {
  @WindowCommandValue(\.showHostManager) private var showHostManager
  @WindowCommandValue(\.serverWindow) private var serverWindow
  @WindowCommandValue(\.transcriptWindow) private var transcript
  @WindowCommandValue(\.transcriptFind) private var chatFind
  let actions: DesktopCommandActions

  static func action(if enabled: Bool, _ perform: @escaping @MainActor () -> Void)
    -> (@MainActor () -> Void)?
  {
    if enabled { return perform }
    return nil
  }
  func install(services: AppServices) {
    let workspace = OmnigentCommands(
      context: { [weak services] in
        guard var context = NativeViewContext.activeWorkspace else { return nil }
        context.tabCommands = services?.menuTabCommands(in: NSApp.keyWindow) ?? context.tabCommands
        return context
      }, closeWindow: { NSApp.keyWindow?.performClose(nil) })
    var additions = OmnigentDesktopCommands.Additions()
    additions.file = { appendFile(to: $0, workspace: workspace) }
    additions.view = { appendView(to: $0, workspace: workspace) }
    additions.menus = [
      BrowserTabMenu(includesFindAndZoom: false) {
        NativeViewContext.activeWorkspace?.activeBrowserTab
      },
      workspace.menu("Tab", groups: [.tabs, .aliases]),
      workspace.menu("Navigate", groups: [.navigate]),
      workspace.menu("Conversation", groups: [.conversation]),
    ]
    if DebugCommands.isEnabled { additions.menus.append(DebugCommands().menu()) }
    OmnigentDesktopCommands(actions: actions, find: { find() }).install(including: additions)
  }
  private func find() -> ServerWindowActions.Find? {
    if let table = DataTableFindActions.active(in: NSApp.keyWindow) {
      return ServerWindowRoot.find(table)
    }
    guard let search = chatFind else { return nil }
    return ServerWindowActions.Find(
      show: { search.show(selection: ServerWindowActions.Find.selectedText) },
      next: { search.step(forward: true) }, previous: { search.step(forward: false) },
      useSelection: {
        if let text = ServerWindowActions.Find.selectedText { search.show(selection: text) }
      })
  }
  private func appendFile(to menu: NSMenu, workspace: OmnigentCommands) {
    workspace.append(.newTab, to: menu)
    if AppEdition.current == .developerID {
      menu.desktopAction("Manage Hosts…", perform: showHostManager?.open)
    }
    menu.addItem(.separator())
    workspace.append(.close, to: menu)
  }
  private func appendView(to menu: NSMenu, workspace: OmnigentCommands) {
    menu.addItem(.separator())
    TranscriptCommands(textSizeShortcuts: serverWindow?.actions.zoom == nil).append(to: menu)
    let enabled =
      transcript != nil || serverWindow?.actions.zoom != nil
      || TerminalSurfaceController.focusedSurface != nil
    menu.desktopAction(
      "Reset Text Size", key: "0", modifiers: .control,
      perform: Self.action(if: enabled) { resetTextSize() })
    BrowserCommands().append(to: menu)
    workspace.append(.sessionList, to: menu)
    workspace.append(.split, to: menu)
  }
  private func resetTextSize() {
    if let terminal = TerminalSurfaceController.focusedSurface {
      terminal.perform("reset_font_size")
    } else if let zoom = serverWindow?.actions.zoom {
      zoom.reset()
    } else {
      transcript?.resetTextSize()
    }
  }
}

struct HostManagerAction {
  let open: @MainActor () -> Void
  init(server: URL, in context: NativeViewContext) {
    let connect: (@MainActor () async -> String?)?
    if let useThisMachine = context.useThisMachine {
      connect = { await useThisMachine(server) }
    } else {
      connect = nil
    }
    open = {
      context.presentSheet("Manage Hosts", size: CGSize(width: 720, height: 600), showsDone: false)
      { sheet in
        ConnectHostSheet(
          serverURL: server.absoluteString, useThisMachine: connect, close: sheet.dismiss
        ).makeView(in: sheet)
      }
    }
  }
}

extension NativeViewContext {
  private enum HostManagerKey: NativeContextKey {
    static let defaultValue: HostManagerAction? = nil
  }
  var showHostManager: HostManagerAction? {
    get { self[HostManagerKey.self] }
    set { self[HostManagerKey.self] = newValue }
  }
}
