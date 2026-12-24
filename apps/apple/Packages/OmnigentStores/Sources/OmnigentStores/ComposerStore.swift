public import Foundation
public import Observation
public import OmnigentCoreFFI
import OmnigentWorkspaceUI

/// The composer of one conversation: draft text, quotes, attachments, and sending through the
/// core's submission ledger. A sent draft leaves the field at once and comes back if it is not
/// accepted. An uncertain send blocks the next one until the user reviews it.
@Observable
public final class ComposerStore {
  @ObservationIgnored let mentionHistory = DraftMentionHistory()

  /// The draft text after the last quote. Changes are recorded in the core, so a late send
  /// result keeps newer text.
  public var text = "" {
    didSet {
      guard text != oldValue else { return }
      mentionTextChanged()
      draftDidChange()
    }
  }
  /// Transcript text the draft quotes (Reply), each after the text typed before it; sent as
  /// Markdown block quotes ahead of ``text``.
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
  /// A closed tab releases its composer when the active send has a definite outcome.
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
  /// Why the skill list is missing or incomplete (a failed read, or sources the host could not
  /// read); `nil` when complete.
  public internal(set) var skillsProblem: String?
  /// The output of the last local command (`/help`, a usage line), until dismissed.
  public internal(set) var commandNotice: String?
  /// What the server offers for `/` commands, once ``loadSkills()`` read it.
  public internal(set) var slashOptions = SlashOptions(serverClears: false) {
    didSet { if slashOptions != oldValue { refreshRules() } }
  }
  /// Bumped by `/permissions`: the composer opens its approval-mode picker.
  public internal(set) var approvalPickerRequests = 0
  /// The session has a Goal control, so `/goal` opens the Goal sheet. The screen sets it from
  /// the session's harness and agent (the core's `goalControl`).
  public var offersGoal = false {
    didSet { if offersGoal != oldValue { refreshRules() } }
  }
  /// The `/rewind` picker, while it is open.
  public internal(set) var rewindPicker: RewindPicker?
  /// A sent message waiting to replace the draft (Edit and resend), until the user confirms or
  /// keeps the draft.
  public internal(set) var pendingEdit: String?
  /// Bumped each time a sent message is loaded to edit, so the composer takes focus.
  public internal(set) var editLoads = 0
  /// The core's verdicts on the configuration, computed when it changes rather than on every
  /// read, so views that redraw while a reply streams make no core calls.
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
  /// Finds workspace paths for an `@` query; `nil` turns mentions off. A draft restored before
  /// it was set lists its mention once it is.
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
  /// Messages that did not go out and could not return to the field, as the user had typed
  /// since; oldest first. ``restoreUnsent()`` puts them back and ``discardUnsent()`` drops them.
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
  /// ``restore(_:)`` is setting the fields one by one; it records the draft once at the end.
  @ObservationIgnored private var isRestoring = false
  /// The draft had something to send, at the last change.
  @ObservationIgnored private var hadDraft = false
  /// The message that left the field when Send was pressed, until the server answers.
  @ObservationIgnored var inFlight: UnsentSend?
  /// Queued messages that were sent while another was in flight: they go once it is accepted.
  @ObservationIgnored var followUps: Set<Int> = []
  /// Told when the draft becomes empty or not (the sidebar's draft marker).
  @ObservationIgnored var draftChanged: ((Bool) -> Void)?
  /// Told the new draft, to keep it across launches.
  @ObservationIgnored var draftStored: ((SavedDraft) -> Void)?
  /// What `/context`, `/mcp` and held sends read from the conversation.
  @ObservationIgnored var conversationFacts: (@MainActor () -> ConversationFacts?)?
  /// Called as a message that asks the session's agent to fork a side chat goes out, typed or
  /// from the queue, so the window opens the fork when the session reports it. Returns what
  /// withdraws that wait when the server does not take the message.
  @ObservationIgnored public var awaitSideChatFork: (@MainActor () -> (@MainActor () -> Void)?)?
  /// The approval mode the harness last reported on the stream.
  @ObservationIgnored var reportedApprovalMode: String?
  @ObservationIgnored var lastApprovalSectionMode: String?
  /// Changes when an external harness switch invalidates the loaded picker and its actions.
  public internal(set) var configurationRevision = 0
  @ObservationIgnored var terminalSettings: SessionSettings?
  @ObservationIgnored var supersededTerminal: SessionRuntimeIdentity?
  /// Returns once the events the core sent before its answer are applied: a refused send's
  /// working state is withdrawn by then.
  @ObservationIgnored var eventsBeforeAnswer: @MainActor () async -> Void = {}
  /// The conversation that shows a message as soon as it is sent. It owns this composer.
  @ObservationIgnored weak var transcript: ConversationStore?
  /// Retries messages held for the host while it already reads online.
  @ObservationIgnored var hostRecheck: Task<Void, Never>?
  /// How long a held message waits while the host already reads online before it is tried again:
  /// a short outage can come and go between header updates.
  @ObservationIgnored var hostRecheckDelay: Duration = .seconds(60)

