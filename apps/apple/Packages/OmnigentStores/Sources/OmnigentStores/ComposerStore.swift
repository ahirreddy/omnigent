public import Foundation
public import Observation
public import OmnigentCoreFFI
import OmnigentWorkspaceUI

/// The composer of one conversation.
@Observable
public final class ComposerStore {
  @ObservationIgnored let mentionHistory = DraftMentionHistory()

  /// The draft text after the last quote.
  public var text = "" {
    didSet {
      guard text != oldValue else { return }
      mentionTextChanged()
      draftDidChange()
    }
  }
  /// Transcript text the draft quotes, each after the text typed before it.
  public internal(set) var quotes: [ReplyQuote] = [] {
    didSet { if quotes != oldValue { draftDidChange() } }
  }
  /// Staged attachments.
  public private(set) var attachments = AttachmentDraft(items: [], selectionError: nil)
  /// A send is in flight.
  public internal(set) var isSending = false
  /// A send is in flight or its outcome is uncertain and unreviewed.
  public internal(set) var isBlocked = false
  @ObservationIgnored var isStoppingSideChat = false
  @ObservationIgnored var sendFinished: (() -> Void)?
  var needsSendReceipt: Bool { isSending || onSendConfirmed != nil }
  @ObservationIgnored var onSendConfirmed: (@MainActor () -> Void)?
  @ObservationIgnored var draftRevision: UInt64 = 0
  /// The last failure.
  public internal(set) var lastError: CoreError?
  /// The session's harness, model and effort, once ``loadConfiguration()`` read them.
  public internal(set) var configuration: SessionConfiguration? {
    didSet {
      if configuration?.harness != oldValue?.harness || configuration?.wrapper != oldValue?.wrapper
      {
        submissionHarnessRevision &+= 1
        nativeSubmissionModes = nil
        nativeQueue = nil
        unconfirmedQueueStart = nil
        nativeQueueIsStale = false
        queueReadRevision &+= 1
      }
      if configuration != oldValue { refreshRules() }
    }
  }
  /// Timing modes reported by the live native terminal.
  public internal(set) var nativeSubmissionModes: NativeSubmissionModes?
  /// The host's most recent view of the admitted queue.
  public internal(set) var nativeQueue: HarnessQueue?
  /// Whether the latest attempt to read the native queue failed.
  public internal(set) var nativeQueueIsStale = false
  /// The queue action awaiting the host’s acknowledgement.
  public internal(set) var startingQueueAction: String?
  struct UnconfirmedQueueStart: Equatable {
    let action: String
    var stillOffered = false
  }
  var unconfirmedQueueStart: UnconfirmedQueueStart?
  @ObservationIgnored var queueReadRevision = 0
  @ObservationIgnored var submissionHarnessRevision = 0
  let submissionModesRead = ConfigurationRead<NativeSubmissionModes>()
  /// Their display labels.
  public internal(set) var configurationLabels: ConfigurationLabels?
  /// What the session may switch to, and the host's model preview.
  public internal(set) var configurationCatalog: ConfigurationCatalog? {
    didSet { if configurationCatalog != oldValue { refreshRules() } }
  }
  /// The skills the session's host offers, once ``loadSkills()`` read them.
  public internal(set) var skills: [Skill] = [] {
    didSet { if skills != oldValue { refreshRules() } }
  }
  /// Why the skill list is missing or incomplete; `nil` when complete.
  public internal(set) var skillsProblem: String?
  /// The output of the last local command (`/help`, a usage line), until dismissed.
  public internal(set) var commandNotice: String?
  /// What the server offers for `/` commands, once ``loadSkills()`` read it.
  public internal(set) var slashOptions = SlashOptions(serverClears: false) {
    didSet { if slashOptions != oldValue { refreshRules() } }
  }
  /// Bumped by `/permissions`: the composer opens its approval-mode picker.
  public internal(set) var approvalPickerRequests = 0
  /// The session has a Goal control, so `/goal` opens the Goal sheet.
  public var offersGoal = false { didSet { if offersGoal != oldValue { refreshRules() } } }
  /// The `/rewind` picker, while it is open.
  public internal(set) var rewindPicker: RewindPicker?
  /// A sent message waiting to replace the draft, until the user confirms or keeps the draft.
  public internal(set) var pendingEdit: String?
  /// Bumped each time a sent message is loaded to edit, so the composer takes focus.
  public internal(set) var editLoads = 0
  var rules = ConfigurationRules()
  /// Workspace paths matching the draft's `@` mention, for the `@` menu.
  public internal(set) var mentionCandidates: [String] = []
  /// Local review comments attached to the draft, sent after its text.
  public internal(set) var reviewComments: [LocalReviewComment] = []
  /// Workspace paths tagged with `@`, shown as chips and sent as marker lines ahead of the text.
  public internal(set) var mentions: [String] = [] {
    didSet {
      if mentions != oldValue, !isRestoring {
        draftRevision &+= 1
        draftStored?(savedDraft)
      }
    }
  }
  /// Why the `@` menu has no results (the workspace search failed); `nil` otherwise.
  public internal(set) var mentionProblem: String?
  /// Finds workspace paths for an `@` query; `nil` turns mentions off.
  public var searchMentions: (@MainActor (String) async throws -> [String])? {
    didSet { mentionTextChanged() }
  }
  var mentionQuery: String?
  var mentionTask: Task<Void, Never>?
  /// A configuration change is in flight.
  public internal(set) var isApplyingConfiguration = false
  /// The last configuration failure.
  public internal(set) var configurationError: CoreError?
  /// Messages queued to send after the running turn.
  public internal(set) var queue = MessageQueue()
  /// Messages that did not go out and could not return to the field, as the user had typed since.
  public internal(set) var unsentOffers: [UnsentSend] = []
  /// The session's workspace path, from the last configuration read.
  public internal(set) var workspace: String?

