import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentTestSupport
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores
@testable import OmnigentTerminalStores
@testable import OmnigentUIComponents

/// The menu commands the window's scene publishes, as the app's menu bar reads them.
@MainActor
final class SessionCommandsProbe {
  var commands: SessionCommandActions?
}

extension OffscreenWindow where Content == NSView {
  /// Read the controls inside each toolbar item in their on-screen order.
  var toolbarControls: [NSView] {
    var pending = (window.toolbar?.visibleItems ?? []).compactMap(\.view)
    var controls = [NSView]()
    while let view = pending.popLast() {
      guard !view.isHiddenOrHasHiddenAncestor else { continue }
      if !view.visibleRect.isEmpty { controls.append(view) }
      pending.append(contentsOf: view.subviews)
    }
    return controls.sorted {
      $0.convert($0.bounds, to: host).minX < $1.convert($1.bounds, to: host).minX
    }
  }

  var sessionToolbarLabels: [String] {
    toolbarControls.compactMap { control in
      ChromeWindow.labels[control.accessibilityIdentifier()]
    }
  }
}

/// A mounted window on `conv_a`, whose agent has a terminal and whose workspace lists
/// `alpha-notes.txt`, on a server that shares sessions. `conv_b`, which a side chat tab shows,
/// lists `beta-notes.txt`.
@MainActor
struct ChromeWindow {
  let screen: OffscreenWindow<NSView>
  let server: AppServer
  let session: ServerSession
  let probe: SessionCommandsProbe
  let browser: FakeBrowserHost
  let preferences: UserDefaults
  let chatTabID: String

  static let shown = "conv_a"
  static let sideChat = "conv_b"
  static let files = [shown: "alpha-notes.txt", sideChat: "beta-notes.txt"]
  /// Where the session's linked pull requests are read.
  static let pullRequests = "/v1/sessions/\(shown)/pull-requests"

  /// The session's toolbar controls, by the labels the toolbar gives them, in toolbar order:
  /// no viewers, no project tag, and no Chat / Terminal switch, which the chat's tab carries.
  static let controls = ["Session", "Share", "Right panel"]
  /// The controls' accessibility identifiers.
  static let sessionMenu = "header-session-menu"
  static let share = "header-share"
  static let panelToggle = "toggle-inspector"
  /// The labels of the toolbar's buttons that AppKit draws itself, by identifier.
  static let labels = [sessionMenu: "Session", share: "Share", panelToggle: "Right panel"]

  var tabs: TabStore { session.tabs.group(Self.shown) }
  var chrome: SessionChromeState { session.tabs.chrome(Self.shown) }
  var list: SessionListStore { session.connection.sessionList }

  private static func listing(_ file: String) -> String {
    """
    {"object":"list","base":"","data":[{"id":"\(file)",\
    "object":"session.environment.filesystem.entry","name":"\(file)","path":"\(file)",\
    "type":"file","bytes":3,"modified_at":1}],"first_id":null,"last_id":null,"has_more":false}
    """
  }