  init(sessionID: String, core: ClientCore) {
    self.sessionID = sessionID
    self.core = core
    mcp = McpPanelStore(sessionID: sessionID, core: core)
  }

  /// Whether a send could start now.
  public var canSend: Bool {
    !isSending && !isBlocked
      && (!draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !attachments.items.isEmpty || !mentions.isEmpty || !reviewComments.isEmpty)
  }

  /// Records a changed draft: the sidebar's marker, the saved copy and the core's text.
  private func draftDidChange() {
    guard !isRestoring else { return }
    draftRevision &+= 1
    let message = draftMessage
    let hasDraft = !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if hasDraft != hadDraft {
      hadDraft = hasDraft
      draftChanged?(hasDraft)
    }
    draftStored?(savedDraft)
    guard !applyingCoreText else { return }
    do {
      try core.updateComposer(sessionId: sessionID, text: message)
    } catch {
      lastError = coreError(error)
    }
  }

  /// Reads the skills the session's host offers, for the `/` menu. A failure leaves the
  /// built-in commands and says why in ``skillsProblem``.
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
  /// - Parameters:
  ///   - filename: The file name.
  ///   - mediaType: The declared media type, if any.
  ///   - data: The bytes.
  ///   - reportsFailure: Show a refusal in the composer.
  /// - Returns: The new attachment id when accepted.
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
  /// - Parameter id: The attachment id.
  public func upload(_ id: UInt64) async {
    do {
      try await transfer(id, firstMessage: false)
      lastError = nil
    } catch {
      if !(error is CancellationError) { lastError = coreError(error) }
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
  /// - Parameter id: The attachment id.
  public func removeAttachment(_ id: UInt64) {
    if let request = activeUploads[id] {
      request.cancel()
      return
    }
    do {
      try core.removeAttachment(sessionId: sessionID, itemId: id)
    } catch {
      lastError = coreError(error)
    }
    refreshAttachments()
  }

  func streamReady() {
    settleConfirmedSend()
    do {
      setText(fromCore: try core.composerText(sessionId: sessionID))
    } catch {
      lastError = coreError(error)
    }
    refreshAttachments()
    refreshBlocked()
  }

  /// Shows the core's composer text; quotes stay while it is the draft's own message.
  func setText(fromCore value: String) {
    guard value != draftMessage else { return }
    applyingCoreText = true
    quotes = []
    text = value
    applyingCoreText = false
  }

  func refreshAttachments() {
    do {
      attachments = try core.attachmentDraft(sessionId: sessionID)
    } catch {
      lastError = coreError(error)
    }
  }

  func refreshBlocked() {
    do {
      isBlocked = try core.isSendBlocked(sessionId: sessionID)
    } catch {
      lastError = coreError(error)
    }
  }
}

/// What the caller still has to do after ``ComposerStore/send()``.
public enum ComposerSendOutcome: Sendable, Equatable {
  /// Nothing: the store sent, applied or showed it.
  case handled
  /// `/new`: open a blank session in the same project.
  case newSession
  /// `/side`: fork a side chat and open it with `question` as its draft.
  case sideChat(question: String)
  /// `/goal`: open the Goal sheet.
  case goal
  /// `/rewind`: show ``ComposerStore/rewindPicker``.
  case rewind
  /// The work continues in another session, which the view opens (a claude-sdk `/clear`).
  case openSession(String)
}

extension ComposerStore {
  /// Stages a large paste and starts its upload. A refusal keeps the ordinary text paste active.
  public func stagePastedText(filename: String, data: Data) -> Bool {
    stagePastedFile(filename: filename, mediaType: "text/plain", data: data, isTextPaste: true)
      != nil
  }

  /// Returns the staged ID immediately so the editor can bind a reference before the upload finishes.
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
}

// MARK: - Commands

/// What the composer reads from its conversation for `/context` and held sends.
struct ConversationFacts: Equatable {
  /// Tokens in context, once a turn reported them.
  var tokensUsed: UInt64?
  /// The model's context window, when known.
  var contextWindow: UInt64?
  /// Transcript items.
  var items: Int
  /// A turn is running.
  var isRunning: Bool
  /// The session's host reads connected.
  var hostOnline: Bool
  /// The viewer's permission level on the session; `nil` when unknown.
  var permissionLevel: Int64?
}

/// Sending: a message, or the slash command the core recognizes in the draft.
extension ComposerStore {
  /// Sends the draft and the uploaded attachments. A slash command does what the core says: a
  /// skill runs on the server, `/compact` and `/clear` use their controls, `/model` and
  /// `/effort` change the configuration, `/context` and `/help` show text, `/mcp` keeps its
  /// panel open,
  /// `/permissions` opens the approval-mode picker, `/rewind` opens ``rewindPicker``,
  /// `/goal <objective>` goes out as a message, and `/new`, `/side`, a bare `/goal` and the
  /// session a claude-sdk `/clear` continues in are left to the caller.
  /// - Returns: What the caller still has to do.
  @discardableResult
  public func send() async -> ComposerSendOutcome {
    // A refused shell command stays in the draft; the composer's hint says why.
    let level = conversationFacts?()?.permissionLevel
    if shellInput(text: text, permissionLevel: level)?.refusal != nil {
      return .handled
    }
    switch slashAction() {
    case nil, .sendText:
      await deliverMessage()
    case .sendGoal(let message):
      // The objective goes out in its canonical `/goal …` form.
      text = message
      await deliverMessage()
    case .runSkill(let name, let arguments):
      await deliverCommand { core, session, text in
        try await core.runSkill(sessionId: session, text: text, name: name, arguments: arguments)
      }
    case .compact:
      await deliverCommand { core, session, text in
        try await core.compact(sessionId: session, text: text)
      }
    case .setModel(let model):
      text = ""
      await selectModel(model)
    case .setEffort(let effort):
      text = ""
      await selectEffort(effort)
    case .clear:
      if let successor = await clearContext() { return .openSession(successor) }
    case .some(let action):
      return runLocally(action)
    }
    return .handled
  }

  /// `text` as a shell command (a leading `!` in Claude Code and Codex native sessions), with
  /// why sending it with this draft's mentions, quotes and comments is refused; `nil` for any
  /// other text.
  /// - Parameters:
  ///   - text: The draft's text; the field's own while typing.
  ///   - permissionLevel: The viewer's level on the session; `nil` when unknown.
  /// - Returns: The shell command's state, or `nil`.
  public func shellInput(text: String, permissionLevel: Int64?) -> ShellInput? {
    composerShellInput(
      text: text, harness: configuration?.harness, permissionLevel: permissionLevel,
      mentions: !mentions.isEmpty, quotes: !quotes.isEmpty,
      reviewComments: !reviewComments.isEmpty)
  }

  /// Hides ``commandNotice``.
  public func dismissCommandNotice() {
    if commandNotice == nil { unconfirmedQueueStart = nil }
    commandNotice = nil
  }

  /// Puts `text` in another session's composer, for example a new side chat's question; that
  /// session's composer shows it when it opens.
  /// - Parameters:
  ///   - text: The draft.
  ///   - sessionID: The session.
  public func seedDraft(_ text: String, forSession sessionID: String) {
    do {
      try core.updateComposer(sessionId: sessionID, text: text)
    } catch {
      lastError = coreError(error)
    }
  }

  /// The host is back: messages held for it queue again and the queue drains.
  public func releaseHeldMessages() async {
    hostRecheck?.cancel()
    hostRecheck = nil
    guard queue.isHoldingForHost else { return }
    queue.releaseHeld()
    await drainQueue(isRunning: conversationFacts?()?.isRunning ?? false)
  }

  /// Runs a command that sends nothing, or leaves it to the caller.
  private func runLocally(_ action: SlashAction) -> ComposerSendOutcome {
    switch action {
    case .newSession:
      text = ""
      return .newSession
    case .sideChat(let question):
      return .sideChat(question: question)
    case .context:
      commandNotice = contextReport()
    case .mcp:
      // The draft stays, so its panel (``mcp``) stays open, as on the web.
      commandNotice = nil
    case .permissions:
      openApprovalPicker()
    case .show(let output):
      commandNotice = output
    case .goal:
      text = ""
      commandNotice = nil
      return .goal
    case .rewind:
      text = ""
      commandNotice = nil
      // The picker reads the prompts once it shows (``RewindPicker/load()``).
      rewindPicker = RewindPicker(sessionID: sessionID, core: core)
      return .rewind
    case .sendText, .sendGoal, .runSkill, .compact, .setModel, .setEffort, .clear:
      break
    }
    return .handled
  }

  /// What sending the draft would do, when it is a command this session knows.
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

  /// The server's command options with this session's own: its Goal control.
  var commandOptions: SlashOptions {
    var options = slashOptions
    options.goal = offersGoal
    return options
  }

  /// Reads which server-backed commands to offer. A failure keeps them hidden and says why in
  /// ``skillsProblem`` (unless skills already failed).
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

  /// The session's header says its host came online.
  func hostCameOnline() {
    guard queue.isHoldingForHost else { return }
    Task { await releaseHeldMessages() }
  }

  /// Retries held messages after ``hostRecheckDelay`` when the host already reads online;
  /// otherwise the header's next online report releases them.
  func scheduleHostRecheck() {
    guard conversationFacts?()?.hostOnline ?? false, hostRecheck == nil else { return }
    let delay = hostRecheckDelay
    hostRecheck = Task { [weak self] in
      do {
        try await Task.sleep(for: delay)
      } catch {
        // Released or replaced meanwhile.
        return
      }
      self?.hostRecheck = nil
      await self?.releaseHeldMessages()
    }
  }

  /// Runs `/clear`; returns the session a claude-sdk clear continues in.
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

  /// The core offers this command only to a session whose menu has modes to switch to.
  private func openApprovalPicker() {
    text = ""
    commandNotice = nil
    approvalPickerRequests += 1
  }
}

// MARK: - Mentions

extension ComposerStore {
  /// The query of the `@` mention being typed at the end of `draft`: an `@` at the start or
  /// after whitespace, with no whitespace after it. `nil` when none is being typed.
  /// - Parameter draft: The composer text.
  /// - Returns: The text after the `@`, possibly empty.
  public static func mentionQuery(in draft: String) -> String? {
    guard let sign = WorkspacePaths.mentionStart(in: draft) else { return nil }
    return String(draft[draft.index(after: sign)...])
  }

  /// Tags `path` (a workspace file, or a folder ending in `/`) to go with the next message.
  /// - Parameter path: The workspace-relative path.
  public func addMention(_ path: String) {
    guard !path.isEmpty, !mentions.contains(path) else { return }
    mentions.append(path)
  }

  /// Untags `path`.
  /// - Parameters:
  ///   - path: The path to untag.
  ///   - undoManager: The editing window's Undo manager, when removed by the user.
  public func removeMention(_ path: String, undoManager: UndoManager? = nil) {
    mentionHistory.remove(path, from: self, using: undoManager)
  }

  /// Searches the workspace when the typed mention changes, after a short pause, and clears
  /// the results when no mention is being typed.
  private func mentionTextChanged() {
    guard let search = searchMentions else { return }
    let query = Self.mentionQuery(in: text)
    guard query != mentionQuery else { return }
    mentionQuery = query
    mentionTask?.cancel()
    guard let query else {
      if !mentionCandidates.isEmpty { mentionCandidates = [] }
      if mentionProblem != nil { mentionProblem = nil }
      return
    }
    mentionTask = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(150))
      } catch {
        // Superseded by a newer query, which searches for itself.
        return
      }
      await self?.runMentionSearch(query, search: search)
    }
  }

  /// The `@` menu's rows for `query`, as on the web: the browsed folder's entries whose name
  /// contains the typed filter, folders first and then by name, followed by deeper `matches`
  /// under the folder; no repeats, at most `limit`. Folders end in `/`.
  /// - Parameters:
  ///   - query: The text after the `@`: `src/ma` browses `src` for `ma`.
  ///   - listing: The browsed folder's entries.
  ///   - matches: Search results across the workspace, for a non-empty filter.
  ///   - limit: The most rows.
  /// - Returns: Workspace-relative paths.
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

  private func runMentionSearch(
    _ query: String, search: @MainActor (String) async throws -> [String]
  ) async {
    do {
      let paths = try await search(query)
      guard mentionQuery == query else { return }
      if mentionCandidates != paths { mentionCandidates = paths }
      if mentionProblem != nil { mentionProblem = nil }
    } catch {
      guard mentionQuery == query else { return }
      mentionCandidates = []
      mentionProblem = "Workspace search failed: \(coreError(error).message)"
    }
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
  /// - Parameters:
  ///   - path: Workspace-relative path.
  ///   - name: The last path component; derived from `path` when `nil`.
  ///   - isDirectory: A folder.
  public init(path: String, name: String? = nil, isDirectory: Bool) {
    let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
    self.path = trimmed
    self.name = name ?? trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    self.isDirectory = isDirectory
  }

  /// The menu row: the path, with `/` after a folder.
  var row: String { isDirectory ? path + "/" : path }
}