  let sessionID: String
  @ObservationIgnored var uploadHTTP: (any HttpTransport)?
  @ObservationIgnored private var activeUploads: [UInt64: AttachmentUploadRequest] = [:]
  let snapshotRead = ConfigurationRead<SessionSummary>()
  let catalogRead = ConfigurationRead<ConfigurationCatalog>()
  let core: ClientCore
  /// The `/mcp` panel the draft opens.
  public let mcp: McpPanelStore
  /// The `/btw` answer closed here, by ``quickAnswerKey(question:answer:)``.
  public internal(set) var dismissedQuickAnswer: String?
  private var applyingCoreText = false
  @ObservationIgnored private var isRestoring = false
  @ObservationIgnored private var hadDraft = false
  @ObservationIgnored var inFlight: UnsentSend?
  @ObservationIgnored var followUps: Set<Int> = []
  @ObservationIgnored var draftChanged: ((Bool) -> Void)?
  @ObservationIgnored var draftStored: ((SavedDraft) -> Void)?
  @ObservationIgnored var conversationFacts: (@MainActor () -> ConversationFacts?)?
  /// Called as a message that asks the session's agent to fork a side chat goes out.
  @ObservationIgnored public var awaitSideChatFork: (@MainActor () -> (@MainActor () -> Void)?)?
  @ObservationIgnored var reportedApprovalMode: String?
  @ObservationIgnored var lastApprovalSectionMode: String?
  /// Changes when an external harness switch invalidates the loaded picker and its actions.
  public internal(set) var configurationRevision = 0
  @ObservationIgnored var terminalSettings: SessionSettings?
  @ObservationIgnored var supersededTerminal: SessionRuntimeIdentity?
  @ObservationIgnored var eventsBeforeAnswer: @MainActor () async -> Void = {}
  @ObservationIgnored weak var transcript: ConversationStore?
  @ObservationIgnored var hostRecheck: Task<Void, Never>?
  @ObservationIgnored var hostRecheckDelay: Duration = .seconds(60)

  init(sessionID: String, core: ClientCore) {
    self.sessionID = sessionID
    self.core = core
    mcp = McpPanelStore(sessionID: sessionID, core: core)
  }

  /// Whether a send could start now.
  public var canSend: Bool {
    !isSending && !isBlocked
      && (!draftMessage.trimmed.isEmpty || !attachments.items.isEmpty || !mentions.isEmpty
        || !reviewComments.isEmpty)
  }

