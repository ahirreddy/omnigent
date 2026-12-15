import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A user shell in a tab. The surface lives in the session's ``TerminalStore``, so switching
/// tabs keeps its screen and scrollback. It attaches once the conversation header has the
/// caller's permission level (below owner attaches read-only).
struct TerminalTabView: PageAdapter {
  let session: ServerSession
  let sessionID: String
  let terminalID: String
  let showChat: @MainActor () -> Void

  var opener: TerminalLinkOpener?
  var local = MountedTerminal()
  var identity: AnyHashable {
    TabPageOwner(session, sessionID, terminalID)
  }

  final class MountedTerminal {
    var view: SessionTerminalView?
    var attempt: Attempt?
    #if os(iOS)
      let body = NativeSlot()
      let column = NativeStack()
      let actions = NativeSlot()
    #endif
  }

  struct Attempt: Equatable {
    let store: ObjectIdentifier
    let permission: Int64?
    let hostID: String?
  }

  private var store: TerminalStore? { session.terminals(of: sessionID) }
  private var header: OmnigentCoreFFI.SessionHeader? {
    session.connection.openConversation(sessionID)?.header
  }

  func render(in page: PageAdapterContent<Self>) {
    let context = page.context
    page.identify("terminal-tab")
    if page.isVisible {
      if let store {
        page.load("terminals", key: ObjectIdentifier(store)) { store.terminals.refresh() }
      }
      attach()
      if context.isActiveTabPane {
        context.sessionTitle?(row?.terminal.displayLabel ?? "Terminal", sessionTitle)
      }
    }
    #if os(iOS)
      if local.column.subviews.isEmpty {
        local.column.append(local.actions)
        local.column.append(local.body, share: 1)
      }
      if context.isActiveTabPane {
        let line = NativeStack(.horizontal, spacing: 8, insets: .init(horizontal: 12, vertical: 6))
        line.appendSpace()
        let back = ContentAction(
          "Show Chat", symbol: TabKind.chat.systemImage, in: context, action: showChat)
        back.explain("Show this session's chat")
        line.append(back.named("terminal-tab-chat"))
        local.actions.content = line
      } else {
        local.actions.content = nil
      }
    #endif
    if let view = local.view {
      view.openTerminalURL = opener
      view.isEnabled = context.isEnabled
      #if os(iOS)
        local.body.content = view
        page.show(local.column)
      #else
        page.show(view)
      #endif
      view.updateFocus(isShown: page.isVisible, isActive: context.isActiveTabPane)
    } else {
      pending(in: page)
    }
  }

  private func pending(in page: PageAdapterContent<Self>) {
    var actions: [NativeView] = []
    #if os(iOS)
      if page.context.isActiveTabPane {
        actions = [
          ContentAction(
            "Show Chat", symbol: TabKind.chat.systemImage, in: page.context, action: showChat
          ).named("terminal-tab-chat")
        ]
      }
    #endif
    if let error = store?.lastError {
      page.unavailable(
        "Terminal Unavailable", symbol: "exclamationmark.triangle",
        message: String(describing: error), actions: actions)
    } else if store?.terminals.rows.isEmpty == false, row == nil {
      page.unavailable(
        "Terminal Closed", symbol: "terminal",
        message: "This terminal is no longer running in the session.", actions: actions)
    } else {
      let loading = LoadingCaptionView(title: "Attaching the terminal\u{2026}")
      #if os(iOS)
        local.body.content = loading
        page.show(local.column)
      #else
        page.show(loading)
      #endif
    }
  }

  func stop() {
    local.view?.updateFocus(isShown: false, isActive: false)
  }

  private var row: TerminalRow? {
    store?.terminals.rows.first { $0.terminal.id == terminalID }
  }

  private var sessionTitle: String {
    session.connection.sessionList.sessionWithoutActivity(sessionID)?.title ?? ""
  }

  private func attach() {
    guard local.view == nil, let store, let header else { return }
    let attempt = Attempt(
      store: ObjectIdentifier(store), permission: header.permissionLevel,
      hostID: header.settings?.hostId)
    guard local.attempt != attempt else { return }
    local.attempt = attempt
    if let controller = store.controller(
      for: terminalID, permissionLevel: attempt.permission, hostID: attempt.hostID)
    {
      local.view = SessionTerminalView(controller: controller, opener: opener)
    }
  }
}

struct TabPageOwner: Hashable {
  let owner: ObjectIdentifier?
  let sessionID: String
  let pageID: String

  init(_ owner: AnyObject?, _ sessionID: String, _ pageID: String) {
    self.owner = owner.map(ObjectIdentifier.init)
    self.sessionID = sessionID
    self.pageID = pageID
  }
}

