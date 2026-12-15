import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

extension InboxView: PageContent {}

/// The Inbox opens request streams without taking over the user's visible conversation.
struct InboxTriageAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: (String) -> Void
  /// Opens New session with a draft: an agent-posted item's action.
  var startSession: ((String) -> Void)?
  /// Opens an automation's page.
  var openAutomation: ((String) -> Void)?
  /// Opens a web page.
  var openURL: ((URL) -> Void)?
  /// Shows a comment's file in its session's right panel: path, character offset, session.
  var openFile: ((String, UInt64?, String) -> Void)?
  /// Where this device's read marks live.
  var defaults = UserDefaults.standard
  var local = Activity()
  var identity: AnyHashable { ObjectIdentifier(connection) }

  @Observable final class Activity {
    var readRevisions: [String: Double] = [:]
    var banner: TransientBanner?
    @ObservationIgnored var readKey: String?
    @ObservationIgnored var ownedSessions: Set<String> = []
    @ObservationIgnored var previousReplies: [String] = []
  }

  private var readKey: String {
    "omnigent.inbox.read.\(connection.connectedServer?.baseUrl ?? "").\(connection.connectedServer?.userId ?? "")"
  }

  var seenCommentsKey: String { InboxFeedsPolling.seenCommentsKey(connection) }

  /// The feeds the server offers: a change reads them again.
  private var feedsSignature: [Bool] {
    let offered = connection.pages?.offered
    return [
      offered?.inboxItems == true, offered?.automationInbox == true, offered?.advisor == true,
    ]
  }

  /// Unread sessions and their activity: a change reads their latest output again.
  private var unreadSignature: [String] {
    unreadSessions.map { "\($0.id):\($0.updatedAt)" }.sorted()
  }

  private var unreadSessions: [OmnigentCoreFFI.SessionSummary] {
    connection.sessionList.unreadIDs.compactMap { connection.sessionList.session($0) }
      .filter { !$0.isArchived && $0.status != .needsResponse }
  }

  /// Activity of sessions with a sent reply, to settle the reply once the agent answers.
  private var replySignature: [String] {
    guard let replies = connection.pages?.replies, !replies.isEmpty else { return [] }
    return replies.keys.sorted().map { id in
      let session = connection.sessionList.session(id)
      return "\(id):\(session?.updatedAt ?? 0):\(String(describing: session?.status))"
    }
  }

  func render(in page: PageAdapterContent<Self>) {
    if page.isVisible {
      if local.readKey != readKey {
        local.readKey = readKey
        local.previousReplies = replySignature
        local.readRevisions = defaults.dictionary(forKey: readKey) as? [String: Double] ?? [:]
        connection.pages?.bindSeenComments(key: seenCommentsKey)
        connection.pages?.feeds.bindReadFailures(key: InboxFeedsPolling.readFailuresKey(connection))
      }
      refresh(in: page)
    }
    page.show(
      InboxView(
        state: InboxTriageMapping.state(connection: connection, readRevisions: local.readRevisions),
        actions: actions, store: defaults),
      id: readKey)
    page.banner(NativeValue(get: { local.banner }, set: { local.banner = $0 }))
  }

  private func refresh(in page: PageAdapterContent<Self>) {
    page.load("feeds", key: feedsSignature) { await connection.pages?.refreshInboxFeeds() }
    page.load("comments", key: InboxFeedsPolling.commentSignature(connection)) {
      await connection.pages?.refreshComments(Array(connection.sessionList.sessionsByID.values))
    }
    page.load("outputs", key: unreadSignature) {
      await connection.pages?.refreshLatestOutputs(unreadSessions)
    }
    let replies = replySignature
    if replies != local.previousReplies {
      connection.pages?.settleReplies(connection.sessionList.sessionsByID)
    }
    local.previousReplies = replies
    let pending = connection.sessionList.needsResponse.map(\.id)
    page.load("requests", key: pending) {
      for id in pending where connection.conversations[id] == nil {
        if connection.conversation(id) != nil { local.ownedSessions.insert(id) }
      }
    }
  }

  func stop() {
    for id in local.ownedSessions { connection.closeConversation(id) }
    local.ownedSessions.removeAll()
    local.previousReplies = []
    local.readKey = nil
  }

  var actions: InboxActions {
    let pages = connection.pages
    var actions = InboxActions(
      open: { item in
        local.ownedSessions.remove(item.sessionId)
        if let id = InboxTriageMapping.commentID(item) {
          pages?.markCommentSeen(id)
          if let comment = pages?.comments[item.sessionId]?.first(where: { $0.id == id }) {
            openFile?(comment.path, comment.startIndex, item.sessionId)
          }
        }
        pages?.clearReply(item.sessionId)
        open(item.sessionId)
      },
      markRead: { item in markRead(item) },
      reply: { item, text in
        guard let pages, let session = connection.sessionList.session(item.sessionId) else {
          return
        }
        Task {
          if await pages.reply(text, to: session) {
            local.banner = TransientBanner(message: "Reply sent to \(session.title)")
          }
        }
      },
      respond: { card, response in resolve(card, response) })
    actions.markAllRead = markAllRead
    actions.validateForm = { card, values in
      let pending = connection.conversations[card.carryingSessionId]?.decisions.pending ?? []
      return .fromCore(cards: pending, cardID: card.id, values: values)
    }
    actions.editReply = { item in pages?.clearReply(item.sessionId) }
    actions.retry = {
      Task {
        await pages?.refreshComments(Array(connection.sessionList.sessionsByID.values))
        await pages?.refreshLatestOutputs(unreadSessions)
      }
    }
    let paging = connection.sessionList.paging
    actions.loadMoreSessions = { paging.loadMore() }
    actions.openTaggedSession = { id in open(id) }
    feedActions(&actions)
    return actions
  }

  /// Agent-posted items and automation failures.
  private func feedActions(_ actions: inout InboxActions) {
    guard let feeds = connection.pages?.feeds else { return }
    actions.takeSuggestionAction = { item, index in
      guard let id = InboxFeedsMapping.suggestionID(item),
        let record = feeds.items.first(where: { $0.id == id }), index < record.actions.count
      else { return }
      // As the web, the draft opens at once; the server records the action alongside.
      Task { await feeds.takeAction(id, index: UInt32(index)) }
      startSession?(record.actions[index].prompt)
    }
    actions.dismissSuggestion = { item, choice in
      guard let id = InboxFeedsMapping.suggestionID(item),
        let reason = InboxFeedsMapping.reason(choice)
      else { return }
      Task { await feeds.dismiss(id, reason: reason) }
    }
    actions.openLink = { link in
      if let sessionID = link.sessionID {
        open(sessionID)
      } else if let url = link.url {
        openURL?(url)
      }
    }
    actions.openSource = { item in open(item.sessionId) }
    if let openAutomation {
      actions.openAutomation = { item in
        if let id = item.automationFailure?.automationID { openAutomation(id) }
      }
    }
    actions.retrySuggestions = { Task { await feeds.refreshItems() } }
    actions.loadMoreSuggestions = { Task { await feeds.loadMoreItems() } }
    actions.retryAutomations = { Task { await feeds.refreshFailures() } }
    actions.retryAdvisorSettings = { Task { await feeds.advisor.loadSettings() } }
    actions.loadMoreAutomations = { Task { await feeds.loadMoreFailures() } }
  }

  /// Comments clear on this device; unread sessions are marked seen on the server, as opening
  /// them does; other items keep a local read mark.
  private func markRead(_ item: InboxItem) {
    if let comment = InboxTriageMapping.commentID(item) {
      connection.pages?.markCommentSeen(comment)
    } else if let id = InboxFeedsMapping.suggestionID(item) {
      Task { await connection.pages?.feeds.markRead(id) }
    } else if let run = InboxFeedsMapping.runID(item) {
      connection.pages?.feeds.markFailureRead(run)
    } else if item.kind == .unread {
      connection.pages?.clearReply(item.sessionId)
      Task { await connection.markSeen(item.sessionId) }
    } else {
      local.readRevisions[item.id] = item.date.timeIntervalSince1970
      defaults.set(local.readRevisions, forKey: readKey)
    }
  }

  private func markAllRead(_ items: [InboxItem], filter: InboxFilter, wholeFilter: Bool) async {
    guard let account = connection.connectedServer?.accountId, filter != .awaiting else { return }
    // Capture the selected filter and advisor before the first asynchronous session write.
    let advisorID = connection.pages?.feeds.advisor.settings.value?.agentId
    var failed = false
    for item in items where item.canMarkInBulk && item.kind != .suggestion {
      guard connection.connectedServer?.accountId == account else { return }
      if item.kind == .unread {
        guard connection.pages?.replies[item.sessionId] != .sending else { continue }
        connection.pages?.clearReply(item.sessionId)
        if !(await connection.markSeen(item.sessionId)) { failed = true }
      } else {
        markRead(item)
      }
    }
    guard connection.connectedServer?.accountId == account else { return }
    let outcome = await markSuggestionsRead(
      items, filter: filter, wholeFilter: wholeFilter, account: account,
      advisorID: advisorID)
    guard connection.connectedServer?.accountId == account else { return }
    if failed || outcome == .failed {
      local.banner = TransientBanner(message: "Some items could not be marked as read. Try again.")
    } else if outcome == .partial {
      local.banner = TransientBanner(
        message:
          "Stopped partway through your suggestions. Click Mark All as Read again to continue.")
    }
  }

  private func markSuggestionsRead(
    _ items: [InboxItem], filter: InboxFilter, wholeFilter: Bool, account: String,
    advisorID: String?
  ) async -> InboxReadOutcome {
    guard let pages = connection.pages, pages.offered?.inboxItems == true,
      filter != .advisor || advisorID != nil
    else { return .done }
    let feeds = pages.feeds
    let agent = filter == .advisor ? advisorID : nil
    var ids = Set(items.filter(\.canMarkInBulk).compactMap(InboxFeedsMapping.suggestionID))
    var outcome = InboxReadOutcome.done
    if wholeFilter, pages.offered?.inboxMarkAllRead == true {
      guard !ids.isEmpty || feeds.hasMoreItems || feeds.hasReadContinuation(for: agent)
      else { return .done }
      return await feeds.markSuggestionsRead(accountID: account, agentID: agent)
    }
    if wholeFilter, feeds.hasMoreItems {
      await feeds.loadPagesForBulkRead()
      for item in feeds.items where item.isUnread && (agent == nil || item.agentId == agent) {
        ids.insert(item.id)
      }
      if feeds.itemsError != nil {
        outcome = .failed
      } else if feeds.hasMoreItems {
        outcome = .partial
      }
    }
    for id in ids {
      guard connection.connectedServer?.accountId == account else { return .failed }
      if !(await feeds.markRead(id)) { outcome = .failed }
    }
    return outcome
  }

  private func resolve(
    _ card: OmnigentUIComponents.DecisionCard, _ response: OmnigentUIComponents.DecisionResponse
  ) {
    guard let conversation = connection.conversations[card.carryingSessionId],
      let original = conversation.decisions.pending.first(where: { $0.id == card.id }),
      conversation.header?.readOnly != true
    else { return }
    Task {
      await conversation.decisions.resolve(
        original, with: OmnigentCoreFFI.DecisionResponse(response))
    }
  }
}