  private func draftDidChange() {
    guard !isRestoring else { return }
    draftRevision &+= 1
    let message = draftMessage
    let hasDraft = !message.trimmed.isEmpty
    if hasDraft != hadDraft {
      hadDraft = hasDraft
      draftChanged?(hasDraft)
    }
    draftStored?(savedDraft)
    guard !applyingCoreText else { return }
    recordingError { try core.updateComposer(sessionId: sessionID, text: message) }
  }

  /// Reads the skills the session's host offers, for the `/` menu.
  public func loadSkills() async {
    do {
      let catalog = try await core.sessionSkills(sessionId: sessionID)
      if skills != catalog.skills { skills = catalog.skills }
      let problem =
        catalog.warnings.isEmpty
        ? nil : "Some skills could not be read: \(catalog.warnings.joined(separator: "; "))"
      if skillsProblem != problem { skillsProblem = problem }
    } catch {
      skillsProblem = "Skills are unavailable: \(coreError(error).message)"
    }
    await loadSlashOptions()
  }

  /// Stages a file.
  @discardableResult
  public func addAttachment(
    filename: String, mediaType: String?, data: Data, reportsFailure: Bool = true
  ) -> UInt64? {
    defer { refreshAttachments() }
    do {
      let id = try core.addAttachment(
        sessionId: sessionID, filename: filename, mediaType: mediaType, data: data)
      lastError = nil
      return id
    } catch {
      if reportsFailure { lastError = coreError(error) }
      return nil
    }
  }

  /// Uploads a staged file.
  public func upload(_ id: UInt64) async {
    do {
      try await transfer(id, firstMessage: false)
      lastError = nil
    } catch is CancellationError {
      return
    } catch {
      lastError = coreError(error)
    }
  }

  func transfer(_ id: UInt64, firstMessage: Bool) async throws {
    guard activeUploads[id] == nil else {
      throw CoreError.InvalidState(message: "File is uploading.")
    }
    defer { refreshAttachments() }
    guard let uploadHTTP else {
      if firstMessage {
        try await core.uploadFirstAttachment(sessionId: sessionID, itemId: id)
      } else {
        try await core.uploadAttachment(sessionId: sessionID, itemId: id)
      }
      return
    }
    let request = AttachmentUploadRequest(http: uploadHTTP) { [weak self] in
      self?.refreshAttachments()
    }
    activeUploads[id] = request
    defer { activeUploads[id] = nil }
    do {
      try await core.transferAttachment(
        sessionId: sessionID, itemId: id, firstMessage: firstMessage, transport: request)
    } catch {
      if !request.cancelled { throw error }
    }
    if request.cancelled {
      try core.removeAttachment(sessionId: sessionID, itemId: id)
      throw CancellationError()
    }
  }

  /// Removes a staged file.
  public func removeAttachment(_ id: UInt64) {
    if let request = activeUploads[id] {
      request.cancel()
      return
    }
    recordingError { try core.removeAttachment(sessionId: sessionID, itemId: id) }
    refreshAttachments()
  }

  func streamReady() {
    settleConfirmedSend()
    recordingError { setText(fromCore: try core.composerText(sessionId: sessionID)) }
    refreshAttachments()
    refreshBlocked()
  }

  func setText(fromCore value: String) {
    guard value != draftMessage else { return }
    applyingCoreText = true
    quotes = []
    text = value
    applyingCoreText = false
  }

  func refreshAttachments() {
    recordingError { attachments = try core.attachmentDraft(sessionId: sessionID) }
  }

  func refreshBlocked() {
    recordingError { isBlocked = try core.isSendBlocked(sessionId: sessionID) }
  }

  @discardableResult
  func recordingError<Value>(_ body: () throws -> Value) -> Value? {
    do { return try body() } catch {
      lastError = coreError(error)
      return nil
    }
  }

  @discardableResult
  func recordingAsyncError<Value>(_ body: () async throws -> Value) async -> Value? {
    do { return try await body() } catch {
      lastError = coreError(error)
      return nil
    }
  }
}

