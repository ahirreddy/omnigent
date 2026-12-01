public import Foundation
public import Observation
public import OmnigentCoreFFI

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
  @ObservationIgnored var isRestoring = false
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
  func draftDidChange() {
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