  /// A server whose two sessions list a file each, with a project to file a session in.
  private static func server() -> AppServer {
    let server = threeSessionServer()
    for (sessionID, file) in files {
      let filesystem = "/v1/sessions/\(sessionID)/resources/environments/default/filesystem"
      server.route(filesystem, .json(listing(file)))
      server.route(
        "\(filesystem)/\(file)",
        .json(
          #"{"object":"session.environment.filesystem.file_content","path":"\#(file)","content_type":"text/plain","bytes":8,"truncated":false,"encoding":"utf-8","content":"one\ntwo\n"}"#
        ))
    }
    server.route("/v1/sessions/projects", .json(#"[{"id":"p1","name":"Alpha"}]"#))
    server.route(
      "/v1/sessions/\(shown)", method: "PATCH",
      .json(sessionRow(shown, host: "mac", workspace: "/work/\(shown)", updatedAt: 30)))
    return server
  }

  static func open(width: CGFloat = 1_300, preferences stored: UserDefaults? = nil) async throws
    -> Self
  {
    let server = server()
    let connection = try await signedInStore(server)
    try await eventually("the session list") { connection.sessionList.isLoaded }
    server.route(
      pullRequests, .json(#"{"object":"list","data":[],"has_more":false,"synced":true}"#))
    server.route(
      "/v1/info",
      .json(#"{"single_user":false,"sharing_mode":"enabled","session_pull_requests":true}"#))
    // The connect read the single-user pages; Share needs the multi-user ones.
    _ = await connection.pages?.loadOffered()
    let session = ServerSession(
      connection: connection, opener: ExternalURLOpener { _ in true },
      remoteBrowser: FixtureRemoteBrowser(latency: .milliseconds(1)))
    let (probe, browser) = (SessionCommandsProbe(), FakeBrowserHost())
    let preferences = try stored ?? scratchDefaults()
    let root = AppWindowRoot(
      session: session, selection: WindowSelection(.session(shown)),
      tabContext: TabWindowContext(browser: browser), preferences: preferences)
    var context = NativeViewContext()
    context.workspaceCommands = { [weak probe] in probe?.commands = $0?.sessionCommands }
    let screen = try await titled(root.makeView(in: context), width: width, height: 700)
    // The toolbar places its items in the first layout pass after the window has them.
    screen.window.setContentSize(CGSize(width: width, height: 701))
    try await settle(screen, until: "the session's terminals") {
      session.terminalStores[shown] != nil
    }
    let terminals = try #require(session.terminalStores[shown]).terminals
    let agent = TerminalResource(
      id: "terminal_agent", sessionId: shown, terminalName: "agent", sessionKey: "1",
      running: true, environment: nil, directAttachUrl: nil, isAgentTerminal: true,
      displayLabel: "Agent")
    terminals.apply(
      terminals: [TerminalRow(terminal: agent, status: .idle)], harness: .ready(terminal: agent))
    let chat = try #require(session.tabs.group(shown).tabs.first)
    let window = Self(
      screen: screen, server: server, session: session, probe: probe, browser: browser,
      preferences: preferences, chatTabID: chat.id)
    try await settle(screen, until: "the session's toolbar controls") {
      window.sessionControls == controls
    }
    try #require(window.sessionControls == controls, "the toolbar: \(window.toolbarDescription)")
    try await settle(screen, until: "the switch on the chat's tab") {
      window.switchSides.count == 2
    }
    return window
  }

  /// The toolbar's items that are on screen, by label.
  var toolbarLabels: [String] {
    let toolbar = screen.window.toolbar
    let labels = (toolbar?.visibleItems ?? []).map(\.label)
    let buttons = screen.toolbarControls.compactMap { ($0 as? NSButton)?.accessibilityLabel() }
    return (labels + buttons).filter { !$0.isEmpty }
  }

  /// Each toolbar item's label, whether it shows and its width, and the window's, for a
  /// failure to say what the toolbar held.
  var toolbarDescription: String {
    let items = (screen.window.toolbar?.items ?? []).map { item in
      "\(item.label)|\(item.isVisible ? "shown" : "folded")|\(item.view?.frame.width ?? -1)"
    }
    return "window \(screen.window.frame.width): \(items.joined(separator: ", "))"
  }

  /// The session's controls the toolbar shows now, in order.
  var sessionControls: [String] { screen.sessionToolbarLabels }

  /// The toolbar's item objects: a switch that updates them in place keeps every one.
  var toolbarItems: [ObjectIdentifier] {
    (screen.window.toolbar?.items ?? []).map(ObjectIdentifier.init)
  }

  /// Where the titlebar's control with an accessibility identifier is (a toolbar button, or
  /// a control of the tab strip), from the top left of the window's content; `nil` when the
  /// titlebar has none.
  func controlFrame(_ identifier: String) -> CGRect? {
    let view = screen.toolbarControls.first { $0.accessibilityIdentifier() == identifier }
    return view.map { $0.convert($0.bounds, to: screen.host) }
  }

  /// Whether the titlebar has a control with this accessibility identifier.
  func hasControl(_ identifier: String) -> Bool { controlFrame(identifier) != nil }

  /// The frame of a titlebar control that must be there.
  func frame(ofControl identifier: String) throws -> CGRect {
    try #require(controlFrame(identifier), "no \(identifier) in the titlebar: \(toolbarLabels)")
  }

  /// Clicks a titlebar control, found by its identifier, with a real mouse down and up.
  func click(control identifier: String) throws {
    let frame = try frame(ofControl: identifier)
    let point = CGPoint(x: frame.midX, y: frame.midY)
    try screen.click(point)
    screen.settle(0.2)
  }

  /// Opens the session menu and chooses `title` in it, at any depth.
  func chooseInSessionMenu(_ title: String) throws {
    let frame = try frame(ofControl: Self.sessionMenu)
    let menu = try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
    try screen.choose(title, in: menu)
    screen.settle(0.2)
  }

  /// The two mode buttons on the session’s chat tab, left to right.
  var switchSides: [CGRect] {
    let identifiers = [SessionViewMode.chat, .terminal].map(TabViewModeSwitch.identifier)
    return screen.toolbarControls.compactMap { view in
      guard identifiers.contains(view.accessibilityIdentifier()) else {
        return nil
      }
      return view.convert(view.bounds, to: screen.host)
    }
  }

  /// Clicks the Chat or the Terminal side of the switch on the session's chat tab.
  func click(mode: SessionViewMode) throws {
    let sides = switchSides
    try #require(sides.count == 2, "the mode switch in \(toolbarLabels)")
    for frame in sides {
      #expect(abs(frame.width - TabViewModeSwitch.side.width) < 1)
      #expect(abs(frame.height - TabViewModeSwitch.side.height) < 1)
    }
    let frame = sides[mode == .chat ? 0 : 1]
    try screen.click(CGPoint(x: frame.midX, y: frame.midY))
    screen.settle(0.2)
  }

  /// Opens a tab of `content` in the session's strip, focused, and lets the window show it.
  @discardableResult
  func show(_ content: AppTabContent) async throws -> AppTab {
    let tab = try #require(session.tabs.open(content))
    try await pause(screen, .milliseconds(300))
    return tab
  }

  /// The right panel's split view, beside the tabs: not the sidebar's. Built once the panel
  /// first shows.
  var panelSplit: NSSplitView? {
    screen.allViews.compactMap { $0 as? NSSplitView }.first {
      $0.delegate is InspectorSplitController
    }
  }

  /// The right panel's column while it shows.
  var panelColumn: NSView? {
    guard let split = panelSplit, !split.isSubviewCollapsed(split.arrangedSubviews[1]) else {
      return nil
    }
    return split.arrangedSubviews[1]
  }

  /// Waits for the right panel's column to finish opening.
  func settleUntilPanelOpen(_ why: String = "the right panel to open") async throws {
    try await settle(screen, until: why) {
      guard let controller = panelSplit?.delegate as? InspectorSplitController,
        let item = controller.splitViewItems.last, let panelColumn
      else { return false }
      return panelColumn.frame.width >= item.minimumThickness
    }
  }

  /// Waits for the right panel's column to finish closing.
  func settleUntilPanelClosed(_ why: String = "the right panel to close") async throws {
    try await settle(screen, until: why) { panelColumn == nil }
  }

  /// How many right panels the window has built, shown or not.
  var panelSplits: Int {
    screen.allViews.compactMap { $0 as? NSSplitView }.count {
      $0.delegate is InspectorSplitController
    }
  }

  /// The right panel's frame, from the top left of the window's content.
  func panelFrame() throws -> CGRect {
    let column = try #require(panelColumn, "the right panel is not shown")
    return column.convert(column.bounds, to: screen.host)
  }

  /// Puts `tab` in the trailing pane beside the session's chat and focuses `focus`.
  func split(with tab: AppTab, focus: TabPane) async throws {
    tabs.show(tab.id, in: .trailing)
    tabs.show(chatTabID, in: .leading)
    tabs.focus(focus)
    try await pause(screen, .milliseconds(400))
    try #require(tabs.splitState != nil, "the window is split")
  }
}