/// What the caller still has to do after ``ComposerStore/send()``.
public enum ComposerSendOutcome: Sendable, Equatable {
  case handled
  case newSession
  case sideChat(question: String)
  case goal
  case rewind
  case openSession(String)
}

struct ConversationFacts: Equatable {
  var tokensUsed: UInt64?
  var contextWindow: UInt64?
  var items: Int
  var isRunning: Bool
  var hostOnline: Bool
  var permissionLevel: Int64?
}

extension ComposerStore {
  /// Stages a large paste and starts its upload. A refusal keeps the ordinary text paste active.
  public func stagePastedText(filename: String, data: Data) -> Bool {
    stagePastedFile(filename: filename, mediaType: "text/plain", data: data, isTextPaste: true)
      != nil
  }

  /// Returns the staged ID immediately so the editor can bind a reference before upload finishes.
  public func stagePastedFile(filename: String, mediaType: String?, data: Data, isTextPaste: Bool)
    -> UInt64?
  {
    guard
      let id = addAttachment(
        filename: filename, mediaType: mediaType, data: data, reportsFailure: !isTextPaste)
    else { return nil }
    Task { await upload(id) }
    return id
  }

  // MARK: - Commands
  /// Sends the draft and the uploaded attachments.
  @discardableResult
  public func send() async -> ComposerSendOutcome {
    let level = conversationFacts?()?.permissionLevel
    if shellInput(text: text, permissionLevel: level)?.refusal != nil { return .handled }
    switch slashAction() {
    case nil, .sendText: await deliverMessage()
    case .sendGoal(let message):
      text = message
      await deliverMessage()
    case .runSkill(let name, let arguments):
      await deliverCommand {
        try await $0.runSkill(sessionId: $1, text: $2, name: name, arguments: arguments)
      }
    case .compact: await deliverCommand { try await $0.compact(sessionId: $1, text: $2) }
    case .setModel(let model):
      text = ""
      await selectModel(model)
    case .setEffort(let effort):
      text = ""
      await selectEffort(effort)
    case .clear:
      if let successor = await clearContext() { return .openSession(successor) }
    case .some(let action): return runLocally(action)
    }
    return .handled
  }

  /// `text` as a shell command (a leading `!` in Claude Code and Codex native sessions).
  public func shellInput(text: String, permissionLevel: Int64?) -> ShellInput? {
    composerShellInput(
      text: text, harness: configuration?.harness, permissionLevel: permissionLevel,
      mentions: !mentions.isEmpty, quotes: !quotes.isEmpty, reviewComments: !reviewComments.isEmpty)
  }

  /// Hides ``commandNotice``.
  public func dismissCommandNotice() {
    if commandNotice == nil { unconfirmedQueueStart = nil }
    commandNotice = nil
  }

  /// Puts `text` in another session's composer, for example a new side chat's question.
  public func seedDraft(_ text: String, forSession sessionID: String) {
    recordingError { try core.updateComposer(sessionId: sessionID, text: text) }
  }

  /// The host is back: messages held for it queue again and the queue drains.
  public func releaseHeldMessages() async {
    hostRecheck?.cancel()
    hostRecheck = nil
    guard queue.isHoldingForHost else { return }
    queue.releaseHeld()
    await drainQueue(isRunning: conversationFacts?()?.isRunning ?? false)
  }

  private func runLocally(_ action: SlashAction) -> ComposerSendOutcome {
    switch action {
    case .newSession:
      text = ""
      return .newSession
    case .sideChat(let question): return .sideChat(question: question)
    case .context: commandNotice = contextReport()
    case .mcp: commandNotice = nil
    case .permissions: openApprovalPicker()
    case .show(let output): commandNotice = output
    case .goal:
      text = ""
      commandNotice = nil
      return .goal
    case .rewind:
      text = ""
      commandNotice = nil
      rewindPicker = RewindPicker(sessionID: sessionID, core: core)
      return .rewind
    case .sendText, .sendGoal, .runSkill, .compact, .setModel, .setEffort, .clear: break
    }
    return .handled
  }