extension ComposerStore {
  // MARK: - Quotes

  // Reply quotes, as the web's composer keeps them: each quoted selection is a block with the
  // text typed before it, and the draft sends them as Markdown block quotes (the core's
  // `ReplyDraft`).
  /// What sending the draft sends: the quotes, a blank line apart, then ``text``.
  public var draftMessage: String {
    quotes.isEmpty ? text : replyDraftMessage(draft: ReplyDraft(quotes: quotes, text: text))
  }

  /// Quotes `selection` after the draft; the text typed so far moves before the quote and the
  /// reply starts empty. A blank selection changes nothing.
  /// - Parameter selection: The transcript text.
  public func quote(_ selection: String) {
    apply(replyDraftQuoting(draft: ReplyDraft(quotes: quotes, text: text), selection: selection))
  }

  /// Removes quote `index`; the text typed before it joins the text after it.
  /// - Parameter index: The quote.
  public func removeQuote(at index: Int) {
    guard quotes.indices.contains(index) else { return }
    apply(replyDraftRemoving(draft: ReplyDraft(quotes: quotes, text: text), index: UInt32(index)))
  }

  /// Replaces the text typed before quote `index`.
  /// - Parameters:
  ///   - index: The quote.
  ///   - text: The new text.
  public func editQuoteLead(at index: Int, text: String) {
    guard quotes.indices.contains(index), quotes[index].before != text else { return }
    quotes[index].before = text
  }

