import Foundation
import OSLog
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
public import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// A session's sub-agents and forked side chats show in tabs of that session's strip, beside its
// chat, as the web shows them in the parent's panel. They never take the window as a session.

nonisolated struct ListedChild: Hashable, Sendable {
  let id: String
  let name: String
  let isSideChat: Bool
}

extension ConversationStore {
  var listedChildren: [ListedChild] {
    sections.compactMap { section in
      guard section.id.hasPrefix("child-"), let id = section.sessionId else { return nil }
      let isSideChat = section.details.contains { $0.id == "kind" && $0.text == "side_chat" }
      let name = section.details.first { $0.id == "child-name" }?.text ?? section.title
      return ListedChild(id: id, name: name, isSideChat: isSideChat)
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
        parents[child.id] = conversation.sessionID
        names[child.id] = child.name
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
    let known = Self(Array(connection.conversations.values))
    let list = connection.sessionList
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

  func runs(
    _ sessionID: String, under ancestorID: String, listedParent: (String) -> String?
  ) -> Bool {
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

  @discardableResult
  func awaitFork(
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
    if parent.watch == nil { parent.watch = watch(conversation) }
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

  private func watch(_ conversation: ConversationStore) -> Task<Void, Never> {
    let parentID = conversation.sessionID
    return Task { [weak self] in
      for await children in Observations({ conversation.listedChildren }) {
        guard !Task.isCancelled, let self else { return }
        pair(children, of: parentID)
      }
    }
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
    } else if knownChildren(of: ownerID, and: sourceID)
      .runs(sessionID, under: ownerID, listedParent: { list.parent(of: $0) })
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
    let content = AppTabContent.sideChatSession(parentID: sessionID, childID: nil)
    guard let tab = show(content, in: sessionID, replacing: id) else { return }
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
  @discardableResult
  func openChild(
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

// MARK: - Discover Side Chats

struct SessionChatPage: PageContent {
  let chat: ConversationContainer
  let session: ServerSession
  let ownerID: String
  let source: String?

  func makeView(in context: NativeViewContext) -> NativeView {
    let drop = SessionGridDropView(content: ChatSurface(frame: .zero))
    update(drop, in: context)
    return drop
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let drop = view as? SessionGridDropView, let view = drop.content as? ChatSurface else {
      return
    }
    let target = chat.conversation.sessionID
    drop.configure(account: session.tabs.gridAccount) { [tabs = session.tabs] in
      tabs.gridSplit($0, beside: target, edge: $1)
    }
    if let existing = view.content, view.conversation === chat.conversation {
      chat.update(existing, in: context)
    } else {
      view.conversation = chat.conversation
      view.content = chat.makeView(in: context)
    }
    let discovery = DiscoverSideChats(
      session: session, conversation: chat.conversation, ownerID: ownerID)
    let background = source != nil ? context.setting(\.isTabContentHidden, true) : context
    if let host = view.discovery {
      discovery.update(host, in: background)
    } else if source == nil {
      let host = discovery.makeView(in: background)
      view.addSubview(host)
      view.discovery = host
    }
  }

  private final class ChatSurface: NativeSlot {
    weak var conversation: ConversationStore?
    weak var discovery: NativeView?
    override func arrange(in rect: CGRect) { content?.place(in: rect) }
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

  var local: Void = ()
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
        Logger(subsystem: "ai.omnigent.app", category: "side-chats")
          .debug("Side chat discovery failed: \(String(describing: error), privacy: .private)")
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

// MARK: - Linked Sessions

struct ChildPlacement: Equatable {
  var ownerID: String
  var isSideChat: Bool
  var name: String?
}

extension ServerSession {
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

  func childPlacement(of sessionID: String) async -> ChildPlacement? {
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
    return ChildPlacement(
      ownerID: tree.rootId, isSideChat: node?.isSideChat ?? false, name: node?.name)
  }

  func knownPlacement(of sessionID: String) -> ChildPlacement? {
    for (ownerID, group) in tabs.groups {
      if let tab = group.tabs.first(where: { $0.content.discoverableChildID == sessionID }) {
        if case .sideChatSession = tab.content {
          return ChildPlacement(ownerID: ownerID, isSideChat: true, name: nil)
        }
        return ChildPlacement(ownerID: ownerID, isSideChat: false, name: tab.title)
      }
    }
    let known = KnownChildren(openSessionIDs.compactMap(connection.openConversation))
    let (list, connection) = (connection.sessionList, connection)
    let parent: (String) -> String? = { id in
      if let parent = known.parents[id] ?? list.parent(of: id) { return parent }
      let settings = connection.openConversation(id)?.header?.settings
      return [settings?.parentId, settings?.sideChatSourceId].lazy.compactMap(\.self)
        .first { !$0.isEmpty && $0 != id }
    }
    guard var ownerID = parent(sessionID) else { return nil }
    for _ in 0..<32 {
      guard let next = parent(ownerID), next != sessionID else { break }
      ownerID = next
    }
    let settings = connection.openConversation(sessionID)?.header?.settings
    return ChildPlacement(
      ownerID: ownerID,
      isSideChat: known.sideChats.contains(sessionID) || settings?.isSideChat == true,
      name: known.names[sessionID])
  }
}

// MARK: - Side Chat Tabs

extension PendingSideChatView: PageContent {}

@Observable
final class SideChatDrafts {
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
      asked = nil
      isStarting = false
      isLate = false
      failure = reason
    }
  }

  private(set) var drafts: [String: Draft] = [:]

  func draft(_ tabID: String) -> Draft { drafts[tabID] ?? Draft() }

  func update(_ tabID: String, _ change: (inout Draft) -> Void) {
    var draft = draft(tabID)
    change(&draft)
    if drafts[tabID] != draft { drafts[tabID] = draft }
  }

  func remove(_ tabID: String) {
    if drafts[tabID] != nil { drafts[tabID] = nil }
  }
}

struct SideChatNumbers {
  private var titles: [String: String] = [:]

  init(_ tabs: [AppTab]) {
    var counts: [String: Int] = [:]
    for tab in tabs {
      guard case .sideChatSession(let parentID, _) = tab.content else { continue }
      let number = counts[parentID, default: 0] + 1
      counts[parentID] = number
      titles[tab.id] = "\(TabKind.sideChat.label) \(number)"
    }
  }

  subscript(_ tabID: String) -> String? { titles[tabID] }
}

struct PendingSideChatTab: PageAdapter {
  let session: ServerSession
  let tabID: String
  let parentID: String
  let fail: @MainActor (String) -> Void

  var local: Void = ()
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
    guard !drafts.draft(tabID).isStarting,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    guard let parent = session.connection.openConversation(parentID) else {
      drafts.update(tabID) { $0.failure = "The conversation isn't open." }
      return
    }
    let harness = parent.header?.settings?.harness
    let asksAgent = sideChatStart(harness: harness, quote: nil).delivery == .sendToParent
    drafts.update(tabID) {
      $0.isStarting = true
      $0.isLate = false
      $0.failure = nil
      if asksAgent {
        $0.asked = text
        $0.text = ""
      }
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

  private static func awaitFork(
    of parent: ConversationStore, session: ServerSession, tabID: String
  ) -> ForkedSideChats.WaitID {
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
    configuration = choice(over: configuration, draft: draft)
    let options = configuration.modelOptions
    return PendingSideChatSettings(
      configuration: configuration,
      selectModel: { model in
        update { draft in
          draft.model = model
          let efforts = options.first { $0.id == model }?.supportedReasoningEfforts ?? []
          if let effort = draft.effort, !efforts.contains(effort) { draft.effort = nil }
        }
      },
      selectEffort: { effort in update { $0.effort = effort } })
  }

  static func choice(over configuration: ComposerConfiguration, draft: SideChatDrafts.Draft)
    -> ComposerConfiguration
  {
    var configuration = configuration
    configuration.harnessChoices = []
    configuration.smartRouting = .unavailable
    configuration.errorMessage = nil
    configuration.busyReason = nil
    configuration.isApplying = draft.isStarting
    if let model = draft.model { configuration.selectedModelId = model }
    if let effort = draft.effort { configuration.selectedEffort = effort }
    return configuration
  }
}
