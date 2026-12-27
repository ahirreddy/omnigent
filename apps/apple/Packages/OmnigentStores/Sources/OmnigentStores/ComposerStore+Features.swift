public import Foundation
public import OmnigentCoreFFI
import OmnigentServices

extension ComposerStore {
  enum NativeTiming { case queue, steer }
  private var steerTiming: NativeTiming? { supportsSteering ? .steer : nil }
  /// Whether the session is attached to a harness with a native queue.
  public var tracksNativeQueue: Bool {
    let names = [
      configuration?.wrapper, configuration?.harness, terminalSettings?.wrapper,
      terminalSettings?.harness,
    ]
    return names.contains("claude-native") || names.contains("codex-native")
  }
  /// A retry is useful while the harness still offers the action after an unacknowledged start.
  public var queueStartNotice: String? {
    unconfirmedQueueStart?.stillOffered == true
      ? "Still queued. You can try Submit now again." : nil
  }
  /// A failed or superseded read leaves the last confirmed queue on screen.
  public func refreshNativeQueue() async {
    guard tracksNativeQueue else { return }
    queueReadRevision &+= 1
    let rev = queueReadRevision
    do {
      let snapshot = try await core.harnessQueue(sessionId: sessionID)
      guard !Task.isCancelled, rev == queueReadRevision else { return }
      let filtered = filterRetiredNativeQueue(snapshot)
      set(\.nativeQueue, filtered)
      nativeQueueIsStale = false
      if let review = unconfirmedQueueStart {
        if filtered?.items.contains(where: { $0.action == review.action }) == true {
          if !review.stillOffered { unconfirmedQueueStart?.stillOffered = true }
        } else {
          unconfirmedQueueStart = nil
        }
      }
    } catch {
      if !Task.isCancelled, rev == queueReadRevision, !coreError(error).isConnectivityProblem {
        nativeQueueIsStale = true
      }
    }
  }
  func noteNewPendingMessage(_ text: String) {
    let trimmed = text.trimmed
    if !trimmed.isEmpty { recentlyRetiredQueueTexts.removeValue(forKey: trimmed) }
  }
  /// Drops echoed prompts from the cached queue immediately so stale snapshots never flash.
  func retireNativeQueueItems(ids: Set<String>, texts: Set<String>) {
    guard !ids.isEmpty || !texts.isEmpty else { return }
    queueReadRevision &+= 1
    retiredNativeQueueIDs.formUnion(ids)
    let expiry = Date().addingTimeInterval(2.5)
    for text in texts where !text.isEmpty { recentlyRetiredQueueTexts[text] = expiry }
    guard let current = nativeQueue else { return }
    let remaining = current.items.filter { item in
      if retiredNativeQueueIDs.contains(item.id) { return false }
      if texts.contains(item.text.trimmed) {
        retiredNativeQueueIDs.insert(item.id)
        return false
      }
      return true
    }
    if remaining.count != current.items.count {
      set(\.nativeQueue, HarnessQueue(scope: current.scope, items: remaining))
    }
  }
  private func filterRetiredNativeQueue(_ snapshot: HarnessQueue?) -> HarnessQueue? {
    let now = Date()
    recentlyRetiredQueueTexts = recentlyRetiredQueueTexts.filter { $0.value > now }
    guard let snapshot else {
      retiredNativeQueueIDs.removeAll()
      return nil
    }
    let rawIDs = Set(snapshot.items.map(\.id))
    retiredNativeQueueIDs.formIntersection(rawIDs)
    guard !retiredNativeQueueIDs.isEmpty || !recentlyRetiredQueueTexts.isEmpty else {
      return snapshot
    }
    let kept = snapshot.items.filter { item in
      if retiredNativeQueueIDs.contains(item.id) { return false }
      if recentlyRetiredQueueTexts[item.text.trimmed] != nil {
        retiredNativeQueueIDs.insert(item.id)
        return false
      }
      return true
    }
    return kept.count == snapshot.items.count
      ? snapshot : HarnessQueue(scope: snapshot.scope, items: kept)
  }
  /// Asks the harness to start the input identified by its current action token.
  public func startNativeQueue(_ action: String) async {
    guard !nativeQueueIsStale, startingQueueAction == nil,
      nativeQueue?.items.contains(where: { $0.action == action }) == true
    else { return }
    let harnessRev = submissionHarnessRevision
    (unconfirmedQueueStart, startingQueueAction) = (nil, action)
    defer { startingQueueAction = nil }
    do { try await core.startHarnessQueue(sessionId: sessionID, action: action) } catch {
      guard harnessRev == submissionHarnessRevision else { return }
      unconfirmedQueueStart = (action, false)
    }
    await refreshNativeQueue()
  }
  /// Queues the draft (text, quotes, uploaded files and `@` paths) to send after the running turn.
  public func queueDraft() { enqueueDraft() }
  /// Transfers a mid-turn draft using a confirmed native mode. Commands keep their normal routing.
  public func submitDraftToHarness(queueAfterTurn: Bool) -> Bool {
    guard
      !attachments.items.isEmpty
        || (slashAction() == nil
          && shellInput(text: text, permissionLevel: conversationFacts?()?.permissionLevel) == nil)
    else { return false }
    guard let modes = nativeSubmissionModes, queueAfterTurn ? modes.canQueue : modes.canSteer else {
      commandNotice = "This harness hasn't reported support for that submission mode."
      return true
    }
    guard !refusesDuringSend(), !isBlocked, !isStoppingSideChat else { return true }
    _ = beginMessage(nativeTiming: queueAfterTurn ? .queue : .steer)
    return true
  }
  @discardableResult private func tryQueue<Value>(_ body: () throws -> Value) -> Value? {
    do { return try body() } catch let err as MessageQueue.Refusal {
      lastError = .InvalidState(
        message: err == .empty
          ? "Type a message to queue."
          : err == .missing ? "That message is no longer queued." : "That message is being sent.")
      return nil
    } catch {
      lastError = coreError(error)
      return nil
    }
  }
  @discardableResult private func enqueueDraft() -> Int? {
    let message = draftMessage
    guard let extras = extrasToSend(),
      let queued = tryQueue({ try queue.enqueue(message, extras: extras) })
    else { return nil }
    clearDraft()
    lastError = nil
    return queued.id
  }
  /// Replaces a queued message's text.
  public func editQueued(_ id: Int, text: String) { tryQueue { try queue.edit(id, text: text) } }
  /// Removes a queued message and forgets its files.
  public func removeQueued(_ id: Int) {
    let holdID = queue.items.first { $0.id == id }?.extras.holdID
    if tryQueue({ try queue.remove(id) }) != nil { discardHeldFiles(holdID) }
  }
  /// Reorders queued messages.
  public func moveQueued(fromOffsets offsets: IndexSet, toOffset destination: Int) {
    queue.move(fromOffsets: offsets, toOffset: destination)
  }
  /// Sends a queued message now: into the running turn, or again after a failure.
  public func sendQueuedNow(_ id: Int) async {
    if await deliver(id, nativeTiming: steerTiming) { await sendFollowUps() }
  }
  /// Takes the newest queued message out of the queue to edit it in the field.
  public func takeLastQueued() -> String? {
    guard let last = queue.items.last, last.state != .sending, restoreHeldFiles(last.extras.holdID)
    else { return nil }
    queue.removeNewest()
    for path in last.extras.mentions { addMention(path) }
    return last.text
  }
  /// Sends every queued message now, oldest first, steering the running turn (⌘Return).
  public func sendAllQueuedNow() async {
    for item in queue.items where item.state == .queued {
      await deliver(item.id, nativeTiming: steerTiming)
      guard queue.items.allSatisfy({ $0.id != item.id }) else { return }
    }
  }
  private func sendFollowUps() async {
    while !isSending, !isBlocked,
      let next = queue.items.first(where: { followUps.contains($0.id) }), next.state == .queued
    { guard await deliver(next.id) else { return } }
  }
  /// A stop can deliver an idle event before it returns.
  public func stopSideChat(using stop: @MainActor () async -> Bool) async -> Bool {
    guard !isStoppingSideChat else { return false }
    isStoppingSideChat = true
    defer { isStoppingSideChat = false }
    guard await stop() else { return false }
    for item in queue.items where item.state != .sending { removeQueued(item.id) }
    for file in attachments.items { removeAttachment(file.id) }
    clearDraft()
    return true
  }
  /// Sends the oldest queued message when no turn runs and nothing else is sending.
  public func drainQueue(isRunning: Bool) async {
    guard let next = queue.next(isRunning: isRunning, isBlocked: isSending || isBlocked) else {
      return
    }
    if await deliver(next.id) { await sendFollowUps() }
  }
  private func restoreHeldFiles(_ holdID: UInt64?) -> Bool {
    guard let holdID else { return true }
    guard
      recordingError({ try core.restoreHeldAttachments(sessionId: sessionID, hold: holdID) }) != nil
    else { return false }
    refreshAttachments()
    return true
  }
  private func discardHeldFiles(_ holdID: UInt64?) {
    if let holdID {
      recordingError { try core.discardHeldAttachments(sessionId: sessionID, hold: holdID) }
    }
  }
  @discardableResult private func deliver(_ id: Int, nativeTiming: NativeTiming? = nil) async
    -> Bool
  {
    guard !isStoppingSideChat else { return false }
    guard !isSending, !isBlocked else {
      lastError = .InvalidState(message: "Wait for the current send to finish.")
      return false
    }
    guard let message = tryQueue({ try queue.begin(id) }) else { return false }
    (isSending, lastError) = (true, nil)
    defer {
      isSending = false
      refreshBlocked()
      sendFinished?()
    }
    let pendingRow = showSending(message.text, extras: message.extras)
    let withdrawFork = awaitsFork(message.text, extras: message.extras)
    do {
      let sent = try await postMessage(
        message.text, extras: message.extras, harness: configuration?.harness, timing: nativeTiming)
      transcript?.messageAccepted(pendingRow, sent, queued: nativeTiming == .queue)
      setText(fromCore: sent.draft)
      queue.finish(id, failure: nil)
      followUps.remove(id)
      return true
    } catch {
      await eventsBeforeAnswer()
      withdrawFork?()
      transcript?.messageNotSent(pendingRow)
      let failure = coreError(error)
      if nativeTiming == nil && failure.isHostOffline {
        queue.waitForHost(id)
        holdForOfflineHost(failure)
        return false
      }
      queue.finish(id, failure: Self.failureNote(failure))
      lastError = failure
      guard failure.isDeliveryUncertain else { return false }
      onSendConfirmed = { [weak self] in
        guard let self, queue.items.first(where: { $0.id == message.id })?.text == message.text
        else { return }
        queue.finish(message.id, failure: nil)
        followUps.remove(message.id)
      }
      return settleConfirmedSend()
    }
  }
  private func holdForOfflineHost(_ failure: CoreError) {
    commandNotice = failure.message
    scheduleHostRecheck()
  }
  private func postMessage(
    _ text: String, extras: MessageQueue.Extras, harness: String?, timing: NativeTiming?
  ) async throws -> MessageSent {
    if let timing {
      try await core.submitNativeMessage(
        sessionId: sessionID, text: text, hold: extras.holdID, harness: harness,
        paths: extras.mentions, queueAfterTurn: timing == .queue)
    } else {
      try await core.sendQueuedMessage(
        sessionId: sessionID, text: text, hold: extras.holdID, harness: harness,
        paths: extras.mentions)
    }
  }
  private static func failureNote(_ failure: CoreError) -> String {
    failure.isDeliveryUncertain
      ? "It may have been sent. Check the conversation before retrying." : failure.message
  }
  func deliverMessage() async {
    guard !isSending else {
      if let queued = enqueueDraft() { followUps.insert(queued) }
      return
    }
    await beginMessage(nativeTiming: nil)?.value
  }
  private func beginMessage(nativeTiming: NativeTiming?) -> Task<Void, Never>? {
    let message = draftMessage
    let draft = fieldDraft
    guard let extras = extrasToSend() else { return nil }
    let unsent = UnsentSend(draft: draft, extras: extras)
    let pendingRow = showSending(message, extras: extras)
    let (withdrawFork, harness) = (awaitsFork(message, extras: extras), configuration?.harness)
    beginDelivery(unsent)
    return Task { [self] in
      defer { sendFinished?() }
      let failure = await finishDelivery { _, _ in
        let sent = try await postMessage(
          message, extras: extras, harness: harness, timing: nativeTiming)
        transcript?.messageAccepted(pendingRow, sent, queued: nativeTiming == .queue)
      }
      guard let failure else {
        if transcript?.isRunning == true || nativeTiming != nil { await refreshNativeQueue() }
        await sendFollowUps()
        return
      }
      withdrawFork?()
      transcript?.messageNotSent(pendingRow)
      guard nativeTiming == nil && failure.isHostOffline else {
        let restored = giveBack(unsent, failure: failure)
        if failure.isDeliveryUncertain {
          let rev = draftRevision
          onSendConfirmed = { [weak self] in
            guard let self else { return }
            if restored && draftRevision == rev { clearDraft() }
            unsentOffers.removeAll { $0.id == unsent.id }
          }
          settleConfirmedSend()
        }
        return
      }
      queue.hold(message, extras: extras)
      lastError = nil
      holdForOfflineHost(failure)
      draftStored?(savedDraft)
    }
  }
  private func extrasToSend() -> MessageQueue.Extras? {
    recordingError {
      let held = try core.holdAttachments(sessionId: sessionID)
      if held != nil { refreshAttachments() }
      return MessageQueue.Extras(
        holdID: held?.id,
        files: held?.items.map { MessageQueue.File(name: $0.filename, isImage: $0.isImage) } ?? [],
        mentions: mentions)
    }
  }
  func showSending(_ message: String, extras: MessageQueue.Extras) -> String? {
    forksSideChat(message, extras: extras)
      ? nil
      : transcript?.showSending(message, attachments: extras.files.map(PendingMessages.attachment))
  }
  func forksSideChat(_ message: String, extras: MessageQueue.Extras) -> Bool {
    extras.mentions.isEmpty
      && messageForksSideChat(harness: transcript?.header?.settings?.harness, text: message)
  }
  private func awaitsFork(_ message: String, extras: MessageQueue.Extras) -> (
    @MainActor () -> Void
  )? { forksSideChat(message, extras: extras) ? awaitSideChatFork?() : nil }
  func deliverCommand(_ post: (ClientCore, String, String) async throws -> MessageSent) async {
    guard !refusesDuringSend() else { return }
    defer { sendFinished?() }
    let (text, unsent) = (draftMessage, UnsentSend(draft: fieldDraft))
    transcript?.commandPosted()
    beginDelivery(unsent)
    if let failure = await finishDelivery({ _ = try await post($0, $1, text) }) {
      giveBack(unsent, failure: failure)
    } else {
      await sendFollowUps()
    }
  }
  func refusesDuringSend() -> Bool {
    guard isSending else { return false }
    lastError = .InvalidState(message: "Wait for the current send to finish.")
    return true
  }
  /// Puts the offered messages back in the field, oldest first, after what was typed since.
  public func restoreUnsent() {
    while let offer = unsentOffers.first {
      guard restoreHeldFiles(offer.extras.holdID) else { return }
      unsentOffers.removeFirst()
      restore(fieldDraft.appending(offer.draft))
    }
  }
  /// Drops the offered messages and their files.
  public func discardUnsent() {
    guard !unsentOffers.isEmpty else { return }
    let offers = unsentOffers
    unsentOffers = []
    for offer in offers { discardHeldFiles(offer.extras.holdID) }
    draftStored?(savedDraft)
  }
  private func beginDelivery(_ unsent: UnsentSend) {
    (lastError, commandNotice, inFlight, isSending) = (nil, nil, unsent, true)
    clearDraft()
  }
  private func finishDelivery(_ post: (ClientCore, String) async throws -> Void) async -> CoreError?
  {
    defer {
      isSending = false
      refreshBlocked()
    }
    do {
      try await post(core, sessionID)
      inFlight = nil
      draftStored?(savedDraft)
      return nil
    } catch {
      await eventsBeforeAnswer()
      (inFlight, lastError) = (nil, coreError(error))
      return lastError
    }
  }
  @discardableResult private func giveBack(_ unsent: UnsentSend, failure: CoreError) -> Bool {
    if fieldDraft.isEmpty, attachments.items.isEmpty, restoreHeldFiles(unsent.extras.holdID) {
      restore(unsent.draft)
      return true
    }
    var offer = unsent
    offer.failure = Self.failureNote(failure)
    unsentOffers.append(offer)
    draftStored?(savedDraft)
    return false
  }
  /// The user reviewed an uncertain send; sending is allowed again.
  public func acknowledgeUncertainSend() {
    recordingError {
      _ = try core.acknowledgeUncertainSend(sessionId: sessionID)
      (onSendConfirmed, lastError) = (nil, nil)
    }
    refreshBlocked()
  }
  @discardableResult func settleConfirmedSend() -> Bool {
    guard let settle = onSendConfirmed, core.confirmReceivedSend(sessionId: sessionID)
    else { return false }
    onSendConfirmed = nil
    settle()
    if lastError?.isDeliveryUncertain == true { lastError = nil }
    refreshAttachments()
    refreshBlocked()
    draftStored?(savedDraft)
    return true
  }
}
/// A message that left the composer when Send was pressed and that the server has not accepted.
public struct UnsentSend: Equatable, Sendable {
  let id = UUID()
  /// The text, quotes and `@` paths the field held.
  public let draft: SavedDraft
  let extras: MessageQueue.Extras
  /// Why it did not go out; `nil` while it is in flight.
  public internal(set) var failure: String?
  init(draft: SavedDraft, extras: MessageQueue.Extras = MessageQueue.Extras()) {
    (self.draft, self.extras) = (draft, extras)
  }
}
/// A file staged on the new-session form, uploaded to the session once it exists.
public struct PendingAttachment: Identifiable, Equatable, Sendable {
  /// Stable within the form.
  public let id: UUID
  /// File name.
  public let filename: String
  /// Declared media type.
  public let mediaType: String?
  /// The bytes.
  public let data: Data
  /// Creates a staged file.
  public init(filename: String, mediaType: String?, data: Data) {
    (id, self.filename, self.mediaType, self.data) = (UUID(), filename, mediaType, data)
  }
}
@MainActor final class AttachmentUploadRequest: AttachmentTransport {
  private let (http, changed): (any HttpTransport, @MainActor @Sendable () -> Void)
  private var task: Task<HttpResponse, any Error>?
  private(set) var cancelled = false
  init(http: any HttpTransport, changed: @escaping @MainActor @Sendable () -> Void) {
    (self.http, self.changed) = (http, changed)
  }
  nonisolated func sendUpload(request: HttpRequest, progress: AttachmentProgress)
    async throws(TransportError) -> HttpResponse
  { try await send(request, progress: progress) }
  private func send(_ request: HttpRequest, progress: AttachmentProgress)
    async throws(TransportError) -> HttpResponse
  {
    guard !cancelled else { throw .Cancelled }
    changed()
    let task = Task { [http, changed] in
      if let live = http as? URLSessionHttpTransport {
        return try await live.upload(request) { fraction in
          if progress.report(fraction: fraction) { Task { @MainActor in changed() } }
        }
      }
      return try await http.send(request: request)
    }
    self.task = task
    defer { self.task = nil }
    do { return try await task.value } catch { throw TransportErrorMapping.map(error) }
  }
  func cancel() {
    cancelled = true
    task?.cancel()
  }
}
/// A harness the session may switch to, and why it cannot when it cannot.
public struct HarnessOption: Hashable, Sendable, Identifiable {
  /// The built-in agent.
  public let choice: HarnessChoice
  /// Why it cannot be selected now, or `nil` (the core's rule).
  public let unavailableReason: String?
  /// The session runs on it now.
  public let isCurrent: Bool
  /// The agent id.
  public var id: String { choice.id }
}
struct ConfigurationRules {
  var effective: SessionConfiguration?
  var modelChoices: [ModelChoice] = []
  var effortsByModel: [String?: [String]] = [:]
  var harnessOptions: [HarnessOption] = []
  var supportsModelChoice = false
  var supportsEffortChoice = false
  var approvalModeMenu: ApprovalModeMenu?
  var executionUnavailableReason: String?
  var slashCommands: [SlashCommand] = []
  var offersSmartRouting = false
  init() {}
  init(
    configuration: SessionConfiguration?, catalog: ConfigurationCatalog?, skills: [Skill],
    options: SlashOptions
  ) {
    guard let configuration else { return }
    let effective =
      catalog.map { configurationWithCatalogModels(catalog: $0, current: configuration) }
      ?? configuration
    self.effective = effective
    modelChoices = effective.models.filter { $0.hidden != true }
    effortsByModel[nil] = configurationEfforts(configuration: effective, model: nil)
    for choice in modelChoices {
      effortsByModel[choice.value] = configurationEfforts(
        configuration: effective, model: choice.value)
    }
    if let catalog {
      harnessOptions = catalog.agents.map {
        HarnessOption(
          choice: $0,
          unavailableReason: harnessSwitchUnavailableReason(
            catalog: catalog, target: $0, current: configuration),
          isCurrent: $0.id == configuration.agentId)
      }
    }
    supportsModelChoice = configurationSupportsModels(configuration: configuration)
    supportsEffortChoice = configurationSupportsEffort(configuration: configuration)
    approvalModeMenu = OmnigentCoreFFI.approvalModeMenu(configuration: configuration)
    executionUnavailableReason = OmnigentCoreFFI.executionUnavailableReason(
      configuration: configuration)
    slashCommands = OmnigentCoreFFI.slashCommands(
      configuration: configuration, skills: skills, options: options)
    offersSmartRouting = OmnigentCoreFFI.offersSmartRouting(
      configuration: configuration, options: options)
  }
}
extension ComposerStore {
  /// The models to offer: the runner's, or the host's preview when the runner reported none.
  public var modelChoices: [ModelChoice] { rules.modelChoices }
  /// Efforts selectable with `model` (`nil`: the runner's default model).
  public func efforts(for model: String?) -> [String] {
    rules.effortsByModel[model] ?? rules.effective.map {
      configurationEfforts(configuration: $0, model: model)
    } ?? []
  }
  /// The harnesses the session may switch to, each with the core's availability verdict.
  public var harnessOptions: [HarnessOption] { rules.harnessOptions }
  /// Whether the harness has a runner-owned model picker.
  public var supportsModelChoice: Bool { rules.supportsModelChoice }
  /// The session's approval modes and the current one; `nil` when its harness has no live switch.
  public var approvalModeMenu: ApprovalModeMenu? { rules.approvalModeMenu }
  /// Whether a message sent mid-turn steers the running turn.
  public var supportsSteering: Bool { nativeSubmissionModes?.canSteer == true }
  /// Whether a busy session can take a queued follow-up.
  public var supportsBusyQueue: Bool { nativeSubmissionModes?.canQueue == true }
  /// Why nothing can run in this session now, or `nil` (the core's rule).
  public var executionUnavailableReason: String? { rules.executionUnavailableReason }
  /// Whether the wrapper forwards reasoning-effort changes.
  public var supportsEffortChoice: Bool { rules.supportsEffortChoice }
  /// The `/` menu: the built-ins this harness supports, then the session's skills.
  public var slashCommands: [SlashCommand] { rules.slashCommands }
  /// Whether the model picker offers Smart Routing for this session (the core's rule).
  public var offersSmartRouting: Bool { rules.offersSmartRouting }
  /// Smart Routing is on: the router picks the model and effort each turn.
  public var isSmartRoutingOn: Bool { configuration?.routingMode == "on" }
  var effectiveConfiguration: SessionConfiguration? { rules.effective }
  func refreshRules() {
    rules = ConfigurationRules(
      configuration: withTerminalReports(configuration), catalog: configurationCatalog,
      skills: skills, options: commandOptions)
  }
  /// Reads the session's configuration and what it may switch to.
  public func loadConfiguration() async {
    let rev = configurationRevision
    do {
      guard
        let summary = try await currentConfigurationRead(
          snapshotRead, revision: rev,
          load: { [core, sessionID] in try await core.configurationSnapshot(sessionId: sessionID) })
      else { return }
      if let read = summary.configuration {
        let scope = SessionRuntimeIdentity(read)
        guard supersededTerminal?.conflicts(with: scope) != false,
          terminalSettings.map({ scope.conflicts(with: .init($0)) }) != true
        else { return }
      }
      adopt(summary)
      async let submissionModes: Void = loadNativeSubmissionModes()
      guard
        let catalog = try await currentConfigurationRead(
          catalogRead, revision: rev,
          load: { [core, sessionID] in try await core.configurationCatalog(sessionId: sessionID) })
      else { return }
      configurationCatalog = catalog
      try await submissionModes
      if rev == configurationRevision { configurationError = nil }
    } catch {
      let err = coreError(error)
      if !Task.isCancelled, rev == configurationRevision,
        !(err.isConnectivityProblem && configuration != nil)
      {
        configurationError = err
      }
    }
  }
  func loadNativeSubmissionModes() async throws {
    let rev = submissionHarnessRevision
    let modes = try await submissionModesRead.value(revision: rev) { [core, sessionID] in
      try await core.nativeSubmissionModes(sessionId: sessionID)
    }
    if !Task.isCancelled, rev == submissionHarnessRevision { set(\.nativeSubmissionModes, modes) }
  }
  /// A visible, running conversation follows changes to its native queue and terminal readiness.
  public func watchRunningSubmissionModes() async {
    while !Task.isCancelled {
      try? await loadNativeSubmissionModes()
      await sleepUnlessCancelled(for: .seconds(5))
    }
  }
  /// Chooses `model` (`nil`: the harness default).
  public func selectModel(_ model: String?) async {
    await editConfiguration { configurationSelectModel(edit: $0, model: model) }
  }
  /// Chooses `effort` (`nil`: the harness default).
  public func selectEffort(_ effort: String?) async {
    await editConfiguration {
      var edit = $0
      (edit.effortSelected, edit.effort) = (true, effort)
      return edit
    }
  }
  private func editConfiguration(_ build: (ConfigurationEdit) -> ConfigurationEdit) async {
    if isSmartRoutingOn {
      await setSmartRouting(false)
      guard configurationError == nil else { return }
    }
    guard let baseline = effectiveConfiguration else {
      configurationError = .InvalidState(message: "Settings have not loaded yet.")
      return
    }
    let (edit, rev, settled) = (
      build(configurationEdit(baseline: baseline)), configurationRevision, configuration
    )
    show(model: edit.model, effort: edit.effort)
    await applyingConfiguration(revision: rev) {
      do {
        let summary = try await core.applyConfiguration(sessionId: sessionID, edit: edit)
        if rev == configurationRevision { adopt(summary) }
      } catch {
        if rev == configurationRevision {
          show(model: settled?.modelOverride, effort: settled?.effort)
        }
        throw error
      }
    }
  }
  private func applyingConfiguration(revision: Int? = nil, _ body: () async throws -> Void) async {
    isApplyingConfiguration = true
    defer { isApplyingConfiguration = false }
    do {
      try await body()
      if revision == nil || revision == configurationRevision { configurationError = nil }
    } catch {
      if revision == nil || revision == configurationRevision {
        configurationError = coreError(error)
      }
    }
  }
  /// Switches the session in place to the built-in agent `agentID`, keeping its history.
  public func switchHarness(to agentID: String) async {
    guard let baseline = configuration else {
      configurationError = .InvalidState(message: "Settings have not loaded yet.")
      return
    }
    await applyingConfiguration {
      let summary = try await core.switchHarness(
        sessionId: sessionID, targetId: agentID, baseline: baseline)
      if let next = summary.configuration,
        SessionRuntimeIdentity(baseline).conflicts(with: .init(next))
      {
        transcript?.tools.scopeGoal(to: .init(harness: next.harness, wrapper: next.wrapper))
        (supersededTerminal, terminalSettings) = (.init(baseline), nil)
        (lastApprovalSectionMode, reportedApprovalMode) = (nil, nil)
      }
      adopt(summary)
      configurationCatalog = try await core.configurationCatalog(sessionId: sessionID)
      try await loadNativeSubmissionModes()
    }
  }
  /// Switches the live approval mode to `value`, also while a turn runs.
  public func selectApprovalMode(_ value: String) async {
    let (rev, settled, prevReport) = (
      configurationRevision, configuration?.approvalMode, lastApprovalSectionMode
    )
    show(approvalMode: value)
    await applyingConfiguration(revision: rev) {
      do {
        let res = try await core.setApprovalMode(sessionId: sessionID, value: value)
        if rev == configurationRevision { adoptMode(res, since: prevReport) }
      } catch {
        guard rev == configurationRevision else { return }
        let failure = coreError(error)
        show(approvalMode: settled)
        do {
          let read = try await core.configurationSnapshot(sessionId: sessionID)
          guard rev == configurationRevision else { return }
          adoptMode(read, since: prevReport)
        } catch {
          throw CoreError.InvalidState(
            message:
              "\(failure.message) The current mode could not be read: \(coreError(error).message)")
        }
        throw failure
      }
    }
  }
  /// Turns Smart Routing on or off.
  public func setSmartRouting(_ enabled: Bool) async {
    await applyingConfiguration {
      adopt(try await core.setSmartRouting(sessionId: sessionID, enabled: enabled))
    }
  }
  /// Clears ``configurationError`` after the user has seen it.
  public func dismissConfigurationError() { configurationError = nil }
  private func show(model: String?, effort: String?) {
    var shown = configuration
    shown?.modelOverride = model
    shown?.effort = effort
    set(\.configuration, shown)
  }
  private func show(approvalMode mode: String?) {
    if configuration?.approvalMode != mode { configuration?.approvalMode = mode }
  }
  func harnessReported(mode: String?) {
    guard let mode, mode != lastApprovalSectionMode else { return }
    (lastApprovalSectionMode, reportedApprovalMode) = (mode, mode)
    show(approvalMode: mode)
  }
  private func adoptMode(_ summary: SessionSummary, since prev: String?) {
    if lastApprovalSectionMode == prev, let mode = summary.configuration?.approvalMode {
      reportedApprovalMode = mode
    }
    adopt(summary)
  }
  private func adopt(_ summary: SessionSummary) {
    var read = withTerminalReports(summary.configuration)
    if let read, let prev = configuration,
      SessionRuntimeIdentity(prev).conflicts(with: .init(read)),
      terminalSettings.map({ SessionRuntimeIdentity($0).conflicts(with: .init(read)) }) != false
    {
      (lastApprovalSectionMode, reportedApprovalMode) = (nil, nil)
    }
    if let reportedApprovalMode { read?.approvalMode = reportedApprovalMode }
    set(\.configuration, read)
    set(\.workspace, summary.workspace)
    set(\.configurationLabels, read.map { OmnigentCoreFFI.configurationLabels(configuration: $0) })
  }
  /// Restarts a view's configuration reader when its session store or harness is replaced.
  public var configurationLoadID: some Equatable & Sendable {
    "\(ObjectIdentifier(self)):\(configurationRevision)"
  }
  private func currentConfigurationRead<Value: Sendable>(
    _ request: ConfigurationRead<Value>, revision: Int,
    load: @escaping @MainActor () async throws -> Value
  ) async throws -> Value? {
    var delay = Duration.milliseconds(100)
    while revision == configurationRevision {
      try Task.checkCancellation()
      do {
        let value = try await request.value(revision: revision, load: load)
        return !Task.isCancelled && revision == configurationRevision ? value : nil
      } catch CoreError.Session(.configuration, _, _, _, _) {
        try await Task.sleep(for: delay)
        delay = min(delay * 2, .seconds(2))
      }
    }
    return nil
  }
  /// A confirmed local switch can reach the picker before the previous terminal header updates.
  public func acceptsTerminalSettings(_ settings: SessionSettings) -> Bool {
    supersededTerminal?.conflicts(with: .init(settings)) ?? true
  }
  func adoptTerminalReports(_ settings: SessionSettings?) {
    guard let settings, acceptsTerminalSettings(settings) else { return }
    let next = SessionRuntimeIdentity(settings)
    if terminalSettings.map({ next.conflicts(with: .init($0)) }) == true {
      (lastApprovalSectionMode, reportedApprovalMode) = (nil, nil)
      if configuration.map({ next.conflicts(with: .init($0)) }) != false {
        configurationRevision &+= 1
        (configuration, configurationCatalog) = (nil, nil)
        (configurationLabels, configurationError) = (nil, nil)
      }
    }
    (supersededTerminal, terminalSettings) = (nil, settings)
    set(\.configuration, withTerminalReports(configuration))
  }
  private func withTerminalReports(_ value: SessionConfiguration?) -> SessionConfiguration? {
    guard let settings = terminalSettings, var value,
      !SessionRuntimeIdentity(value).conflicts(with: .init(settings)),
      usesHarnessModelReport(harness: settings.harness, wrapper: settings.wrapper)
    else { return value }
    value.baseModel = settings.baseModel
    if let report = settings.reportedReasoningEffort { value.reportedReasoningEffort = report }
    return value
  }
}
@MainActor final class ConfigurationRead<Value: Sendable> {
  private var pending: (revision: Int, read: Task<Value, any Error>)?
  func value(revision: Int, load: @escaping @MainActor () async throws -> Value) async throws
    -> Value
  {
    if let pending, pending.revision == revision { return try await pending.read.value }
    let read = Task { try await load() }
    pending = (revision, read)
    defer { if pending?.read == read { pending = nil } }
    return try await read.value
  }
}
struct SessionRuntimeIdentity: Equatable {
  let agent, harness, wrapper: String?
  init(_ settings: SessionSettings) {
    (agent, harness, wrapper) = (settings.agentId, settings.harness, settings.wrapper)
  }
  init(_ configuration: SessionConfiguration) {
    (agent, harness, wrapper) = (
      configuration.agentId, configuration.harness, configuration.wrapper
    )
  }
  func conflicts(with other: Self) -> Bool {
    func differ(_ lhs: String?, _ rhs: String?) -> Bool { lhs != nil && rhs != nil && lhs != rhs }
    return differ(agent, other.agent) || differ(harness, other.harness)
      || differ(wrapper, other.wrapper)
  }
}
/// A native terminal harness (`codex-native`, `native-pi`), which runs only on a machine.
nonisolated public func isNativeTerminalHarness(_ harness: String?) -> Bool {
  harness.map { $0.hasSuffix("-native") || $0.hasPrefix("native-") } ?? false
}