  /// What the field holds: text, quotes and `@` paths.
  var fieldDraft: SavedDraft {
    SavedDraft(
      text: text, quotes: quotes.map { SavedDraft.Quote(before: $0.before, text: $0.text) },
      mentions: mentions)
  }

  /// The draft to keep across launches: the field, then the messages that left it and were not
  /// accepted, so quitting while one is out loses nothing.
  var savedDraft: SavedDraft {
    (unsentOffers + [inFlight].compactMap(\.self)).reduce(fieldDraft) { $0.appending($1.draft) }
  }

  /// Puts a kept draft back, recording it once (the core's text, the sidebar marker, the file).
  /// - Parameter draft: The draft.
  func restore(_ draft: SavedDraft) {
    isRestoring = true
    quotes = draft.replyQuotes
    text = draft.text
    mentionHistory.reset()
    mentions = draft.mentions
    isRestoring = false
    draftDidChange()
  }

  /// Empties the draft: text, quotes and `@` paths.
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

  // Edit and resend (the web's `useEditSentMessage`): a sent message's text and `@` paths go
  // back into the composer to revise and send as a new message. The transcript is unchanged, the
  // original keeps its attachments, and a draft in progress is replaced only once the user agrees.
  /// Whether the composer holds something a loaded message would replace: text, quotes, `@`
  /// paths or staged files.
  public var hasDraft: Bool {
    !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !mentions.isEmpty
      || (!isSending && !attachments.items.isEmpty)
  }

