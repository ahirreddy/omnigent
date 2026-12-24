import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

// MARK: - Inbox Feeds Mapping
enum InboxFeedsMapping {
  static let suggestionPrefix = "suggestion-"
  static let automationPrefix = "automation-"
  static func items(_ connection: ConnectionStore) -> [InboxItem] {
    guard let pages = connection.pages, let offered = pages.offered else { return [] }
    let feeds = pages.feeds
    let choices = inboxDismissOptions()
    let advisorID = offered.advisor ? feeds.advisor.settings.value?.agentId : nil
    var items: [InboxItem] = []
    if offered.inboxItems {
      items += feeds.items.map {
        suggestion($0, list: connection.sessionList, choices: choices, advisorID: advisorID)
      }
    }
    if offered.automationInbox { items += feeds.unreadFailures.map(failure) }
    return items
  }
  static func apply(_ connection: ConnectionStore, to state: inout InboxViewState) {
    guard let pages = connection.pages, let offered = pages.offered else { return }
    let feeds = pages.feeds
    if offered.inboxItems {
      state.suggestionsFailed = feeds.itemsError != nil
      state.allSuggestionsReadPending = feeds.hasReadContinuation(for: nil)
      state.hasMoreSuggestions = feeds.hasMoreItems
      state.advisorReadPending = feeds.hasReadContinuation(
        for: feeds.advisor.settings.value?.agentId)
      state.isLoadingMoreSuggestions = feeds.isLoadingItems && feeds.itemsLoaded
      state.suggestionWriteFailed = feeds.itemWriteError != nil
      state.unreadSuggestionCount = Int(clamping: feeds.unreadCount)
      state.unreadSuggestionsCapped = feeds.unreadCountCapped
    }
    if offered.advisor {
      state.advisorTab = advisorTab(feeds.advisor.settings)
      if feeds.advisor.settings.error != nil { state.advisorSettingsFailed = true }
    }
    if offered.automationInbox {
      state.automationsFailed = feeds.failuresError != nil
      state.hasMoreAutomations = feeds.hasMoreFailures
      state.isLoadingMoreAutomations = feeds.isLoadingFailures
    }
  }
  static func advisorTab(_ settings: CreationLoad<AdvisorSettingsRecord>) -> InboxAdvisorTab {
    settings.project(
      loading: .loading, failed: { _ in .hidden }, loaded: { $0.enabled ? .shown : .hidden })
  }
  static func suggestion(
    _ record: AgentInboxItemRecord, list: SessionListStore, choices: [InboxDismissChoice],
    advisorID: String? = nil
  ) -> InboxItem {
    let isAdvisor = advisorID != nil && record.agentId == advisorID
    let source = isAdvisor ? nil : list.session(record.sourceSessionId)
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
  static func failure(_ record: AutomationFailureRecord) -> InboxItem {
    var item = InboxItem(
      id: automationPrefix + record.runId, kind: .automationFailure, sessionId: "",
      sessionTitle: record.taskName, preview: record.reason, date: record.at.unixDate,
      isUnread: true)
    item.automationFailure = record
    return item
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

// MARK: - Inbox Triage Mapping
enum InboxTriageMapping {
  private static let commentPrefix = "comment-"
  static func state(connection: ConnectionStore, readRevisions: [String: Double]) -> InboxViewState
  {
    let unread = Set(connection.notifications?.badgeSessionIDs ?? [])
    let sessions = connection.sessionList.sessionsByID.values.sorted {
      $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt
    }
    let serverName = connection.connectedServer?.serverName
    var items: [InboxItem] = []
    var seenRequests: Set<String> = []
    for summary in sessions {
      let conversation = connection.conversations[summary.id]
      let cards =
        conversation?.decisions.cards.filter {
          !$0.answered || conversation?.decisions.errors[$0.id] != nil
        } ?? []
      for card in cards {
        let identity = "\(card.targetSessionId):\(card.id)"
        guard seenRequests.insert(identity).inserted else { continue }
        let target = connection.sessionList.session(card.targetSessionId) ?? summary
        var item = item(target, serverName: serverName, unread: unread)
        item.id = "request-\(identity)"
        let decision = OmnigentUIComponents.DecisionCard(card)
        item.decision = decision
        item.kind = decision.kind == .approval ? .approval : .question
        item.preview = summaryText(decision)
        item.phase = phase(card, store: conversation?.decisions)
        item.isReadOnly = conversation?.header?.readOnly ?? summary.isReadOnly
        items.append(item)
      }
      if cards.isEmpty, let item = sessionItem(summary, connection: connection, unread: unread) {
        items.append(item)
      }
    }
    items += comments(connection)
    for index in items.indices {
      let item = items[index]
      if let hostID = connection.sessionList.session(item.sessionId)?.configuration?.hostId {
        let host = connection.creationStore?.catalog.value?.hosts.first { $0.hostId == hostID }
        items[index].executionContext += " · \(host?.name ?? "Host \(hostID)")"
      }
      if let read = readRevisions[item.id], read >= item.date.timeIntervalSince1970 {
        items[index].isUnread = false
      }
    }
    return viewState(items + InboxFeedsMapping.items(connection), connection: connection)
  }
  private static func viewState(_ items: [InboxItem], connection: ConnectionStore)
    -> InboxViewState
  {
    var state = InboxViewState(items: items)
    state.needsYouCount = Int(connection.sessionList.attentionTotals.sessionsNeedingYou)
    state.failedSessionCount =
      (connection.pages?.commentErrors.count ?? 0) + (connection.pages?.outputErrors.count ?? 0)
    state.isAssembling = isAssembling(connection)
    state.hasMoreSessions = connection.sessionList.paging.hasMore
    state.isLoadingMoreSessions = connection.sessionList.paging.isLoading
    InboxFeedsMapping.apply(connection, to: &state)
    return state
  }
  static func isAssembling(_ connection: ConnectionStore) -> Bool {
    if !connection.sessionList.isLoaded || connection.pages?.isReadingInbox == true { return true }
    return connection.sessionList.needsResponse.contains { summary in
      guard let conversation = connection.conversations[summary.id] else { return false }
      return !conversation.isHydrated && conversation.errors.isEmpty
    }
  }
  private static func sessionItem(
    _ summary: OmnigentCoreFFI.SessionSummary, connection: ConnectionStore, unread: Set<String>
  ) -> InboxItem? {
    let reply = connection.pages?.replies[summary.id]
    let unseen = connection.sessionList.unreadIDs.contains(summary.id) && !summary.isArchived
    guard
      summary.status == .needsResponse || unread.contains(summary.id) || unseen || reply != nil
    else { return nil }
    var item = item(summary, serverName: connection.connectedServer?.serverName, unread: unread)
    if let failure = connection.conversations[summary.id]?.errors.last {
      item.preview = failure.message
    }
    if summary.status != .needsResponse {
      if let output = connection.pages?.latestOutputs[summary.id] {
        (item.preview, item.fullText) = (output.preview, output.fullText)
      }
      item.isUnread = item.isUnread || unseen || reply != nil
      item.isError = summary.failureMessage != nil
      if let failure = summary.failureMessage, item.preview == "Failed" { item.preview = failure }
      (item.canReply, item.reply) = (!summary.isReadOnly && !summary.isArchived, phase(reply))
    }
    return item
  }
  private static func comments(_ connection: ConnectionStore) -> [InboxItem] {
    guard let pages = connection.pages else { return [] }
    return pages.unseenComments(viewerID: connection.sessionList.viewerID).compactMap { comment in
      guard let session = connection.sessionList.session(comment.sessionId), !session.isArchived
      else { return nil }
      let author = comment.author ?? "Someone"
      var item = InboxItem(
        id: commentPrefix + comment.id, kind: .comment, sessionId: comment.sessionId,
        sessionTitle: session.title, preview: "\(author): \(comment.body)",
        date: comment.createdAt.unixDate)
      item.comment = InboxComment(
        author: author, path: comment.path, anchor: comment.anchor.map(anchorDisplayText),
        body: comment.body)
      item.agentName = session.agentName
      return item
    }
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
  private static func phase(_ reply: ReplyState?) -> InboxReplyPhase {
    switch reply {
    case nil: .idle
    case .sending: .sending
    case .sent: .sent
    case .failed(let error): .failed(message: error.message)
    }
  }
  private static func item(
    _ summary: OmnigentCoreFFI.SessionSummary, serverName: String?, unread: Set<String>
  ) -> InboxItem {
    var item = InboxItem(
      id: "session-\(summary.id)", kind: summary.status == .needsResponse ? .approval : .unread,
      sessionId: summary.id, sessionTitle: summary.title, preview: summary.preview,
      date: summary.updatedAt.unixDate, isUnread: unread.contains(summary.id))
    item.agentName = summary.agentName
    item.executionContext = [serverName ?? "Connected server", summary.workspace]
      .filter { !$0.isEmpty }.joined(separator: " · ")
    (item.isPinned, item.isReadOnly) = (summary.isPinned, summary.isReadOnly)
    return item
  }
  private static func phase(_ card: OmnigentCoreFFI.DecisionCard, store: DecisionStore?)
    -> DecisionPhase
  {
    if let failure = store?.errors[card.id] { return .failed(message: failure.message) }
    if let answer = store?.answers[card.id] { return answer.answeredPhase }
    return card.answered ? .answered(summary: "Answered") : .pending
  }
}

// MARK: - Inbox Feeds Polling
final class InboxFeedsPolling {
  static let interval: Duration = .seconds(300)
  private let feeds = NativeObservation()
  private let comments = NativeObservation()
  private var polling: Task<Void, Never>?
  private var reading: Task<Void, Never>?
  init(connection: ConnectionStore) {
    feeds.bind {
      Self.feedsSignature(connection)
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
  private static func feedsSignature(_ connection: ConnectionStore) -> String {
    let offered = connection.pages?.offered
    return "\(connection.accountStorageScope):\(offered?.inboxItems == true):"
      + "\(offered?.automationInbox == true):\(connection.health.reconnections)"
  }
  static func commentSignature(_ connection: ConnectionStore) -> [String] {
    connection.sessionList.sessionsByID.values.filter { $0.commentsCount > 0 }
      .map { "\($0.id):\($0.commentsCount)" }.sorted()
  }
}

// MARK: - Inbox Triage Adapter
extension InboxView: PageContent {}
struct InboxTriageAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: (String) -> Void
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
  var seenCommentsKey: String { InboxFeedsPolling.seenCommentsKey(connection) }
  private var feedsSignature: [Bool] {
    let offered = connection.pages?.offered
    return [
      offered?.inboxItems == true, offered?.automationInbox == true, offered?.advisor == true,
    ]
  }
  private var unreadSignature: [String] {
    unreadSessions.map { "\($0.id):\($0.updatedAt)" }.sorted()
  }
  private var unreadSessions: [OmnigentCoreFFI.SessionSummary] {
    connection.sessionList.unreadIDs.compactMap { connection.sessionList.session($0) }
      .filter { !$0.isArchived && $0.status != .needsResponse }
  }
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
      markRead: markRead,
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
      respond: resolve)
    actions.markAllRead = markAllRead
    actions.validateForm = { card, values in
      let pending = connection.conversations[card.carryingSessionId]?.decisions.pending ?? []
      return .fromCore(cards: pending, cardID: card.id, values: values)
    }
    actions.editReply = { pages?.clearReply($0.sessionId) }
    actions.retry = asyncAction {
      await pages?.refreshComments(Array(connection.sessionList.sessionsByID.values))
      await pages?.refreshLatestOutputs(unreadSessions)
    }
    let paging = connection.sessionList.paging
    actions.loadMoreSessions = { paging.loadMore() }
    actions.openTaggedSession = { open($0) }
    feedActions(&actions)
    return actions
  }
  private func feedActions(_ actions: inout InboxActions) {
    guard let feeds = connection.pages?.feeds else { return }
    actions.takeSuggestionAction = { item, index in
      guard let id = InboxFeedsMapping.suggestionID(item),
        let record = feeds.items.first(where: { $0.id == id }), index < record.actions.count
      else { return }
      Task { await feeds.takeAction(id, index: UInt32(index)) }
      startSession?(record.actions[index].prompt)
    }
    actions.dismissSuggestion = { item, choice in
      guard let id = InboxFeedsMapping.suggestionID(item) else { return }
      Task { await feeds.dismiss(id, reason: choice.reason) }
    }
    actions.openLink = { link in
      if let sessionID = link.sessionID {
        open(sessionID)
      } else if let url = link.url {
        openURL?(url)
      }
    }
    actions.openSource = { open($0.sessionId) }
    if let openAutomation {
      actions.openAutomation = { item in
        if let id = item.automationFailure?.automationID { openAutomation(id) }
      }
    }
    actions.retrySuggestions = asyncAction(feeds.refreshItems)
    actions.loadMoreSuggestions = asyncAction(feeds.loadMoreItems)
    actions.retryAutomations = asyncAction(feeds.refreshFailures)
    actions.retryAdvisorSettings = asyncAction(feeds.advisor.loadSettings)
    actions.loadMoreAutomations = asyncAction(feeds.loadMoreFailures)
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
    Task { await conversation.decisions.resolve(original, with: response) }
  }
}