  func slashAction() -> SlashAction? {
    let message = draftMessage
    let trimmed = message.drop { $0.isWhitespace }
    guard trimmed.hasPrefix("/") || trimmed.hasPrefix("$"), let configuration else { return nil }
    return OmnigentCoreFFI.slashAction(
      text: message,
      hasAttachments: !attachments.items.isEmpty || !mentions.isEmpty || !reviewComments.isEmpty,
      configuration: configuration,
      skills: skills, options: commandOptions)
  }

  var commandOptions: SlashOptions {
    var options = slashOptions
    options.goal = offersGoal
    return options
  }

  private func loadSlashOptions() async {
    do {
      let options = try await core.slashOptions()
      if slashOptions != options { slashOptions = options }
    } catch {
      if skillsProblem == nil {
        skillsProblem = "Some commands are unavailable: \(coreError(error).message)"
      }
    }
  }

  func hostCameOnline() {
    guard queue.isHoldingForHost else { return }
    Task { await releaseHeldMessages() }
  }

  func scheduleHostRecheck() {
    guard conversationFacts?()?.hostOnline ?? false, hostRecheck == nil else { return }
    let delay = hostRecheckDelay
    hostRecheck = Task { [weak self] in
      guard await sleepIfNotCancelled(for: delay), let self else { return }
      hostRecheck = nil
      await releaseHeldMessages()
    }
  }

  private func clearContext() async -> String? {
    guard !refusesDuringSend() else { return nil }
    let command = text
    text = ""
    commandNotice = nil
    do {
      return try await core.clearContext(sessionId: sessionID)
    } catch {
      if text.isEmpty { text = command }
      lastError = coreError(error)
      return nil
    }
  }

  private func contextReport() -> String {
    let facts = conversationFacts?()
    return OmnigentCoreFFI.contextReport(
      configuration: configuration, tokensUsed: facts?.tokensUsed,
      contextWindow: facts?.contextWindow, items: UInt64(facts?.items ?? 0))
  }

  private func openApprovalPicker() {
    text = ""
    commandNotice = nil
    approvalPickerRequests += 1
  }

  // MARK: - Mentions

  /// The query of the `@` mention being typed at the end of `draft`.
  public static func mentionQuery(in draft: String) -> String? {
    WorkspacePaths.mentionStart(in: draft).map { String(draft[draft.index(after: $0)...]) }
  }

  /// Tags `path` (a workspace file, or a folder ending in `/`) to go with the next message.
  public func addMention(_ path: String) { addUniqueMention(path) }

  /// Untags `path`.
  public func removeMention(_ path: String, undoManager: UndoManager? = nil) {
    mentionHistory.remove(path, from: self, using: undoManager)
  }

  private func mentionTextChanged() {
    guard let search = searchMentions else { return }
    updateMentionSearch(
      query: Self.mentionQuery(in: text), errorPrefix: "Workspace search failed", search: search)
  }

  /// The `@` menu's rows for `query`, as on the web.
  public static func mentionRows(
    query: String, listing: [MentionEntry], matches: [MentionEntry] = [], limit: Int = 50
  ) -> [String] {
    let slash = query.lastIndex(of: "/")
    let folder = slash.map { String(query[...$0]) } ?? ""
    let filter = (slash.map { String(query[query.index(after: $0)...]) } ?? query).lowercased()
    let browsed =
      listing
      .filter { filter.isEmpty || $0.name.lowercased().contains(filter) }
      .sorted {
        $0.isDirectory != $1.isDirectory
          ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }
    let deeper = filter.isEmpty ? [] : matches.filter { $0.path.hasPrefix(folder) }
    var seen = Set<String>()
    return (browsed + deeper).map(\.row).filter { seen.insert($0).inserted }.prefix(limit)
      .map(\.self)
  }
}

/// A workspace file or folder for the `@` menu.
public struct MentionEntry: Hashable, Sendable {
  /// Workspace-relative path, without a trailing `/`.
  public var path: String
  /// The last path component.
  public var name: String
  /// A folder rather than a file.
  public var isDirectory: Bool

  /// Creates an entry.
  public init(path: String, name: String? = nil, isDirectory: Bool) {
    let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
    self.path = trimmed
    self.name = name ?? trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    self.isDirectory = isDirectory
  }