  /// Puts `text`, a sent message as the transcript shows it, in the composer. With a draft
  /// there, it waits in ``pendingEdit`` for ``replaceDraftWithEdit()`` or
  /// ``keepDraftOverEdit()``.
  /// - Parameter text: The sent message, with its `@` marker lines.
  public func editSentMessage(_ text: String) {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    if hasDraft {
      pendingEdit = text
    } else {
      loadSentMessage(text)
    }
  }

  /// Replaces the draft, attachments included, with the waiting sent message.
  public func replaceDraftWithEdit() {
    guard let text = pendingEdit else { return }
    pendingEdit = nil
    loadSentMessage(text)
  }

  /// Keeps the draft; the waiting sent message is dropped.
  public func keepDraftOverEdit() {
    pendingEdit = nil
  }

  private func loadSentMessage(_ sent: String) {
    let recalled = recallSentMessage(text: sent)
    // Files staged for the draft go; one already sending belongs to that message.
    if !isSending {
      for item in attachments.items { removeAttachment(item.id) }
    }
    commandNotice = nil
    isRestoring = true
    quotes = []
    mentionHistory.reset()
    mentions = recalled.mentions
    text = recalled.text
    isRestoring = false
    draftDidChange()
    editLoads += 1
  }

  // MARK: - Tasks