/// A side question from the transcript in its own tab.
struct SideChatTabContainer: PageAdapter {
  let session: ServerSession
  let sessionID: String
  let rowID: String
  let showChat: @MainActor () -> Void

  var identity: AnyHashable { TabPageOwner(session, sessionID, rowID) }
  var local: Void = ()

  func render(in page: PageAdapterContent<Self>) {
    let panel = session.panel(of: sessionID)
    let viewState = state
    page.show(
      SideChatPage(
        content: SideChatTabView(state: viewState, openConversation: showChat),
        links: PullRequestAdapter.chatReferences(panel)))
    if case .loaded(_, let answer) = viewState.phase, answer?.contains("#") == true {
      page.load("references", key: viewState.phase) { await panel?.loadChatReferenceInfo() }
    }
  }

  struct SideChatPage: PageContent {
    let content: SideChatTabView
    let links: ChatPullRequestReferences

    func makeView(in context: NativeViewContext) -> NativeView {
      content.makeView(in: context.setting(\.chatPullRequestScope, links))
    }
    func update(_ view: NativeView, in context: NativeViewContext) {
      content.update(view, in: context.setting(\.chatPullRequestScope, links))
    }
  }

  private var state: SideChatTabState {
    let title =
      session.connection.sessionList.sessionWithoutActivity(sessionID)?.title ?? "the conversation"
    guard let conversation = session.connection.openConversation(sessionID) else {
      return SideChatTabState(phase: .loading, sessionTitle: title)
    }
    // The watched row alone: reading `rows` would re-render this tab for every streamed delta.
    guard let activity = conversation.watchRow(rowID).row?.activity else {
      return SideChatTabState(
        phase: conversation.header == nil ? .loading : .unavailable, sessionTitle: title)
    }
    let question = Self.detail("question", in: activity) ?? activity.summary
    return SideChatTabState(
      phase: .loaded(question: question, answer: Self.detail("answer", in: activity)),
      sessionTitle: title)
  }

  static func detail(_ id: String, in activity: OmnigentCoreFFI.Activity) -> String? {
    activity.details.first { $0.id == id }?.text
  }
}

/// A browser tab: the browser host's page, or why there is none.
struct BrowserTabContainer: PageAdapter {
  let host: (any BrowserTabHosting)?
  let tab: AppTab
  let browserID: UUID
  let navigation: BrowserTabNavigation
  let changed: @MainActor () -> Void

  var identity: AnyHashable { TabPageOwner(host, "", browserID.uuidString) }
  var local = MountedBrowser()

  func render(in page: PageAdapterContent<Self>) {
    guard let host else {
      page.unavailable(
        "Browser Unavailable", symbol: "globe",
        message: "This build of the app has no browser.")
      return
    }
    if page.isVisible {
      local.show(in: page.context, host: host) {
        host.content(
          for: browserID, restoring: tab.browserState, navigation: navigation,
          in: page.context, onChange: changed)
      }
    }
    if let view = local.view { page.show(view) }
  }

  func stop() { local.hide(host: host) }
}

/// Browser pages keep their native controls and yield menu commands when hidden.
final class MountedBrowser {
  private(set) var view: NativeView?
  private var context: NativeViewContext?

  func show(in context: NativeViewContext, host: any BrowserTabHosting, make: () -> NativeView?) {
    self.context = context
    if let view {
      host.update(view, in: context)
    } else {
      view = make()
    }
  }

  func hide(host: (any BrowserTabHosting)?) {
    guard let view, var context else { return }
    context.isTabContentHidden = true
    context.isActiveTabPane = false
    host?.update(view, in: context)
    self.context = nil
  }
}

/// An agent's browser for a session, read-only.
struct AgentBrowserTabContainer: PageAdapter {
  let host: (any BrowserTabHosting)?
  let sessionID: String
  let showChat: @MainActor () -> Void
  var identity: AnyHashable { TabPageOwner(host, sessionID, "agent") }
  var local = MountedBrowser()

  func render(in page: PageAdapterContent<Self>) {
    if page.isVisible, let host {
      local.show(in: page.context, host: host) {
        host.agentContent(for: sessionID, in: page.context)
      }
    }
    if let view = local.view {
      page.show(view)
    } else {
      page.unavailable(
        "No Agent Browser", symbol: TabKind.agentBrowser.systemImage,
        message: "Pages the agent opens for this session appear here while it browses.",
        actions: [ContentAction("Show Chat", in: page.context, action: showChat)])
    }
  }

  func stop() { local.hide(host: host) }
}