  var row: String { isDirectory ? path + "/" : path }
}

extension ComposerStore {
  // MARK: - Quotes

  /// What sending the draft sends: the quotes, a blank line apart, then ``text``.
  public var draftMessage: String {
    quotes.isEmpty ? text : replyDraftMessage(draft: ReplyDraft(quotes: quotes, text: text))
  }

  /// Quotes `selection` after the draft.
  public func quote(_ selection: String) {
    apply(replyDraftQuoting(draft: ReplyDraft(quotes: quotes, text: text), selection: selection))
  }

  /// Removes quote `index`; the text typed before it joins the text after it.
  public func removeQuote(at index: Int) {
    guard quotes.indices.contains(index) else { return }
    apply(replyDraftRemoving(draft: ReplyDraft(quotes: quotes, text: text), index: UInt32(index)))
  }

  /// Replaces the text typed before quote `index`.
  public func editQuoteLead(at index: Int, text: String) {
    guard quotes.indices.contains(index), quotes[index].before != text else { return }
    quotes[index].before = text
  }

  var fieldDraft: SavedDraft {
    SavedDraft(
      text: text, quotes: quotes.map { SavedDraft.Quote(before: $0.before, text: $0.text) },
      mentions: mentions)
  }

  var savedDraft: SavedDraft {
    (unsentOffers + [inFlight].compactMap(\.self)).reduce(fieldDraft) { $0.appending($1.draft) }
  }

  func restore(_ draft: SavedDraft) {
    isRestoring = true
    quotes = draft.replyQuotes
    text = draft.text
    mentionHistory.reset()
    mentions = draft.mentions
    isRestoring = false
    draftDidChange()
  }

  func clearDraft() {
    quotes = []
    text = ""
    mentionHistory.reset()
    mentions = []
  }

  private func apply(_ draft: ReplyDraft) {
    quotes = draft.quotes
    text = draft.text
  }

  // MARK: - Edit Sent

  /// Whether the composer holds something a loaded message would replace.
  public var hasDraft: Bool {
    !draftMessage.trimmed.isEmpty || !mentions.isEmpty || (!isSending && !attachments.items.isEmpty)
  }

  /// Puts `text`, a sent message as the transcript shows it, in the composer.
  public func editSentMessage(_ text: String) {
    guard !text.trimmed.isEmpty else { return }
    if hasDraft { pendingEdit = text } else { loadSentMessage(text) }
  }

  /// Replaces the draft, attachments included, with the waiting sent message.
  public func replaceDraftWithEdit() {
    guard let text = pendingEdit else { return }
    pendingEdit = nil
    loadSentMessage(text)
  }

  /// Keeps the draft; the waiting sent message is dropped.
  public func keepDraftOverEdit() { pendingEdit = nil }

  private func loadSentMessage(_ sent: String) {
    let recalled = recallSentMessage(text: sent)
    if !isSending { for item in attachments.items { removeAttachment(item.id) } }
    commandNotice = nil
    restore(SavedDraft(text: recalled.text, mentions: recalled.mentions))
    editLoads += 1
  }

  // MARK: - Tasks

  /// Sends `message` as the user's next message, leaving the draft alone.
  @discardableResult
  public func sendTaskMessage(_ message: String) async -> Bool {
    let row = transcript?.showSending(message)
    guard
      let sent = await recordingAsyncError({
        try await core.sendQueuedMessage(
          sessionId: sessionID, text: message, hold: nil, harness: configuration?.harness,
          paths: [])
      })
    else {
      transcript?.messageNotSent(row)
      return false
    }
    transcript?.messageAccepted(row, sent)
    return true
  }

  /// Sends a workflow's request as the web's dialogs do, leaving the draft alone.
  @discardableResult
  public func sendWorkflowMessage(_ message: String) async -> Bool {
    guard let configuration else { return await sendTaskMessage(message) }
    let action = OmnigentCoreFFI.slashAction(
      text: message, hasAttachments: false, configuration: configuration, skills: skills,
      options: commandOptions)
    guard case .runSkill(let name, let arguments) = action else {
      return await sendTaskMessage(message)
    }
    return await recordingAsyncError {
      _ = try await core.runSkill(
        sessionId: sessionID, text: message, name: name, arguments: arguments)
    } != nil
  }

