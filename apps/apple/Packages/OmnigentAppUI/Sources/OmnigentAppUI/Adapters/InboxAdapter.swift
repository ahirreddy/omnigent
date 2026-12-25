import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

enum InboxFeedsMapping {
  static let suggestionPrefix = "suggestion-"
  static let automationPrefix = "automation-"
  static func items(_ connection: ConnectionStore) -> [InboxItem] {
    guard let pages = connection.pages, let offered = pages.offered else { return [] }
    let (feeds, choices) = (pages.feeds, inboxDismissOptions())
    let advisorID = offered.advisor ? feeds.advisor.settings.value?.agentId : nil
    var items: [InboxItem] = []
    if offered.inboxItems {
      items += feeds.items.map { record in
        let isAdvisor = advisorID != nil && record.agentId == advisorID
        let source = isAdvisor ? nil : connection.sessionList.session(record.sourceSessionId)
        var item = InboxItem(
          id: suggestionPrefix + record.id, kind: .suggestion, sessionId: record.sourceSessionId,
          sessionTitle: record.title, preview: record.preview, date: record.createdAt.unixDate,
          isUnread: record.isUnread)
        item.agentName = source?.agentName ?? ""
        item.suggestion = InboxSuggestion(
          record,
          sourceTitle: source.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? "its session",
          dismissChoices: choices, isAdvisor: isAdvisor)
        return item
      }
    }
    if offered.automationInbox {
      items += feeds.unreadFailures.map { record in
        var item = InboxItem(
          id: automationPrefix + record.runId, kind: .automationFailure, sessionId: "",
          sessionTitle: record.taskName, preview: record.reason, date: record.at.unixDate,
          isUnread: true)
        item.automationFailure = record
        return item
      }
    }
    return items
  }
  static func apply(_ connection: ConnectionStore, to state: inout InboxViewState) {
    guard let pages = connection.pages, let offered = pages.offered else { return }
    let feeds = pages.feeds
    if offered.inboxItems {
      (state.suggestionsFailed, state.hasMoreSuggestions, state.isLoadingMoreSuggestions) = (
        feeds.itemsError != nil, feeds.hasMoreItems, feeds.isLoadingItems && feeds.itemsLoaded
      )
      (state.allSuggestionsReadPending, state.advisorReadPending, state.suggestionWriteFailed) = (
        feeds.hasReadContinuation(for: nil),
        feeds.hasReadContinuation(for: feeds.advisor.settings.value?.agentId),
        feeds.itemWriteError != nil
      )
      (state.unreadSuggestionCount, state.unreadSuggestionsCapped) = (
        Int(clamping: feeds.unreadCount), feeds.unreadCountCapped
      )
    }
    if offered.advisor {
      state.advisorTab = feeds.advisor.settings.project(
        loading: .loading, failed: { _ in .hidden }, loaded: { $0.enabled ? .shown : .hidden })
      if feeds.advisor.settings.error != nil { state.advisorSettingsFailed = true }
    }
    if offered.automationInbox {
      (state.automationsFailed, state.hasMoreAutomations, state.isLoadingMoreAutomations) = (
        feeds.failuresError != nil, feeds.hasMoreFailures, feeds.isLoadingFailures
      )
    }
  }
  static func suggestionID(_ item: InboxItem) -> String? {
    item.kind == .suggestion && item.id.hasPrefix(suggestionPrefix)
      ? String(item.id.dropFirst(suggestionPrefix.count)) : nil
  }
  static func runID(_ item: InboxItem) -> String? {
    item.kind == .automationFailure && item.id.hasPrefix(automationPrefix)
      ? String(item.id.dropFirst(automationPrefix.count)) : nil
  }
}
enum InboxTriageMapping {
  private static let commentPrefix = "comment-"
  static func state(connection: ConnectionStore, readRevisions: [String: Double]) -> InboxViewState
  {
    let unread = Set(connection.notifications?.badgeSessionIDs ?? [])
    let serverName = connection.connectedServer?.serverName
    var items: [InboxItem] = []
    var seenRequests: Set<String> = []
    for summary in connection.sessionList.sessionsByID.values.sortedNewestFirst {
      let conversation = connection.conversations[summary.id]
      let cards =
        conversation?.decisions.cards.filter {
          !$0.answered || conversation?.decisions.errors[$0.id] != nil
        } ?? []
      for card in cards {
        let identity = "\(card.targetSessionId):\(card.id)"
        guard seenRequests.insert(identity).inserted else { continue }
        let target = connection.sessionList.session(card.targetSessionId) ?? summary
        var entry = item(target, serverName: serverName, unread: unread)
        let decision = OmnigentUIComponents.DecisionCard(card)
        (entry.id, entry.decision, entry.kind, entry.preview) = (
          "request-\(identity)", decision, decision.kind == .approval ? .approval : .question,
          summaryText(decision)
        )
        let store = conversation?.decisions
        entry.phase =
          if let failure = store?.errors[card.id] {
            .failed(message: failure.message)
          } else if let answer = store?.answers[card.id] { answer.answeredPhase } else {
            card.answered ? .answered(summary: "Answered") : .pending
          }
        entry.isReadOnly = conversation?.header?.readOnly ?? summary.isReadOnly
        items.append(entry)
      }
      if cards.isEmpty, let entry = sessionItem(summary, connection: connection, unread: unread) {
        items.append(entry)
      }
    }
    if let pages = connection.pages {
      items += pages.unseenComments(viewerID: connection.sessionList.viewerID).compactMap {
        comment in
        guard let session = connection.sessionList.session(comment.sessionId), !session.isArchived
        else { return nil }
        let author = comment.author ?? "Someone"
        var entry = InboxItem(
          id: commentPrefix + comment.id, kind: .comment, sessionId: comment.sessionId,
          sessionTitle: session.title, preview: "\(author): \(comment.body)",
          date: comment.createdAt.unixDate)
        (entry.comment, entry.agentName) = (
          InboxComment(
            author: author, path: comment.path, anchor: comment.anchor.map(anchorDisplayText),
            body: comment.body), session.agentName
        )
        return entry
      }
    }
    for index in items.indices {
      let entry = items[index]
      if let hostID = connection.sessionList.session(entry.sessionId)?.configuration?.hostId {
        let host = connection.creationStore?.catalog.value?.hosts.first { $0.hostId == hostID }
        items[index].executionContext += " · \(host?.name ?? "Host \(hostID)")"
      }
      if let read = readRevisions[entry.id], read >= entry.date.timeIntervalSince1970 {
        items[index].isUnread = false
      }
    }
    var state = InboxViewState(items: items + InboxFeedsMapping.items(connection))
    (state.needsYouCount, state.failedSessionCount, state.isAssembling) = (
      Int(connection.sessionList.attentionTotals.sessionsNeedingYou),
      (connection.pages?.commentErrors.count ?? 0) + (connection.pages?.outputErrors.count ?? 0),
      isAssembling(connection)
    )
    (state.hasMoreSessions, state.isLoadingMoreSessions) = (
      connection.sessionList.paging.hasMore, connection.sessionList.paging.isLoading
    )
    InboxFeedsMapping.apply(connection, to: &state)
    return state
  }
  static func isAssembling(_ connection: ConnectionStore) -> Bool {
    if !connection.sessionList.isLoaded || connection.pages?.isReadingInbox == true { return true }
    return connection.sessionList.needsResponse.contains {
      guard let conversation = connection.conversations[$0.id] else { return false }
      return !conversation.isHydrated && conversation.errors.isEmpty
    }
  }
  private static func sessionItem(
    _ summary: OmnigentCoreFFI.SessionSummary, connection: ConnectionStore, unread: Set<String>
  ) -> InboxItem? {
    let reply = connection.pages?.replies[summary.id]
    let unseen = connection.sessionList.unreadIDs.contains(summary.id) && !summary.isArchived
    guard summary.status == .needsResponse || unread.contains(summary.id) || unseen || reply != nil
    else { return nil }
    var entry = item(summary, serverName: connection.connectedServer?.serverName, unread: unread)
    if let failure = connection.conversations[summary.id]?.errors.last {
      entry.preview = failure.message
    }
    if summary.status != .needsResponse {
      if let output = connection.pages?.latestOutputs[summary.id] {
        (entry.preview, entry.fullText) = (output.preview, output.fullText)
      }
      (entry.isUnread, entry.isError) = (
        entry.isUnread || unseen || reply != nil, summary.failureMessage != nil
      )
      if let failure = summary.failureMessage, entry.preview == "Failed" { entry.preview = failure }
      let phase: InboxReplyPhase =
        switch reply {
        case nil: .idle
        case .sending: .sending
        case .sent: .sent
        case .failed(let error): .failed(message: error.message)
        }
      (entry.canReply, entry.reply) = (!summary.isReadOnly && !summary.isArchived, phase)
    }
    return entry
  }
  static func commentID(_ item: InboxItem) -> String? {
    item.kind == .comment && item.id.hasPrefix(commentPrefix)
      ? String(item.id.dropFirst(commentPrefix.count)) : nil
  }
  static func summaryText(_ card: OmnigentUIComponents.DecisionCard) -> String {
    if let command = card.permissions.command { return command.command }
    if case .form(let fields) = card.kind {
      return ([card.detail] + fields.map(\.title)).filter { !$0.isEmpty }.joined(separator: "\n")
    }
    return card.detail.isEmpty ? card.title : card.detail
  }
  private static func item(
    _ summary: OmnigentCoreFFI.SessionSummary, serverName: String?, unread: Set<String>
  ) -> InboxItem {
    var entry = InboxItem(
      id: "session-\(summary.id)", kind: summary.status == .needsResponse ? .approval : .unread,
      sessionId: summary.id, sessionTitle: summary.title, preview: summary.preview,
      date: summary.updatedAt.unixDate, isUnread: unread.contains(summary.id))
    (entry.agentName, entry.isPinned, entry.isReadOnly) = (
      summary.agentName, summary.isPinned, summary.isReadOnly
    )
    entry.executionContext = [serverName ?? "Connected server", summary.workspace].filter {
      !$0.isEmpty
    }.joined(separator: " · ")
    return entry
  }
}
final class InboxFeedsPolling {
  static let interval: Duration = .seconds(300)
  private let feeds = NativeObservation()
  private let comments = NativeObservation()
  private var polling: Task<Void, Never>?
  private var reading: Task<Void, Never>?
  init(connection: ConnectionStore) {
    feeds.bind {
      let offered = connection.pages?.offered
      return "\(connection.accountStorageScope):\(offered?.inboxItems == true):"
        + "\(offered?.automationInbox == true):\(connection.health.reconnections)"
    } update: { [weak self] _ in
      guard let self else { return }
      polling?.cancel()
      guard let pages = connection.pages, connection.connectedServer != nil else { return }
      pages.bindSeenComments(key: Self.seenCommentsKey(connection))
      pages.feeds.bindReadFailures(key: Self.readFailuresKey(connection))
      polling = Task {
        while !Task.isCancelled {
          await pages.refreshInboxFeeds()
          try? await Task.sleep(for: Self.interval)
        }
      }
    }
    comments.bind {
      Self.commentSignature(connection)
    } update: { [weak self] _ in
      guard let self else { return }
      reading?.cancel()
      reading = Task {
        guard !Task.isCancelled else { return }
        await connection.pages?.refreshComments(Array(connection.sessionList.sessionsByID.values))
      }
    }
  }
  isolated deinit {
    polling?.cancel()
    reading?.cancel()
  }
  static func seenCommentsKey(_ connection: ConnectionStore) -> String {
    "omnigent.inbox.seenComments.\(connection.accountStorageScope)"
  }
  static func readFailuresKey(_ connection: ConnectionStore) -> String {
    "omnigent.inbox.readAutomationRuns.\(connection.accountStorageScope)"
  }
  static func commentSignature(_ connection: ConnectionStore) -> [String] {
    connection.sessionList.sessionsByID.values.filter { $0.commentsCount > 0 }.map {
      "\($0.id):\($0.commentsCount)"
    }.sorted()
  }
}
extension InboxView: PageContent {}
struct InboxTriageAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: @MainActor (String) -> Void
  var startSession: ((String) -> Void)?
  var openAutomation: ((String) -> Void)?
  var openURL: ((URL) -> Void)?
  var openFile: ((String, UInt64?, String) -> Void)?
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
  private var readKey: String { "omnigent.inbox.read.\(connection.accountStorageScope)" }
  private var unreadSessions: [OmnigentCoreFFI.SessionSummary] {
    connection.sessionList.unreadIDs.compactMap { connection.sessionList.session($0) }.filter {
      !$0.isArchived && $0.status != .needsResponse
    }
  }
  private var replySignature: [String] {
    guard let replies = connection.pages?.replies, !replies.isEmpty else { return [] }
    return replies.keys.sorted().map { id in
      let summary = connection.sessionList.session(id)
      return "\(id):\(summary?.updatedAt ?? 0):\(String(describing: summary?.status))"
    }
  }
  func render(in page: PageAdapterContent<Self>) {
    if page.isVisible {
      if local.readKey != readKey {
        (local.readKey, local.previousReplies) = (readKey, replySignature)
        local.readRevisions = defaults.dictionary(forKey: readKey) as? [String: Double] ?? [:]
        connection.pages?.bindSeenComments(key: InboxFeedsPolling.seenCommentsKey(connection))
        connection.pages?.feeds.bindReadFailures(key: InboxFeedsPolling.readFailuresKey(connection))
      }
      let offered = connection.pages?.offered
      page.load(
        "feeds",
        key: [
          offered?.inboxItems == true, offered?.automationInbox == true, offered?.advisor == true,
        ]
      ) { await connection.pages?.refreshInboxFeeds() }
      page.load("comments", key: InboxFeedsPolling.commentSignature(connection)) {
        await connection.pages?.refreshComments(Array(connection.sessionList.sessionsByID.values))
      }
      page.load("outputs", key: unreadSessions.map { "\($0.id):\($0.updatedAt)" }.sorted()) {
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
    page.show(
      InboxView(
        state: InboxTriageMapping.state(connection: connection, readRevisions: local.readRevisions),
        actions: actions, store: defaults), id: readKey)
    page.banner(NativeValue.bind(local, \.banner))
  }
  func stop() {
    for id in local.ownedSessions { connection.closeConversation(id) }
    local.ownedSessions.removeAll()
    (local.previousReplies, local.readKey) = ([], nil)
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
      }, markRead: markRead,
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
      respond: { card, response in
        guard let conversation = connection.conversations[card.carryingSessionId],
          let original = conversation.decisions.pending.first(where: { $0.id == card.id }),
          conversation.header?.readOnly != true
        else { return }
        Task { await conversation.decisions.resolve(original, with: response) }
      })
    actions.markAllRead = markAllRead
    actions.validateForm = { card, values in
      .fromCore(
        cards: connection.conversations[card.carryingSessionId]?.decisions.pending ?? [],
        cardID: card.id, values: values)
    }
    actions.editReply = { pages?.clearReply($0.sessionId) }
    actions.retry = asyncAction {
      await pages?.refreshComments(Array(connection.sessionList.sessionsByID.values))
      await pages?.refreshLatestOutputs(unreadSessions)
    }
    let paging = connection.sessionList.paging
    actions.loadMoreSessions = { paging.loadMore() }
    actions.openTaggedSession = open
    if let feeds = pages?.feeds {
      actions.takeSuggestionAction = { item, index in
        guard let id = InboxFeedsMapping.suggestionID(item),
          let record = feeds.items.first(where: { $0.id == id }), index < record.actions.count
        else { return }
        Task { await feeds.takeAction(id, index: UInt32(index)) }
        startSession?(record.actions[index].prompt)
      }
      actions.dismissSuggestion = asyncAction { item, choice in
        if let id = InboxFeedsMapping.suggestionID(item) {
          await feeds.dismiss(id, reason: choice.reason)
        }
      }
      actions.openLink = {
        if let sessionID = $0.sessionID {
          open(sessionID)
        } else if let url = $0.url {
          openURL?(url)
        }
      }
      actions.openSource = { open($0.sessionId) }
      if let openAutomation {
        actions.openAutomation = {
          if let id = $0.automationFailure?.automationID { openAutomation(id) }
        }
      }
      (actions.retrySuggestions, actions.loadMoreSuggestions) = (
        asyncAction(feeds.refreshItems), asyncAction(feeds.loadMoreItems)
      )
      (actions.retryAutomations, actions.retryAdvisorSettings, actions.loadMoreAutomations) = (
        asyncAction(feeds.refreshFailures), asyncAction(feeds.advisor.loadSettings),
        asyncAction(feeds.loadMoreFailures)
      )
    }
    return actions
  }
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
      items, filter: filter, wholeFilter: wholeFilter, account: account, advisorID: advisorID)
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
    let (feeds, agent) = (pages.feeds, filter == .advisor ? advisorID : nil)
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
}
enum SidebarAdapter {
  static let offlineText = "Offline \u{2014} showing saved sessions"
  static let refreshingText = "Updating saved sessions\u{2026}"
  static let sharedRunsFolderID = "automation-runs-placeholder"
  static func creatorLookup(_ connection: ConnectionStore) -> SessionCreatorLookup? {
    guard !connection.isOffline, let creation = connection.creationStore else { return nil }
    return SessionCreatorLookup(owner: creation) {
      try? await creation.nestedSource($0).get().title
    }
  }
  static func state(
    list: SessionListStore, display: SessionDisplayOptions,
    sorts: SessionGroupSorts = SessionGroupSorts(), server: ConnectedServer?,
    servers: [ServerChoice] = [], hasProjectDirectory: Bool = false
  ) -> SidebarViewState {
    let (contents, filter) = (list.contents, list.filter)
    let badges = counts(contents.totals)
    let layout = layout(
      sessions: contents.visible, projects: list.projects, display: display, members: list.members,
      isOwned: list.isOwned, manualOrder: list.projectSortMode == .manual,
      hasProjectDirectory: hasProjectDirectory)
    let idle = SessionAttention(state: .idle, requests: 0)
    let listState = SessionListViewState(
      sessions: layout.sessions.map {
        summary($0, attention: contents.attention[$0.id] ?? idle, list: list)
      }, filter: filter, unreadIds: contents.unreadIDs,
      attentionCounts: contents.attention.compactMapValues(requests), filterCounts: badges.filters,
      phase: phase(list))
    let current = server.map(ServerChoice.init)
    let choices = (current.map { [$0] } ?? []) + servers.filter { $0.id != current?.id }
    let shown = layout.sessions.keyed(by: \.id)
    var state = SidebarViewState(
      list: listState,
      rowInfo: layout.sessions.keyed(by: \.id) {
        rowInfo(
          $0, isOwned: list.isOwned($0), environments: list.hostEnvironments,
          hasDraft: contents.draftSessionIDs.contains($0.id), lookup: { shown[$0] })
      }, projects: layout.projects, inboxCount: badges.inbox, showsCanvas: false, display: display,
      quickFilter: filter == .all || filter == .archived ? nil : filter, servers: choices,
      currentServerID: current?.id)
    (state.paging, state.groupSorts) = (paging(list), sorts)
    if display.details.contains(.project) {
      for project in list.projects {
        if let id = project.id {
          state.projectsByID[id] = SessionProject(
            id: id, name: project.name, sessionIds: [], projectID: id, icon: project.icon)
        }
      }
    }
    return state
  }
  static func counts(_ totals: AttentionTotals) -> SidebarCounts {
    SidebarCounts(
      inbox: Int(max(totals.requests, totals.sessionsNeedingYou)) + Int(totals.unread),
      filters: [.running: Int(totals.working), .needsResponse: Int(totals.sessionsNeedingYou)])
  }
  static func counts(_ totals: AttentionTotals, list: SessionListStore, pages: PagesStore?)
    -> SidebarCounts
  { includingInboxPages(counts(totals), list: list, pages: pages) }
  private static func includingInboxPages(
    _ counts: SidebarCounts, list: SessionListStore, pages: PagesStore?
  ) -> SidebarCounts {
    guard let pages else { return counts }
    var counts = counts
    counts.inbox += pages.unseenComments(viewerID: list.viewerID).count
    if pages.offered?.automationInbox == true {
      counts.inbox += pages.feeds.unreadFailures.count
      counts.inboxIsAtLeast = pages.feeds.hasMoreFailures
    }
    if pages.offered?.inboxItems == true {
      counts.inbox += Int(clamping: pages.feeds.unreadCount)
      counts.inboxIsAtLeast = counts.inboxIsAtLeast || pages.feeds.unreadCountCapped
    }
    return counts
  }
  static func requests(_ attention: SessionAttention) -> Int? {
    attention.state == .needsYou ? Int(attention.requests) : nil
  }
  static func live(_ list: SessionListStore, pages: PagesStore? = nil) -> SidebarLive {
    SidebarLive(
      rowSource: list, row: { row($0, list: list, showsDraft: $1) },
      counts: { counts(list.attentionTotals, list: list, pages: pages) },
      inboxBadge: {
        let pending = Int(max(list[total: \.requests], list[total: \.sessionsNeedingYou]))
        return includingInboxPages(
          SidebarCounts(inbox: pending + Int(list[total: \.unread])), list: list, pages: pages
        ).inboxBadge
      },
      filterCount: {
        switch $0 {
        case .running: Int(list[total: \.working])
        case .needsResponse: Int(list[total: \.sessionsNeedingYou])
        default: nil
        }
      })
  }
  static func row(_ id: String, list: SessionListStore, showsDraft: Bool) -> SidebarRowContent? {
    guard let session = list.session(id) else { return nil }
    let attention = list.attention(of: id)
    var info = rowInfo(
      session, isOwned: list.isOwned(session), environments: list.hostEnvironments,
      hasDraft: showsDraft && list.hasDraft(id), lookup: list.sessionWithoutActivity)
    info.goal = list.sidebarGoal(for: session).map(SessionToolsAdapter.goal)
    return SidebarRowContent(
      session: summary(session, attention: attention, list: list), info: info,
      isUnread: list.isUnread(id), requests: requests(attention))
  }
  static func summary(
    _ record: OmnigentCoreFFI.SessionSummary, attention: SessionAttention, list: SessionListStore
  ) -> OmnigentUIComponents.SessionSummary {
    var result = OmnigentUIComponents.SessionSummary(record, attention: attention)
    let muted = list.mutedProjects
    if !muted.isEmpty,
      projectMembers(projects: muted, sessions: [record], viewerId: list.viewerID).contains(where: {
        !$0.isEmpty
      })
    {
      (result.isMuted, result.isMutedByProject) = (true, true)
    }
    return result
  }
  static func layout(
    sessions: [OmnigentCoreFFI.SessionSummary], projects: [ProjectSummary],
    display: SessionDisplayOptions, members: ([OmnigentCoreFFI.SessionSummary]) -> [[String]],
    isOwned: (OmnigentCoreFFI.SessionSummary) -> Bool, manualOrder: Bool = false,
    hasProjectDirectory: Bool = false
  ) -> (sessions: [OmnigentCoreFFI.SessionSummary], projects: [SessionProject]) {
    let loaded = sessions.keyed(by: \.id)
    let pinned = Set(
      sessions.filter { session in
        session.family.map {
          sessionShowsPinned(
            session: session, representative: $0.representativeId.flatMap { loaded[$0] })
        } ?? session.isPinned
      }.map(\.id))
    var folders: [SessionProject] = []
    if display.groupBy == .default || hasProjectDirectory {
      let groups = members(sessions.filter { !pinned.contains($0.id) })
      folders = zip(projects, groups).map { project, ids in
        SessionProject(
          id: projectFolderId(project: project), name: project.name, sessionIds: ids,
          projectID: project.id, icon: project.icon, isMuted: project.muted)
      }
      if display.show == .all || display.show == .mine {
        folders = withAutomationRuns(
          folders, sessions: sessions, pinned: pinned, manualOrder: manualOrder)
      }
    }
    let filed = display.groupBy == .default ? Set(folders.flatMap(\.sessionIds)) : []
    let shown = sessions.filter { session in
      if pinned.contains(session.id) || filed.contains(session.id) { return true }
      return switch display.show {
      case .all, .archived: true
      case .mine: isOwned(session)
      case .shared: !isOwned(session)
      }
    }
    return (shown, folders)
  }
  static func rowInfo(
    _ session: OmnigentCoreFFI.SessionSummary, isOwned: Bool,
    environments: [String: SessionEnvironment] = [:], hasDraft: Bool = false,
    lookup: (String) -> OmnigentCoreFFI.SessionSummary? = { _ in nil }
  ) -> SessionRowInfo {
    let config = session.configuration
    let repo: String? =
      session.workspace.hasPrefix("/") || session.workspace.hasPrefix("~")
      ? session.workspace.split(separator: "/").last.map(String.init) : nil
    var info = SessionRowInfo(
      harness: config?.harness,
      environment: environments.isEmpty
        ? nil : config.map { environmentLabel($0.hostId.map { environments[$0] ?? .remote }) },
      repo: repo, branch: config?.gitBranch, createdAt: session.createdAt, isShared: !isOwned,
      hasDraft: hasDraft,
      isDisconnected: config.map { executionUnavailableReason(configuration: $0) != nil } ?? false)
    (info.createdBy, info.goal, info.backgroundOnly) = (
      isOwned ? (session.owner == nil ? nil : "You") : session.owner,
      session.currentGoalObservation?.goal.map(SessionToolsAdapter.goal),
      session.backgroundWorkRunning && session.status == .idle
    )
    (info.projectID, info.projectLabel, info.creatorSessionID, info.runsOnHost) = (
      session.projectId, session.projectLabel, session.createdBySessionId, config?.hostId != nil
    )
    (info.pullRequest, info.pullRequestsSynced) = (
      session.pullRequest.map(SessionRowPullRequest.init), session.pullRequestsSynced
    )
    if let phase = SandboxAdapter.phase(session, environments: environments, lookup: lookup) {
      (info.hasLiveSandbox, info.isSandboxOff) = (
        SandboxAdapter.isAlive(phase), phase == .asleep || phase == .offline
      )
    }
    if let launch = SandboxAdapter.launchNote(config?.sandboxLaunch) {
      info.environment = launch.label
      if launch.standing == .failed {
        info.disconnectedLabel = launch.line
      } else {
        info.isDisconnected = false
      }
    }
    return info
  }
  static func environmentLabel(_ environment: SessionEnvironment?) -> String {
    switch environment ?? .localMachine {
    case .localMachine: "Local machine"
    case .thisMachine: AppPlatform.isMac ? "This Mac" : "This device"
    case .remote: "Remote"
    case .sandbox(let label): label
    }
  }
  static func savedListNotice(_ connection: ConnectionStore) -> SidebarSavedListNotice? {
    if connection.isOffline { return .offline(offlineText) }
    return connection.isShowingSavedList ? .refreshing(refreshingText) : nil
  }
  static func applyOfferedPages(_ connection: ConnectionStore, to state: inout SidebarViewState) {
    let offered = connection.pages?.offered
    state.extensionEntries = (connection.extensions?.navigationEntries ?? []).map {
      SidebarExtensionEntry(
        id: $0.navigation.id, label: $0.navigation.label, icon: $0.navigation.icon,
        extensionID: $0.extensionId, route: $0.page.route)
    }
    (state.showsAutomations, state.showsWorkflows, state.showsUsage, state.showsCanvas) = (
      offered?.automations == true, offered?.workflows == true, offered?.usage == true,
      offered?.canvas == true
    )
    (state.projectBoards, state.showsSharedScope) = (
      offered?.projectKanban == true, offered?.sharing ?? true
    )
  }
  static func pagesFailure(_ connection: ConnectionStore) -> String? {
    connection.isSignedIn ? connection.pages?.offeredReadFailure?.message : nil
  }
  static func webURL(server: ConnectedServer?, sessionID: String) -> URL? {
    guard let server,
      let url = try? conversationUrl(
        serverUrl: server.baseUrl, route: .conversation(sessionId: sessionID))
    else { return nil }
    return URL(string: url)
  }
  static func paging(_ list: SessionListStore) -> SidebarPaging {
    let (paging, projects) = (list.paging, list.paging.projects)
    var result = SidebarPaging(
      hasMore: paging.hasMore, isLoading: paging.isLoading,
      loadedProjects: Set(projects.filter { $0.value.isLoaded }.keys),
      projectsWithMore: Set(projects.filter { $0.value.isLoaded && $0.value.hasMore }.keys),
      loadingProjects: Set(projects.filter { $0.value.isLoading }.keys))
    result.loadedCount = list.contents.attention.count
    return result
  }
  static func phase(_ list: SessionListStore) -> SessionListPhase {
    if let error = list.lastError, !list.isLoaded || !error.isConnectivityProblem {
      return .failed(message: error.message)
    }
    return list.isLoaded ? .loaded : .loading
  }
  static func withAutomationRuns(
    _ folders: [SessionProject], sessions: [OmnigentCoreFFI.SessionSummary], pinned: Set<String>,
    manualOrder: Bool
  ) -> [SessionProject] {
    let (name, filed) = (AutomationsMapping.defaultProjectName, Set(folders.flatMap(\.sessionIds)))
    let runs = sessions.filter {
      $0.isAutomationRun && !pinned.contains($0.id) && !filed.contains($0.id)
    }.map(\.id)
    guard !runs.isEmpty else { return folders }
    var result = folders
    if let index = result.firstIndex(where: { $0.name == name && !$0.isPlaceholder }) {
      result[index].sessionIds += runs
      return result
    }
    var placeholder = SessionProject(id: sharedRunsFolderID, name: name, sessionIds: runs)
    placeholder.isPlaceholder = true
    result.insert(
      placeholder, at: (manualOrder ? nil : result.firstIndex { $0.name > name }) ?? result.count)
    return result
  }
}
extension ServerChoice {
  init(_ server: ConnectedServer) {
    self.init(
      id: Self.normalizedID(server.baseUrl),
      name: ExecutionContext.serverDisplayName(name: server.serverName, baseURL: server.baseUrl),
      url: server.baseUrl, isConnected: true)
  }
}
extension ProjectSummary {
  init(_ project: SessionProject) {
    self.init(id: project.projectID, name: project.name, icon: project.icon, muted: project.isMuted)
  }
}
enum SidebarNestedDraftRows {
  static func applied(to state: SidebarViewState, creation: CreationStore?, list: SessionListStore)
    -> SidebarViewState
  {
    var state = state
    let drafts = creation?.nestedDrafts ?? []
    if !drafts.isEmpty {
      let listed = Array(list.sessionsByID.values)
      for draft in drafts where !listed.contains(where: draft.isReplaced) {
        guard let index = state.list.sessions.firstIndex(where: { $0.id == draft.source.id }) else {
          continue
        }
        var source = state.list.sessions[index]
        let family =
          source.family
          ?? SessionFamilyInfo(
            id: source.id, representativeID: source.id, representativeTitle: source.title,
            isPinned: source.isPinned)
        source.family = family
        state.list.sessions[index] = source
        state.list.sessions.insert(
          OmnigentUIComponents.SessionSummary(
            id: draft.id, title: NestedSessionDraft.title, updatedAt: source.updatedAt,
            workspace: source.workspace, canRename: false, canPin: false, canArchive: false,
            isNestedMember: true, family: family), at: index + 1)
        state.rowInfo[draft.id] = SessionRowInfo(createdAt: draft.createdAt)
        if let folder = state.projects.firstIndex(where: { $0.sessionIds.contains(source.id) }) {
          state.projects[folder].sessionIds.append(draft.id)
        }
        if draft.createdSessionID == nil { state.nestedDrafts[draft.id] = source.id }
      }
    }
    state.composingFolderID = creation?.composingProject.map { projectFolderId(project: $0) }
    return state
  }
}
struct NestedDraftRetirement {
  let connection: ConnectionStore
  func observe(_ changes: NativeObservation) {
    changes.bind {
      let list = connection.sessionList
      return (connection.creationStore?.nestedDrafts ?? []).flatMap { draft in
        [
          draft.createdSessionID.map { list.session($0)?.family != nil } ?? false,
          list.session(draft.source.id)?.isArchived == true,
        ]
      }
    } update: { _ in
      let list = connection.sessionList
      connection.creationStore?.retireNestedDrafts { list.session($0) }
    }
  }
}
@MainActor @Observable
final class SidebarStateMemo: SessionListFollower {
  private struct Inputs: Equatable {
    var placement: Int
    var filter: OmnigentCoreFFI.SessionFilter
    var projects: [ProjectSummary]
    var viewerID: String?
    var environments: [String: SessionEnvironment]
    var phase: SessionListPhase
    var display: SessionDisplayOptions
    var savedFilters: SidebarSessionFilters
    var sorts: SessionGroupSorts
    var server: ConnectedServer?
    var servers: [ServerChoice]
    var hasProjectDirectory: Bool
  }
  @ObservationIgnored private var inputs: Inputs?
  @ObservationIgnored private var cached: SidebarViewState?
  @ObservationIgnored private var draftRows: SidebarDraftRows?
  @ObservationIgnored private weak var followed: SessionListStore?
  @ObservationIgnored private var isStale = false
  private var rearrangements = 0
  @ObservationIgnored private(set) var builds = 0
  func state(
    list: SessionListStore, display: SessionDisplayOptions,
    savedFilters: SidebarSessionFilters = SidebarSessionFilters(),
    sorts: SessionGroupSorts = SessionGroupSorts(), server: ConnectedServer?,
    servers: [ServerChoice] = [], hasProjectDirectory: Bool = false
  ) -> SidebarViewState {
    _ = rearrangements
    if followed !== list {
      list.follow(self)
      (followed, isStale) = (list, true)
    }
    let current = Inputs(
      placement: list.placementRevision, filter: list.filter, projects: list.projects,
      viewerID: list.viewerID, environments: list.hostEnvironments,
      phase: SidebarAdapter.phase(list), display: display, savedFilters: savedFilters, sorts: sorts,
      server: server, servers: servers, hasProjectDirectory: hasProjectDirectory)
    if var cached, !isStale, current == inputs {
      cached.paging = SidebarAdapter.paging(list)
      return cached
    }
    let state = SidebarLoadSignposts.measure("sidebar state", detail: Self.signpostDetail) {
      SidebarAdapter.state(
        list: list, display: display, sorts: sorts, server: server, servers: servers,
        hasProjectDirectory: hasProjectDirectory)
    }
    (inputs, cached, isStale, draftRows) = (
      current, state, false, SidebarDraftRows(state, filters: savedFilters)
    )
    builds += 1
    if SidebarLoadSignposts.isEnabled {
      let detail = Self.signpostDetail(state)
      let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_500_000) { _, _ in
        SidebarLoadSignposts.mark("sidebar drawn", detail)
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
    return state
  }
  func sessionListChanged(_ list: SessionListStore) {
    guard list === followed else { return }
    isStale = true
    guard let inputs, let cached,
      inputs.savedFilters != SidebarSessionFilters() || inputs.display.groupBy == .status
        || inputs.display.groupBy == .updated || inputs.sorts.followsRows
    else { return }
    let next = SidebarAdapter.state(
      list: list, display: inputs.display, sorts: inputs.sorts, server: inputs.server,
      servers: inputs.servers, hasProjectDirectory: inputs.hasProjectDirectory)
    if SidebarArrangement(cached) != SidebarArrangement(next)
      || (inputs.savedFilters != SidebarSessionFilters()
        && inputs.savedFilters.matching(cached).map(\.id)
          != inputs.savedFilters.matching(next).map(\.id))
    {
      rearrangements += 1
    }
  }
  func sessionDraftsChanged(_ list: SessionListStore, ids: Set<String>) {
    guard list === followed, let inputs else { return }
    if isStale {
      if inputs.display.groupBy == .status || inputs.savedFilters.status != nil {
        sessionListChanged(list)
      }
      return
    }
    let (previous, drafts) = (draftRows == nil ? nil : cached, list.contents.draftSessionIDs)
    for id in ids { cached?.rowInfo[id]?.hasDraft = drafts.contains(id) }
    if let previous, let cached, draftRows?.moved(ids, from: previous, to: cached) == true {
      rearrangements += 1
    }
  }
  private static func signpostDetail(_ state: SidebarViewState) -> String {
    let foldered = state.projects.reduce(0) { $0 + $1.sessionIds.count }
    let phase =
      switch state.list.phase {
      case .loaded: "loaded"
      case .loading: "loading"
      case .failed: "failed"
      }
    return "sessions=\(state.list.sessions.count) projects=\(state.projects.count) "
      + "foldered=\(foldered) phase=\(phase)"
  }
}