  // What the Tasks tab sends: a task's Run, Continue or Retry, and the plan's controls.
  /// Sends `message` as the user's next message, leaving the draft alone, as the web's Tasks
  /// tab does (`sendWorkflowMessage`). A message the server refuses shows in ``lastError``.
  /// - Parameter message: The message.
  /// - Returns: Whether the server took it.
  @discardableResult
  public func sendTaskMessage(_ message: String) async -> Bool {
    let row = transcript?.showSending(message)
    do {
      let sent = try await core.sendQueuedMessage(
        sessionId: sessionID, text: message, hold: nil, harness: configuration?.harness, paths: [])
      transcript?.messageAccepted(row, sent)
      return true
    } catch {
      transcript?.messageNotSent(row)
      lastError = coreError(error)
      return false
    }
  }

  /// Sends a workflow's request ("/workflow …", "/save-workflow …") as the web's dialogs do,
  /// leaving the draft alone: a skill the server runs goes as one, anything else as a message.
  /// - Returns: Whether the session took it; a failure is in ``lastError``.
  @discardableResult
  public func sendWorkflowMessage(_ message: String) async -> Bool {
    guard let configuration else { return await sendTaskMessage(message) }
    let action = OmnigentCoreFFI.slashAction(
      text: message, hasAttachments: false, configuration: configuration, skills: skills,
      options: commandOptions)
    guard case .runSkill(let name, let arguments) = action else {
      return await sendTaskMessage(message)
    }
    do {
      _ = try await core.runSkill(
        sessionId: sessionID, text: message, name: name, arguments: arguments)
      return true
    } catch {
      lastError = coreError(error)
      return false
    }
  }

  // MARK: - Review Comments

  // Local review comments attached to the draft, as the web's composer chips: each goes after the
  // message's text as the snapshot the agent reads (`formatLocalReviewComments`).
  /// Attaches a comment, once.
  /// - Parameter comment: The comment.
  public func attachReviewComment(_ comment: LocalReviewComment) {
    guard !reviewComments.contains(where: { $0.id == comment.id }) else { return }
    reviewComments.append(comment)
  }

  /// Takes a comment off the draft.
  /// - Parameter id: The comment.
  public func detachReviewComment(_ id: String) {
    reviewComments.removeAll { $0.id == id }
  }

  /// `message` with the attached comments after it; the instruction leads only when the draft
  /// has no text of its own.
  func withReviewComments(_ message: String) -> String {
    guard !reviewComments.isEmpty else { return message }
    let blank = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    let authored = !blank(text) || quotes.contains { !blank($0.before) }
    let context = formatLocalReviewComments(
      comments: reviewComments, includeInstruction: !authored)
    return blank(message) ? context : "\(message)\n\n\(context)"
  }

  // MARK: - Quick Answer

  // The `/btw` answer over the composer: closed here, it stays closed until another arrives,
  // and the session's terminal is told to close its own.
  /// What tells one answer from the next.
  /// - Parameters:
  ///   - question: The question.
  ///   - answer: The answer.
  /// - Returns: The key.
  public static func quickAnswerKey(question: String, answer: String) -> String {
    "\(question)\u{0}\(answer)"
  }

  /// Closes the answer `key` names and tells the terminal; its overlay also closes on the next
  /// message, so a failed post changes nothing the user sees.
  /// - Parameter key: The answer's ``quickAnswerKey(question:answer:)``.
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
}

/// Registers chip edits in the window's ordinary Undo history and forgets them when a draft ends.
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