  // MARK: - Review Comments

  /// Attaches a comment, once.
  public func attachReviewComment(_ comment: LocalReviewComment) {
    guard !reviewComments.contains(where: { $0.id == comment.id }) else { return }
    reviewComments.append(comment)
  }

  /// Takes a comment off the draft.
  public func detachReviewComment(_ id: String) { reviewComments.removeAll { $0.id == id } }

  func withReviewComments(_ message: String) -> String {
    guard !reviewComments.isEmpty else { return message }
    let authored = !text.trimmed.isEmpty || quotes.contains { !$0.before.trimmed.isEmpty }
    let context = formatLocalReviewComments(
      comments: reviewComments, includeInstruction: !authored)
    return message.trimmed.isEmpty ? context : "\(message)\n\n\(context)"
  }

  // MARK: - Quick Answer

  /// What tells one answer from the next.
  public static func quickAnswerKey(question: String, answer: String) -> String {
    "\(question)\u{0}\(answer)"
  }

  /// Closes the answer `key` names and tells the terminal.
  public func dismissQuickAnswer(_ key: String) {
    dismissedQuickAnswer = key
    let core = core
    let sessionID = sessionID
    Task { try? await core.dismissQuickAnswer(sessionId: sessionID) }
  }
}

// MARK: - DraftMentionHistory

@MainActor
protocol DraftMentionEditing: AnyObject {
  var mentions: [String] { get set }
  var mentionCandidates: [String] { get set }
  var mentionProblem: String? { get set }
  var mentionQuery: String? { get set }
  var mentionTask: Task<Void, Never>? { get set }
}

extension DraftMentionEditing {
  func addUniqueMention(_ path: String) {
    guard !path.isEmpty, !mentions.contains(path) else { return }
    mentions.append(path)
  }

  func updateMentionSearch(
    query: String?, errorPrefix: String,
    search: @escaping @MainActor (String) async throws -> [String]
  ) {
    guard query != mentionQuery else { return }
    mentionQuery = query
    mentionTask?.cancel()
    guard let query else {
      if !mentionCandidates.isEmpty { mentionCandidates = [] }
      if mentionProblem != nil { mentionProblem = nil }
      return
    }
    mentionTask = Task { [weak self] in
      guard await sleepIfNotCancelled(for: .milliseconds(150)), let self else { return }
      do {
        let paths = try await search(query)
        guard mentionQuery == query else { return }
        if mentionCandidates != paths { mentionCandidates = paths }
        if mentionProblem != nil { mentionProblem = nil }
      } catch {
        guard mentionQuery == query else { return }
        mentionCandidates = []
        mentionProblem = "\(errorPrefix): \(coreError(error).message)"
      }
    }
  }
}

@MainActor
final class DraftMentionHistory {
  private let managers = NSHashTable<UndoManager>.weakObjects()

  func remove(_ path: String, from draft: any DraftMentionEditing, using manager: UndoManager?) {
    guard let index = draft.mentions.firstIndex(of: path) else { return }
    change(present: false, using: manager) { [weak draft] present in
      guard let draft, draft.mentions.contains(path) != present else { return false }
      if present {
        draft.mentions.insert(path, at: min(index, draft.mentions.count))
      } else {
        draft.mentions.removeAll { $0 == path }
      }
      return true
    }
  }

  private func change(
    present: Bool, using manager: UndoManager?, edit: @escaping @MainActor (Bool) -> Bool
  ) {
    guard edit(present), let manager else { return }
    managers.add(manager)
    manager.registerUndo(withTarget: self) { [weak manager] history in
      history.change(present: !present, using: manager, edit: edit)
    }
    manager.setActionName("Remove Mention")
  }

  func reset() {
    for manager in managers.allObjects { manager.removeAllActions(withTarget: self) }
    managers.removeAllObjects()
  }
}

extension ComposerStore: DraftMentionEditing {}
extension LaunchCompletionsStore: DraftMentionEditing {}
