import CoreGraphics
public import Foundation
import OSLog
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentRemoteBrowser
public import OmnigentStores
public import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
// Sub-agents and forked side chats live in tabs of their parent session's strip, never top-level.
nonisolated struct ListedChild: Hashable, Sendable {
  let id: String
  let name: String
  let isSideChat: Bool
}
extension ConversationStore {
  var listedChildren: [ListedChild] {
    sections.compactMap { section in
      guard section.id.hasPrefix("child-"), let id = section.sessionId else { return nil }
      return ListedChild(
        id: id, name: section.detail("child-name") ?? section.title,
        isSideChat: section.detail("kind") == "side_chat")
    }
  }
}
struct KnownChildren {
  private(set) var parents: [String: String] = [:]
  private(set) var names: [String: String] = [:]
  private(set) var sideChats: Set<String> = []
  init(_ conversations: [ConversationStore]) {
    for conversation in conversations {
      for child in conversation.listedChildren {
        (parents[child.id], names[child.id]) = (conversation.sessionID, child.name)
        if child.isSideChat { sideChats.insert(child.id) }
      }
      for node in conversation.tools.agentTree?.nodes ?? [] {
        if let parentID = node.parentId { parents[node.sessionId] = parentID }
        names[node.sessionId] = node.name
        if node.isSideChat { sideChats.insert(node.sessionId) }
      }
    }
  }
  static func nameRequesters(
    _ cards: inout [OmnigentUIComponents.DecisionCard], in ancestor: String,
    connection: ConnectionStore
  ) {
    guard cards.contains(where: { $0.isMirrored && $0.carryingSessionId == ancestor }) else {
      return
    }
    let (known, list) = (Self(Array(connection.conversations.values)), connection.sessionList)
    for index in cards.indices {
      let card = cards[index]
      guard card.isMirrored, card.carryingSessionId == ancestor,
        known.runs(card.targetSessionId, under: ancestor, listedParent: list.parent(of:))
      else { continue }
      cards[index].requesterName =
        known.names[card.targetSessionId]
        ?? list.sessionWithoutActivity(card.targetSessionId)?.title
    }
  }
  func runs(_ sessionID: String, under ancestorID: String, listedParent: (String) -> String?)
    -> Bool
  {
    var current = sessionID
    for _ in 0..<32 {
      guard let parent = parents[current] ?? listedParent(current) else { return false }
      if parent == ancestorID { return true }
      current = parent
    }
    return false
  }
}
final class ForkedSideChats {
  typealias WaitID = UUID
  typealias Withdraw = @MainActor () -> Void
  private struct Wait {
    let id: WaitID
    let before: Set<String>
    let forked: @MainActor (String) -> Void
    let late: @MainActor () -> Void
    let gaveUp: @MainActor () -> Void
    let timeout: Task<Void, Never>
    var isLate = false
    func takes(_ child: ListedChild) -> Bool {
      !before.contains(child.id) && (!isLate || child.isSideChat)
    }
  }
  private struct Parent {
    var paired: Set<String> = []
    var waits: [Wait] = []
    var watch: Task<Void, Never>?
  }
  private var parents: [String: Parent] = [:]
  var patience: Duration = .seconds(60)
  @discardableResult func awaitFork(
    of conversation: ConversationStore, late: @escaping @MainActor () -> Void = {},
    gaveUp: @escaping @MainActor () -> Void, forked: @escaping @MainActor (String) -> Void
  ) -> WaitID {
    let (parentID, id, patience) = (conversation.sessionID, WaitID(), patience)
    let timeout = Task { [weak self] in
      if (try? await Task.sleep(for: patience)) != nil { self?.lapse(id, of: parentID) }
    }
    var parent = parents[parentID] ?? Parent()
    parent.waits.append(
      Wait(
        id: id, before: Set(conversation.listedChildren.map(\.id)), forked: forked, late: late,
        gaveUp: gaveUp, timeout: timeout))
    if parent.watch == nil {
      parent.watch = Task { [weak self] in
        for await children in Observations({ conversation.listedChildren }) {
          guard !Task.isCancelled, let self else { return }
          pair(children, of: parentID)
        }
      }
    }
    parents[parentID] = parent
    return id
  }
  func cancel(_ id: WaitID, of parentID: String) {
    guard var parent = parents[parentID],
      let index = parent.waits.firstIndex(where: { $0.id == id })
    else { return }
    parent.waits.remove(at: index).timeout.cancel()
    keep(parent, for: parentID)
  }
  func sessionClosed(_ parentID: String) {
    guard let parent = parents.removeValue(forKey: parentID) else { return }
    parent.watch?.cancel()
    for wait in parent.waits {
      wait.timeout.cancel()
      wait.gaveUp()
    }
  }
  func isLate(_ id: WaitID, of parentID: String) -> Bool {
    parents[parentID]?.waits.contains { $0.id == id && $0.isLate } == true
  }
  private func pair(_ children: [ListedChild], of parentID: String) {
    guard var parent = parents[parentID] else { return }
    var paired: [(wait: Wait, childID: String)] = []
    for child in children where !parent.paired.contains(child.id) {
      guard let index = parent.waits.firstIndex(where: { $0.takes(child) }) else { continue }
      parent.paired.insert(child.id)
      paired.append((parent.waits.remove(at: index), child.id))
    }
    keep(parent, for: parentID)
    for (wait, childID) in paired {
      wait.timeout.cancel()
      wait.forked(childID)
    }
  }
  private func lapse(_ id: WaitID, of parentID: String) {
    guard var parent = parents[parentID],
      let index = parent.waits.firstIndex(where: { $0.id == id })
    else { return }
    parent.waits[index].isLate = true
    parents[parentID] = parent
    parent.waits[index].late()
  }
  private func keep(_ parent: Parent, for parentID: String) {
    if parent.waits.isEmpty {
      parent.watch?.cancel()
      parents[parentID] = nil
    } else {
      parents[parentID] = parent
    }
  }
}
extension WindowTabs {
  func open(_ content: AppTabContent, in ownerID: String, title: String? = nil) {
    groups.group(ownerID).open(content, title: title)
    groups.show(.session(ownerID))
  }
  func openChild(
    _ childID: String, from sourceID: String, in ownerID: String,
    apart: (@MainActor (String) -> Void)? = nil
  ) {
    let known = knownChildren(of: ownerID, and: sourceID)
    let isSideChat = known.sideChats.contains(childID)
    let isShown = groups.group(ownerID).tabs.contains { $0.content.conversationID == childID }
    if let apart, !isSideChat, !isShown {
      apart(childID)
      return
    }
    groups.openChild(childID, in: ownerID, isSideChat: isSideChat, name: known.names[childID])
    groups.show(.session(ownerID))
  }
  func moveToNewWindow(_ id: String, from store: TabStore) -> (@MainActor () -> Void)? {
    guard let openInNewWindow, let childID = store.tab(id)?.content.ownWindowSessionID else {
      return nil
    }
    return { if store.detach(id) != nil { openInNewWindow(childID) } }
  }
  func openSession(
    _ sessionID: String, from sourceID: String, in ownerID: String,
    openChild: @MainActor (String) -> Void
  ) {
    let list = session.connection.sessionList
    if sessionID == ownerID {
      groups.showChat(ownerID)
    } else if knownChildren(of: ownerID, and: sourceID).runs(
      sessionID, under: ownerID, listedParent: { list.parent(of: $0) })
    {
      openChild(sessionID)
    } else {
      groups.show(.session(sessionID))
    }
  }
  func showConversation(_ sessionID: String, fromTab tabID: String) {
    let ownerID = groups.tab(tabID)?.sessionID ?? sessionID
    if ownerID == sessionID {
      groups.showChat(sessionID)
    } else {
      openChild(sessionID, from: ownerID, in: ownerID)
    }
  }
  func awaitForkedSideChat(of sessionID: String, in ownerID: String) -> ForkedSideChats.WaitID? {
    guard let conversation = session.connection.openConversation(sessionID) else { return nil }
    let groups = groups
    return session.forkedSideChats.awaitFork(
      of: conversation, gaveUp: {},
      forked: { groups.openChild($0, in: ownerID, isSideChat: true, name: nil) })
  }
  func openPendingSideChat(
    _ sessionID: String, draft: String, sendNow: Bool, replacing id: String? = nil
  ) {
    guard
      let tab = show(
        .sideChatSession(parentID: sessionID, childID: nil), in: sessionID, replacing: id)
    else { return }
    session.sideChatDrafts.update(tab.id) { $0.text = draft }
    if sendNow {
      PendingSideChatTab.start(session: session, tabID: tab.id, parentID: sessionID, fail: fail)
    }
  }
  private func knownChildren(of ownerID: String, and sourceID: String) -> KnownChildren {
    KnownChildren(Set([ownerID, sourceID]).compactMap(session.connection.openConversation))
  }
}
extension SessionTabGroups {
  @discardableResult func openChild(
    _ childID: String, in ownerID: String, isSideChat: Bool, name: String?, select: Bool = true
  ) -> AppTab {
    let group = group(ownerID)
    if let shown = group.tabs.first(where: { $0.content.conversationID == childID }) {
      if select { group.select(shown.id) }
      return shown
    }
    let content: AppTabContent =
      isSideChat
      ? .sideChatSession(parentID: ownerID, childID: childID)
      : .subagent(parentID: ownerID, childID: childID)
    return group.open(content, select: select, title: isSideChat ? nil : name)
  }
  func bindSideChat(_ tabID: String, to childID: String, of parentID: String) {
    guard let (ownerID, _) = tab(tabID) else {
      openChild(childID, in: parentID, isSideChat: true, name: nil, select: false)
      return
    }
    let group = group(ownerID)
    if let shown = group.tabs.first(where: { $0.content.conversationID == childID }) {
      let wasSelected = group.selectedID == tabID
      group.close(tabID)
      if wasSelected { group.select(shown.id) }
    } else {
      group.replace(tabID, with: .sideChatSession(parentID: parentID, childID: childID))
    }
  }
}
struct SessionChatPage: PageContent {
  let chat: ConversationContainer
  let session: ServerSession
  let ownerID: String
  let source: String?
  func makeView(in context: NativeViewContext) -> NativeView {
    let (surface, stack) = (ChatSurface(content: nil), NativeStack())
    stack.append(surface.discovery, fixed: 0)
    stack.append(surface.chatSlot, share: 1)
    surface.content = stack
    let drop = SessionGridDropView(content: surface)
    update(drop, in: context)
    return drop
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let drop = view as? SessionGridDropView, let surface = drop.content as? ChatSurface
    else { return }
    let target = chat.conversation.sessionID
    drop.configure(account: session.tabs.gridAccount) { [tabs = session.tabs] in
      tabs.gridSplit($0, beside: target, edge: $1)
    }
    if let existing = surface.chatSlot.content, surface.conversation === chat.conversation {
      chat.update(existing, in: context)
    } else {
      surface.conversation = chat.conversation
      surface.chatSlot.content = chat.makeView(in: context)
    }
    let discovery = DiscoverSideChats(
      session: session, conversation: chat.conversation, ownerID: ownerID)
    let background = source != nil ? context.setting(\.isTabContentHidden, true) : context
    if let host = surface.discovery.content {
      discovery.update(host, in: background)
    } else if source == nil {
      surface.discovery.content = discovery.makeView(in: background)
    }
  }
  private final class ChatSurface: NativeSlot {
    let chatSlot = NativeSlot(content: nil)
    let discovery = NativeSlot(content: nil)
    weak var conversation: ConversationStore?
  }
}
struct DiscoverSideChats: PageAdapter {
  let session: ServerSession
  let conversation: ConversationStore
  let ownerID: String
  private struct Scope: Hashable {
    var server: ConnectedServer
    var parentID: String
    var ownerID: String
  }
  private var scope: Scope? {
    guard session.tabs.page == .session(ownerID), let server = session.connection.connectedServer,
      SessionToolsAdapter.offersSideChat(conversation)
    else { return nil }
    return Scope(server: server, parentID: conversation.sessionID, ownerID: ownerID)
  }
  var identity: AnyHashable { TabPageOwner(session, conversation.sessionID, ownerID) }
  func render(in page: PageAdapterContent<Self>) {
    let scope = scope
    page.load("side chats", key: scope) {
      guard let scope, let group = session.tabs.groups[scope.ownerID],
        let core = session.connection.core
      else { return }
      do {
        let ids = try await core.listSideChats(sessionId: scope.parentID)
        guard !Task.isCancelled, self.scope == scope, group === session.tabs.groups[scope.ownerID]
        else { return }
        group.restoreSideChats(ids, ownerID: scope.ownerID)
      } catch  where !Task.isCancelled {
        Logger(subsystem: "ai.omnigent.app", category: "side-chats").debug(
          "Side chat discovery failed: \(String(describing: error), privacy: .private)")
      } catch {}
    }
  }
}
extension TabStore {
  func restoreSideChats(_ ids: [String], ownerID: String) {
    var known = Set(tabs.compactMap(\.content.conversationID)).union(dismissedSideChats)
    var count = tabs.count { if case .sideChatSession = $0.content { true } else { false } }
    for id in ids where count < 20 && known.insert(id).inserted {
      open(.sideChatSession(parentID: ownerID, childID: id), placement: .end, select: false)
      count += 1
    }
  }
}
extension ServerSession {
  private typealias ChildPlacement = (ownerID: String, isSideChat: Bool, name: String?)
  /// Shows the session a deep link or notification names, its chat in front.
  @discardableResult
  public func showLinkedSession(_ sessionID: String) async -> SidebarDestination {
    show(sessionID, placement: await childPlacement(of: sessionID))
  }
  private func show(_ sessionID: String, placement: ChildPlacement?) -> SidebarDestination {
    guard let placement else {
      tabs.showChat(sessionID)
      return .session(sessionID)
    }
    tabs.openChild(
      sessionID, in: placement.ownerID, isSideChat: placement.isSideChat, name: placement.name)
    tabs.show(.session(placement.ownerID))
    return .session(placement.ownerID)
  }
  /// Opens the linked conversation and its own workspace document, even in a parent's tab strip.
  public func showLinkedFile(_ path: String, commentID: String?, in sessionID: String) async
    -> SidebarDestination?
  {
    guard let account = connection.connectedServer?.accountId else { return nil }
    let placement = await childPlacement(of: sessionID)
    guard connection.connectedServer?.accountId == account else { return nil }
    let destination = show(sessionID, placement: placement)
    if case .session(let ownerID) = destination, SessionChromeState.isWindowHosted {
      let chrome = tabs.chrome(ownerID)
      chrome.linkedFileSessionID = ownerID == sessionID ? nil : sessionID
      chrome.panel.choice = .open
    }
    if workspaces[sessionID] == nil { open(sessionID) }
    if let workspace = workspaces[sessionID] {
      Task { await workspace.open(.file(path: path, line: nil), commentID: commentID) }
    }
    return destination
  }
  private func childPlacement(of sessionID: String) async -> ChildPlacement? {
    if let known = knownPlacement(of: sessionID) { return known }
    guard connection.sessionList.sessionWithoutActivity(sessionID) == nil,
      let core = connection.core
    else { return nil }
    let tree: AgentTree
    do { tree = try await core.agentTree(sessionId: sessionID) } catch {
      Logger(subsystem: "ai.omnigent.app", category: "tabs").error(
        "A linked session's parent is unknown: \(String(describing: error), privacy: .public)")
      return nil
    }
    guard tree.rootId != sessionID else { return nil }
    let node = tree.nodes.first { $0.sessionId == sessionID }
    return (tree.rootId, node?.isSideChat ?? false, node?.name)
  }
  private func knownPlacement(of sessionID: String) -> ChildPlacement? {
    for (ownerID, group) in tabs.groups {
      if let tab = group.tabs.first(where: { $0.content.discoverableChildID == sessionID }) {
        if case .sideChatSession = tab.content { return (ownerID, true, nil) }
        return (ownerID, false, tab.title)
      }
    }
    let known = KnownChildren(openSessionIDs.compactMap(connection.openConversation))
    let (list, connection) = (connection.sessionList, connection)
    let parent: (String) -> String? = { id in
      if let parent = known.parents[id] ?? list.parent(of: id) { return parent }
      let settings = connection.openConversation(id)?.header?.settings
      return [settings?.parentId, settings?.sideChatSourceId].lazy.compactMap(\.self).first {
        !$0.isEmpty && $0 != id
      }
    }
    guard var ownerID = parent(sessionID) else { return nil }
    for _ in 0..<32 {
      guard let next = parent(ownerID), next != sessionID else { break }
      ownerID = next
    }
    let settings = connection.openConversation(sessionID)?.header?.settings
    return (
      ownerID, known.sideChats.contains(sessionID) || settings?.isSideChat == true,
      known.names[sessionID]
    )
  }
}
extension PendingSideChatView: PageContent {}
@Observable final class SideChatDrafts {
  struct Draft: Equatable {
    var text = ""
    var isStarting = false
    var failure: String?
    var asked: String?
    var isLate = false
    var model: String?
    var effort: String?
    mutating func giveBack(_ reason: String) {
      if let asked { text = text.isEmpty ? asked : "\(asked)\n\n\(text)" }
      (asked, isStarting, isLate, failure) = (nil, false, false, reason)
    }
  }
  private(set) var drafts: [String: Draft] = [:]
  func draft(_ tabID: String) -> Draft { drafts[tabID] ?? Draft() }
  func update(_ tabID: String, _ change: (inout Draft) -> Void) {
    var draft = draft(tabID)
    change(&draft)
    if drafts[tabID] != draft { drafts[tabID] = draft }
  }
  func remove(_ tabID: String) { if drafts[tabID] != nil { drafts[tabID] = nil } }
}
struct SideChatNumbers {
  private var titles: [String: String] = [:]
  init(_ tabs: [AppTab]) {
    var counts: [String: Int] = [:]
    for tab in tabs {
      guard case .sideChatSession(let parentID, _) = tab.content else { continue }
      counts[parentID, default: 0] += 1
      titles[tab.id] = "\(TabKind.sideChat.label) \(counts[parentID, default: 1])"
    }
  }
  subscript(_ tabID: String) -> String? { titles[tabID] }
}
struct PendingSideChatTab: PageAdapter {
  let session: ServerSession
  let tabID: String
  let parentID: String
  let fail: @MainActor (String) -> Void
  var identity: AnyHashable { TabPageOwner(session, parentID, tabID) }
  func render(in page: PageAdapterContent<Self>) {
    let (drafts, tabID) = (session.sideChatDrafts, tabID)
    let draft = drafts.draft(tabID)
    page.show(
      PendingSideChatView(
        draft: NativeValue(
          get: { drafts.draft(tabID).text },
          set: { text in drafts.update(tabID) { $0.text = text } }),
        parent: CreatingSession(
          id: parentID,
          title: session.connection.sessionList.sessionWithoutActivity(parentID)?.title),
        isStarting: draft.isStarting, failure: draft.failure, asked: draft.asked,
        isLate: draft.isLate,
        send: { Self.start(session: session, tabID: tabID, parentID: parentID, fail: fail) },
        dismissFailure: { drafts.update(tabID) { $0.failure = nil } },
        openParent: session.tabs.showChat,
        settings: session.connection.openConversation(parentID).flatMap { parent in
          Self.settings(parent: parent, draft: draft) { drafts.update(tabID, $0) }
        }))
  }
  static func start(
    session: ServerSession, tabID: String, parentID: String,
    fail: @escaping @MainActor (String) -> Void
  ) {
    let drafts = session.sideChatDrafts
    let text = drafts.draft(tabID).text
    guard !drafts.draft(tabID).isStarting, !text.trimmedText.isEmpty else { return }
    guard let parent = session.connection.openConversation(parentID) else {
      drafts.update(tabID) { $0.failure = "The conversation isn't open." }
      return
    }
    let harness = parent.header?.settings?.harness
    let asksAgent = sideChatStart(harness: harness, quote: nil).delivery == .sendToParent
    drafts.update(tabID) {
      ($0.isStarting, $0.isLate, $0.failure) = (true, false, nil)
      if asksAgent { ($0.asked, $0.text) = (text, "") }
    }
    let wait = asksAgent ? awaitFork(of: parent, session: session, tabID: tabID) : nil
    let choice = drafts.draft(tabID)
    Task {
      let started: StartedSideChat
      do throws(CoreError) {
        started = try await parent.tools.startSideChat(
          text: text, harness: harness, model: choice.model, effort: choice.effort)
      } catch {
        if let wait { session.forkedSideChats.cancel(wait, of: parentID) }
        drafts.update(tabID) {
          $0.giveBack("Couldn't start a side chat for this session: \(error.message)")
        }
        return
      }
      guard case .created(let created) = started else { return }
      if case .failed(let error) = created.firstMessage {
        parent.composer.seedDraft(text, forSession: created.sessionId)
        fail("The side chat started, but its first message wasn't sent: \(error.message)")
      }
      drafts.remove(tabID)
      session.tabs.replace(
        tabID, with: .sideChatSession(parentID: parentID, childID: created.sessionId))
    }
  }
  private static func awaitFork(of parent: ConversationStore, session: ServerSession, tabID: String)
    -> ForkedSideChats.WaitID
  {
    let (drafts, parentID) = (session.sideChatDrafts, parent.sessionID)
    return session.forkedSideChats.awaitFork(
      of: parent, late: { drafts.update(tabID) { $0.isLate = true } },
      gaveUp: {
        drafts.update(tabID) {
          $0.giveBack(
            "The agent didn't report a side chat for this question. Check it is running, then send again."
          )
        }
      },
      forked: { childID in
        let typed = drafts.draft(tabID).text
        if !typed.isEmpty { parent.composer.seedDraft(typed, forSession: childID) }
        drafts.remove(tabID)
        session.tabs.bindSideChat(tabID, to: childID, of: parentID)
      })
  }
  static func settings(
    parent: ConversationStore, draft: SideChatDrafts.Draft,
    update: @escaping @MainActor ((inout SideChatDrafts.Draft) -> Void) -> Void
  ) -> PendingSideChatSettings? {
    let harness = parent.header?.settings?.harness
    guard sideChatStart(harness: harness, quote: nil).delivery == .forkThenSend else { return nil }
    let inherited =
      parent.composer.configuration == nil
      ? parent.header?.settings.map(ComposerAdapter.configuration)
      : ComposerAdapter.configuration(parent.composer)
    guard var configuration = inherited, !configuration.modelOptions.isEmpty else { return nil }
    (configuration.harnessChoices, configuration.smartRouting) = ([], .unavailable)
    (configuration.errorMessage, configuration.busyReason, configuration.isApplying) = (
      nil, nil, draft.isStarting
    )
    if let model = draft.model { configuration.selectedModelId = model }
    if let effort = draft.effort { configuration.selectedEffort = effort }
    let options = configuration.modelOptions
    return PendingSideChatSettings(
      configuration: configuration,
      selectModel: { model in
        update { draft in
          draft.model = model
          let efforts = options.first { $0.id == model }?.supportedReasoningEfforts ?? []
          if let effort = draft.effort, !efforts.contains(effort) { draft.effort = nil }
        }
      }, selectEffort: { effort in update { $0.effort = effort } })
  }
}
/// What a tab shows, with the identifiers that are persisted to restore it.
nonisolated public enum AppTabContent: Hashable, Sendable, Codable {
  case newTab, newSession, inbox, canvas, automations, workflows, usage
  case nestedSession(sourceID: String)
  case extensionPage(extensionID: String, route: String)
  case project(folderID: String)
  case grid(id: String)
  case chat(sessionID: String)
  case pullRequest(sessionID: String, url: String?, commit: String? = nil)
  case terminal(sessionID: String, terminalID: String)
  case harness(sessionID: String)
  case sideChat(sessionID: String, rowID: String)
  case sideChatSession(parentID: String, childID: String?)
  case subagent(parentID: String, childID: String)
  case browser(browserID: UUID)
  case agentBrowser(sessionID: String)
  case remoteBrowser(sessionID: String, tabID: String)
  /// A session's primary chat: one per session in a window, closed only with its session.
  public var isPrimaryChat: Bool { if case .chat = self { true } else { false } }
  /// The session the tab belongs to.
  public var sessionID: String? {
    switch self {
    case .chat(let id), .harness(let id), .agentBrowser(let id), .terminal(let id, _),
      .sideChat(let id, _), .remoteBrowser(let id, _), .pullRequest(let id, _, _),
      .sideChatSession(let id, _), .subagent(let id, _):
      id
    default: nil
    }
  }
  /// The session whose conversation the tab shows: a chat's own, a side chat's or a sub-agent's.
  public var conversationID: String? {
    switch self {
    case .chat(let id): id
    case .sideChatSession(_, let childID): childID
    case .subagent(_, let childID): childID
    default: nil
    }
  }
  /// The session a window of its own can show in place of the tab.
  public var ownWindowSessionID: String? {
    if case .subagent(_, let childID) = self { childID } else { nil }
  }
  /// The strip's kind.
  public var kind: TabKind {
    switch self {
    case .newTab: .newTab
    case .newSession, .nestedSession: .newSession
    case .inbox: .inbox
    case .canvas: .canvas
    case .automations: .automations
    case .workflows: .workflows
    case .usage: .usage
    case .extensionPage: .extensionPage
    case .grid: .grid
    case .project: .project
    case .chat, .subagent: .chat
    case .terminal: .terminal
    case .harness: .agentTerminal
    case .sideChat, .sideChatSession: .sideChat
    case .browser: .browser
    case .agentBrowser: .agentBrowser
    case .remoteBrowser: .remoteBrowser
    case .pullRequest: .pullRequest
    }
  }
  /// Whether opening this content again focuses the tab that already shows it.
  public var focusesExisting: Bool {
    switch self {
    case .newTab, .newSession, .nestedSession, .browser: false
    case .sideChatSession(_, let childID): childID != nil
    default: true
    }
  }
  var discoverableChildID: String? {
    switch self {
    case .sideChatSession(_, let id): id
    case .subagent(_, let id): id
    default: nil
    }
  }
  /// The sessions a built tab keeps open: its session's, and a side chat's or sub-agent's own.
  public var openSessionIDs: [String] {
    switch self {
    case .sideChatSession(let parentID, let childID): [parentID] + (childID.map { [$0] } ?? [])
    case .subagent(let parentID, let childID): [parentID, childID]
    default: sessionID.map { [$0] } ?? []
    }
  }
  /// The sidebar row that shows this content, when there is one.
  public var destination: SidebarDestination? {
    switch self {
    case .chat(let id): .session(id)
    case .newSession: .newSession
    case .nestedSession(let sourceID): .nestedSession(sourceID: sourceID)
    case .inbox: .inbox
    case .canvas: .canvas
    case .automations: .automations
    case .workflows: .workflows
    case .usage: .usage
    case .extensionPage(let extensionID, let route):
      .extensionPage(extensionID: extensionID, route: route)
    case .grid(let id): .grid(id)
    case .project(let id): .project(id)
    default: nil
    }
  }
  /// The content a sidebar row opens.
  public init(_ destination: SidebarDestination) {
    self =
      switch destination {
      case .session(let id): .chat(sessionID: id)
      case .grid(let id): .grid(id: id)
      case .newSession: .newSession
      case .nestedSession(let sourceID): .nestedSession(sourceID: sourceID)
      case .inbox: .inbox
      case .canvas: .canvas
      case .automations: .automations
      case .workflows: .workflows
      case .usage: .usage
      case .extensionPage(let extensionID, let route):
        .extensionPage(extensionID: extensionID, route: route)
      case .project(let id): .project(folderID: id)
      }
  }
}
/// One tab of a window.
nonisolated public struct AppTab: Hashable, Sendable, Codable, Identifiable {
  /// Stable id, kept across relaunches and windows.
  public var id: String
  /// What it shows.
  public var content: AppTabContent
  /// Pinned tabs come first and are icon-only.
  public var isPinned: Bool
  /// The last title shown, for the strip before the content is built.
  public var title: String?
  /// The browser host's opaque restore state for browser tabs.
  public var browserState: Data?
  /// The nested conversation that opened this browser link in its parent's strip.
  public var browserLinkSessionID: String?
  /// Creates a tab.
  public init(
    id: String = UUID().uuidString, content: AppTabContent, isPinned: Bool = false,
    title: String? = nil, browserState: Data? = nil
  ) {
    (self.id, self.content, self.isPinned, self.title, self.browserState) = (
      id, content, isPinned, title, browserState
    )
  }
}
/// A window's tabs as they are saved.
nonisolated public struct TabWindowSnapshot: Hashable, Sendable, Codable {
  /// Tabs in strip order, pinned first.
  public var tabs: [AppTab]
  /// The selected tab (the focused pane's, when split).
  public var selectedID: String?
  /// Closed tabs, oldest first; Reopen Closed Tab takes the last.
  public var closed: [AppTab]
  /// Side chats explicitly dismissed here, including those no longer in the reopen history.
  public var dismissedSideChats: Set<String>
  /// The split view, when the window has two panes.
  public var split: TabSplitSnapshot?
  /// Visible tabs in a recursively divided workspace.
  public var layout: PaneLayout<String>?
  var alternatePanes: SavedTabPanes?
  /// Restores saved tabs, including snapshots written before dismissed side chats were recorded.
  public init(from decoder: any Decoder) throws {
    self = try LenientSnapshot.decode(from: decoder).0
  }
  /// Creates a snapshot.
  public init(
    tabs: [AppTab] = [], selectedID: String? = nil, closed: [AppTab] = [],
    split: TabSplitSnapshot? = nil, layout: PaneLayout<String>? = nil,
    dismissedSideChats: Set<String> = []
  ) {
    (self.tabs, self.selectedID, self.closed, self.dismissedSideChats, self.split, self.layout) = (
      tabs, selectedID, closed, dismissedSideChats, split, layout
    )
  }
}
/// A window's Back and Forward over the pages it showed.
public struct PageHistory: Hashable, Sendable {
  /// The most pages kept behind or ahead of the shown one.
  public static let limit = 50
  /// The pages behind the shown one, the oldest first.
  public private(set) var back: [SidebarDestination] = []
  /// The pages ahead of the shown one, the nearest last.
  public private(set) var forward: [SidebarDestination] = []
  /// An empty history.
  public init() {}
  /// Back has a page to go to.
  public var canGoBack: Bool { !back.isEmpty }
  /// Forward has a page to go to.
  public var canGoForward: Bool { !forward.isEmpty }
  /// Records `left` as the page before a newly shown one; what was ahead is gone.
  public mutating func leave(_ left: SidebarDestination) {
    if back.last != left { back.append(left) }
    if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
    forward.removeAll()
  }
  /// Steps back from `current`, which goes ahead.
  public mutating func goBack(from current: SidebarDestination?) -> SidebarDestination? {
    guard let target = back.popLast() else { return nil }
    if let current { forward.append(current) }
    return target
  }
  /// Steps forward from `current`, which goes behind.
  public mutating func goForward(from current: SidebarDestination?) -> SidebarDestination? {
    guard let target = forward.popLast() else { return nil }
    if let current { back.append(current) }
    return target
  }
  /// Forgets pages of sessions that left, and the repeats that leaves side by side.
  public mutating func remove(sessions sessionIDs: Set<String>, grids: Set<String> = []) {
    let gone: (SidebarDestination) -> Bool = {
      if case .grid(let id) = $0 { return grids.contains(id) }
      return $0.sessionID.map(sessionIDs.contains) ?? false
    }
    let collapse: ([SidebarDestination]) -> [SidebarDestination] = {
      $0.filter { !gone($0) }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }
    (back, forward) = (collapse(back), collapse(forward))
  }
}
/// What a browser tab shows in the strip.
nonisolated public struct BrowserTabStatus: Hashable, Sendable {
  /// The page title, or the host while it loads.
  public var title: String
  /// The committed URL.
  public var url: URL?
  /// Loading.
  public var isLoading: Bool
  /// Playing (or muted) audio.
  public var isAudible: Bool
  /// The page failed to load.
  public var hasError: Bool
  /// The favicon (PNG).
  public var favicon: Data?
  /// The browser profile's color.
  public var profileColor: NativeColor?
  /// An agent driving the page over DevTools.
  public var agentControl: TabAgentControl?
  /// Creates a status.
  public init(
    title: String, url: URL? = nil, isLoading: Bool = false, isAudible: Bool = false,
    hasError: Bool = false, favicon: Data? = nil, profileColor: NativeColor? = nil,
    agentControl: TabAgentControl? = nil
  ) {
    (self.title, self.url, self.isLoading, self.isAudible) = (title, url, isLoading, isAudible)
    (self.hasError, self.favicon, self.profileColor, self.agentControl) = (
      hasError, favicon, profileColor, agentControl
    )
  }
}
/// Controls a browser page shows beside its address field when the app's navigation bar is hidden.
public struct BrowserTabNavigation {
  /// Shows the session list.
  public var showSessions: @MainActor () -> Void
  /// The tab overview button, with the tab count.
  public var tabsButton: @MainActor (NativeViewContext) -> NativeView
  /// Creates the controls.
  public init(
    showSessions: @escaping @MainActor () -> Void,
    tabsButton: @escaping @MainActor (NativeViewContext) -> NativeView
  ) { (self.showSessions, self.tabsButton) = (showSessions, tabsButton) }
}
/// The app's browser, for browser tabs.
@MainActor public protocol BrowserTabHosting: AnyObject {
  func makePage(url: URL?) -> (id: UUID, state: Data?)
  func content(
    for id: UUID, restoring state: Data?, navigation: BrowserTabNavigation?,
    in context: NativeViewContext, onChange: @escaping @MainActor () -> Void
  ) -> NativeView
  func update(_ view: NativeView, in context: NativeViewContext)
  func status(of id: UUID) -> BrowserTabStatus?
  func reusableLinkURL(of id: UUID) -> URL?
  func snapshot(of id: UUID) throws -> Data?
  func close(_ id: UUID) throws -> Data?
  func agentContent(for sessionID: String, in context: NativeViewContext) -> NativeView?
  func attach(window: UUID, tabs: SessionTabGroups)
  func isPageShown(_ id: UUID, outside window: UUID) -> Bool
  func detach(window: UUID)
  func attachDesignRequests(window: UUID, outbox: DesignRequestOutbox)
  func canStep(_ id: UUID, by offset: Int) -> Bool
  func finishHandoff(on id: UUID)
  func step(_ id: UUID, by offset: Int)
}
extension BrowserTabHosting {
  /// A single-profile host can match any live, healthy page a person controls.
  public func reusableLinkURL(of id: UUID) -> URL? {
    status(of: id).flatMap { $0.agentControl == nil && !$0.hasError ? $0.url : nil }
  }
  /// Hosts without agent input have no page ownership to return.
  public func finishHandoff(on id: UUID) {}
  /// A host whose pages have no design tools.
  public func attachDesignRequests(window: UUID, outbox: DesignRequestOutbox) {}
  /// A host whose pages keep no history.
  public func canStep(_ id: UUID, by offset: Int) -> Bool { false }
  /// A host whose pages keep no history.
  public func step(_ id: UUID, by offset: Int) {}
}
struct SessionlessNewTab: PageAdapter {
  let tabs: WindowTabs
  let isPresented: NativeValue<Bool>
  var identity: AnyHashable { ObjectIdentifier(tabs.session) }
  func render(in page: PageAdapterContent<Self>) {
    guard isPresented.value else {
      page.dismissSheet()
      return
    }
    let dismiss: @MainActor () -> Void = { isPresented.value = false }
    page.present(
      SessionlessNewTabPage(tabs: tabs, close: dismiss), id: identity,
      title: String(localized: "New Tab", locale: page.context.locale),
      size: CGSize(width: 460, height: 500), onDismiss: dismiss)
  }
}
struct SessionlessTabOption: Equatable, Identifiable {
  let id: String
  let title: String
  let workspace: String
  init(id: String, title: String, workspace: String) {
    (self.id, self.title, self.workspace) = (id, title, workspace)
  }
  init(_ session: OmnigentCoreFFI.SessionSummary) {
    self.init(id: session.id, title: session.title, workspace: session.workspace)
  }
  func matches(_ search: String) -> Bool {
    search.isEmpty || title.localizedCaseInsensitiveContains(search)
      || workspace.localizedCaseInsensitiveContains(search)
      || id.localizedCaseInsensitiveContains(search)
  }
}
extension WindowTabs {
  func sessionlessTabOptions(matching search: String = "") -> [SessionlessTabOption] {
    let sandbox = session.remoteBrowsers?.backend == nil && !session.sandboxChromeHosts.isEmpty
    let chrome = session.remoteBrowsers?.backend == .chrome || sandbox
    return session.connection.sessionList.sessionsByID.values.filter {
      !$0.isArchived && !$0.id.hasPrefix("temp:") && $0.configuration?.parentId == nil
        && (!chrome || remoteBrowserMode(permissionLevel: $0.permissionLevel) == .control)
        && (!sandbox || session.sandboxChromeHosts.contains($0.configuration?.hostId ?? ""))
        && (search.isEmpty || SessionlessTabOption($0).matches(search))
    }.sortedNewestFirst.map(SessionlessTabOption.init)
  }
}
private struct SessionlessNewTabPage: PageContent {
  let tabs: WindowTabs
  let close: @MainActor () -> Void
  func makeView(in context: NativeViewContext) -> NativeView {
    let picker = SessionlessPicker(in: context)
    picker.show(self, in: context)
    return picker
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionlessPicker)?.show(self, in: context)
  }
}
private final class SessionlessPicker: NativeSlot {
  private let heading: NativeLabel
  private let done = NativeButton("Done")
  private let newSession = NativeButton("New Session", symbol: "square.and.pencil")
  private let browser: NativeLabel
  private let instruction: NativeLabel
  private let search = NativeSearchField("", id: "newtab-session-search")
  private let list = NativeListView<Int, String>(style: .plain, rowHeight: .fixed(46))
  private let emptyLabel: NativeLabel
  private let empty: NativeStack
  private var options: [SessionlessTabOption] = []
  private var filtered: [SessionlessTabOption] = []
  private var filteredByID: [String: SessionlessTabOption] = [:]
  private var query = ""
  private var locale = Locale.current
  private var hasShown = false
  private var screen: SessionlessNewTabPage?
  init(in context: NativeViewContext) {
    (heading, browser) = (
      NativeLabel("", font: context.font(.title2), lines: 1),
      NativeLabel("", font: context.font(.headline), lines: 1)
    )
    instruction = NativeLabel("", font: context.font(.callout), secondary: true)
    emptyLabel = NativeLabel("", font: context.font(.callout), secondary: true)
    emptyLabel.align(.center)
    empty = NativeStack.centered(insets: .init(0), views: [emptyLabel])
    empty.hitTestBehavior = .ignoreAll
    let (titleFont, pathFont) = (context.font(.body), context.font(.caption1))
    super.init(frame: .zero)
    identify("newtab-session-picker")
    heading.isHeading = true
    done.onPress = { [weak self] in self?.screen?.close() }
    newSession.onPress = { [weak self] in
      guard let screen = self?.screen else { return }
      screen.close()
      screen.tabs.groups.show(.newSession)
    }
    search.onChange = { [weak self] in
      guard let self, query != $0 else { return }
      query = $0
      refreshList()
    }
    search.onMoveSelection = { [weak self] down in
      guard let self, list.isEnabled, !filtered.isEmpty else { return }
      _ = list.moveSelection(by: list.selection.isEmpty ? 1 : (down ? 1 : -1))
    }
    search.onSubmit = { [weak self] in
      guard let self,
        let target = filtered.first(where: { list.selection.contains($0.id) })?.id
          ?? filtered.first?.id
      else { return }
      activate(target)
    }
    search.onEscape = { [weak self] in self?.screen?.close() }
    list.intercellSpacing = CGSize(width: 0, height: 2)
    (list.selectionMode, list.activationPolicy) = (.single(allowsEmpty: true), .singleClick)
    (list.activatesOnReturn, list.activatesOnSpace, list.emptyView) = (true, true, empty)
    list.dismissKeyboardOnDrag()
    list.makeRow = { _ in SessionlessRowView(titleFont: titleFont, pathFont: pathFont) }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let option = filteredByID[id], let row = view as? SessionlessRowView
      else { return }
      row.show(option, enabled: state.isEnabled, locale: locale)
    }
    list.onActivate = { [weak self] id, _ in self?.activate(id) }
    let header = NativeStack(.horizontal, spacing: 8, alignment: .center)
    header.append(heading, share: 1)
    header.append(done)
    let column = NativeStack(
      spacing: 12, insets: .init(16),
      views: [
        header, newSession, NativeRule(.horizontal),
        NativeStack(
          .horizontal, spacing: 6, alignment: .center,
          views: [NativeIcon(symbol: TabKind.remoteBrowser.systemImage, pointSize: 16), browser]),
        instruction, search,
      ])
    column.append(list, share: 1)
    content = column
    if AppPlatform.isMac {
      attachmentDidChange = { [weak self] attached in if attached { self?.search.focus() } }
    }
  }
  private func loc(_ key: String.LocalizationValue) -> String {
    String(localized: key, locale: locale)
  }
  func show(_ source: SessionlessNewTabPage, in context: NativeViewContext) {
    screen = source
    let (issue, localeChanged) = (
      source.tabs.session.remoteBrowserLaunchIssue, !hasShown || locale != context.locale
    )
    if localeChanged {
      locale = context.locale
      (heading.value, browser.value) = (loc("New Tab"), loc("Remote Browser"))
      done.setTitle(loc("Done"))
      newSession.setTitle(loc("New Session"))
      let placeholder = loc("Find a session")
      search.placeholder = placeholder
      search.searchField.configureAccessibility(label: placeholder)
      list.tableView.configureAccessibility(label: loc("Sessions"))
    }
    let message = issue?.detail ?? loc("Choose the session whose host will stream the browser.")
    if instruction.value != message {
      instruction.value = message
      invalidateMeasurement()
    }
    let (rows, canOpen) = (source.tabs.sessionlessTabOptions(), issue != .missingConnector)
    guard !hasShown || localeChanged || rows != options || list.isEnabled != canOpen else { return }
    (hasShown, options, list.isEnabled) = (true, rows, canOpen)
    refreshList()
  }
  private func refreshList() {
    filtered = query.isEmpty ? options : options.filter { $0.matches(query) }
    filteredByID = filtered.keyed(by: \.id)
    let kept = list.selection.filter { filteredByID[$0] != nil }
    emptyLabel.value =
      query.isEmpty
      ? loc("Open or create a session to use its remote browser.") : loc("No matching sessions.")
    empty.requestLayout()
    list.apply(rows: filtered.map(\.id))
    list.setSelection(kept)
    if kept.isEmpty, let first = filtered.first { list.reveal(first.id, position: .nearest) }
  }
  private func activate(_ id: String) {
    guard list.isEnabled, filteredByID[id] != nil, let screen else { return }
    screen.close()
    screen.tabs.openRemoteBrowserFromPicker(in: id)
  }
}
private final class SessionlessRowView: NativeSlot {
  private let name: NativeLabel
  private let path: NativeLabel
  init(titleFont: NativeFont, pathFont: NativeFont) {
    (name, path) = (
      NativeLabel("", font: titleFont, lines: 1),
      NativeLabel("", font: pathFont, secondary: true, lines: 1)
    )
    super.init(frame: .zero)
    for label in [name, path] { label.configureAccessibility(isElement: false) }
    content = NativeStack(
      spacing: 2, insets: ContentInsets(horizontal: 6, vertical: 4), views: [name, path])
    configureAccessibility(role: .button, isElement: true)
  }
  func show(_ option: SessionlessTabOption, enabled: Bool, locale: Locale) {
    (name.value, path.value) = (
      option.title.isEmpty ? String(localized: "Untitled session", locale: locale) : option.title,
      option.workspace.isEmpty ? option.id : option.workspace
    )
    setOpacity(enabled ? 1 : 0.45)
    configureAccessibility(
      id: "newtab-remote-session/" + option.id, label: "\(name.value), \(path.value)")
  }
}
