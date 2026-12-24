public import Foundation
import OmnigentCoreFFI
import OmnigentServices

extension ComposerStore {
  // The queue: messages held until the running turn ends, then sent oldest first. "Send now"
  // sends one into the running turn instead (steering, where the harness takes mid-turn input).
  // A queued message keeps the draft's uploaded files (held in the core) and `@` paths, as on the
  // web. Every send goes through the core's submission ledger, like a typed one, and is never
  // retried on its own.
  enum NativeTiming {
    case queue, steer
  }

  /// Whether the session is attached to a harness with a native queue.
  public var tracksNativeQueue: Bool {
    let names = [
      configuration?.wrapper, configuration?.harness, terminalSettings?.wrapper,
      terminalSettings?.harness,
    ]
    return names.contains("claude-native") || names.contains("codex-native")
  }

  /// A retry is useful while the harness still offers the same action after an unacknowledged start.
  public var queueStartNotice: String? {
    unconfirmedQueueStart?.stillOffered == true
      ? "Still queued. You can try Submit now again." : nil
  }

  /// A failed or superseded read leaves the last confirmed queue on screen.
  public func refreshNativeQueue() async {
    guard tracksNativeQueue else { return }
    queueReadRevision &+= 1
    let revision = queueReadRevision
    do {
      let snapshot = try await core.harnessQueue(sessionId: sessionID)
      guard !Task.isCancelled, revision == queueReadRevision else { return }
      if nativeQueue != snapshot { nativeQueue = snapshot }
      nativeQueueIsStale = false
      if let review = unconfirmedQueueStart {
        if snapshot?.items.contains(where: { $0.action == review.action }) == true {
          if !review.stillOffered { unconfirmedQueueStart?.stillOffered = true }
        } else {
          unconfirmedQueueStart = nil
        }
      }
    } catch {
      guard !Task.isCancelled, revision == queueReadRevision else { return }
      nativeQueueIsStale = true
    }
  }

  /// Asks the harness to start the input identified by its current action token.
  public func startNativeQueue(_ action: String) async {
    guard !nativeQueueIsStale, startingQueueAction == nil,
      nativeQueue?.items.contains(where: { $0.action == action }) == true
    else { return }
    let harnessRevision = submissionHarnessRevision
    unconfirmedQueueStart = nil
    startingQueueAction = action
    defer { startingQueueAction = nil }
    do {
      try await core.startHarnessQueue(sessionId: sessionID, action: action)
    } catch {
      guard harnessRevision == submissionHarnessRevision else { return }
      unconfirmedQueueStart = .init(action: action)
    }
    await refreshNativeQueue()
  }

  /// Queues the draft (text, quotes, uploaded files and `@` paths) to send after the running
  /// turn, and clears it. Files still uploading keep everything in the draft.
  public func queueDraft() {
    enqueueDraft()
  }

  /// Transfers a mid-turn draft using a confirmed native mode. Commands keep their normal routing.
  public func submitDraftToHarness(queueAfterTurn: Bool) -> Bool {
    if attachments.items.isEmpty
      && (slashAction() != nil
        || shellInput(text: text, permissionLevel: conversationFacts?()?.permissionLevel) != nil)
    {
      return false
    }
    guard let modes = nativeSubmissionModes, queueAfterTurn ? modes.canQueue : modes.canSteer else {
      commandNotice = "This harness hasn't reported support for that submission mode."
      return true
    }
    guard !refusesDuringSend(), !isBlocked, !isStoppingSideChat else { return true }
    _ = beginMessage(nativeTiming: queueAfterTurn ? .queue : .steer)
    return true
  }

  /// Queues the draft and clears it.
  /// - Returns: The queued message's id, or `nil` when it stayed in the draft with the reason.
  @discardableResult
  private func enqueueDraft() -> Int? {
    let message = withReviewComments(draftMessage)
    let extras: MessageQueue.Extras
    do {
      extras = try takeExtras()
    } catch {
      lastError = coreError(error)
      return nil
    }
    do {
      let queued = try queue.enqueue(message, extras: extras)
      clearDraft()
      reviewComments = []
      lastError = nil
      return queued.id
    } catch {
      // Only a message with nothing to send is refused, so no files are left held.
      lastError = Self.queueError(error)
      return nil
    }
  }

  /// Replaces a queued message's text.
  /// - Parameters:
  ///   - id: The message.
  ///   - text: The new text.
  public func editQueued(_ id: Int, text: String) {
    do {
      try queue.edit(id, text: text)
    } catch {
      lastError = Self.queueError(error)
    }
  }

  /// Removes a queued message and forgets its files.
  /// - Parameter id: The message.
  public func removeQueued(_ id: Int) {
    let holdID = queue.items.first { $0.id == id }?.extras.holdID
    do {
      try queue.remove(id)
    } catch {
      lastError = Self.queueError(error)
      return
    }
    discardHeldFiles(holdID)
  }

  /// Reorders queued messages.
  /// - Parameters:
  ///   - offsets: The messages to move.
  ///   - destination: Where to.
  public func moveQueued(fromOffsets offsets: IndexSet, toOffset destination: Int) {
    queue.move(fromOffsets: offsets, toOffset: destination)
  }

  /// Sends a queued message now: into the running turn, or again after a failure.
  /// - Parameter id: The message.
  public func sendQueuedNow(_ id: Int) async {
    let mode: NativeTiming? = nativeSubmissionModes?.canSteer == true ? .steer : nil
    if await deliver(id, nativeTiming: mode) { await sendFollowUps() }
  }

  /// Takes the newest queued message out of the queue to edit it in the field (Up in an empty
  /// composer); its files and `@` paths go back to the draft. A message being sent stays.
  /// - Returns: Its text, or `nil` when nothing can be taken.
  public func takeLastQueued() -> String? {
    guard let last = queue.items.last, last.state != .sending,
      restoreHeldFiles(last.extras.holdID)
    else { return nil }
    queue.removeNewest()
    for path in last.extras.mentions { addMention(path) }
    return last.text
  }

  /// Sends every queued message now, oldest first, steering the running turn (⌘Return). Stops
  /// at the first that does not go out, so order is kept.
  public func sendAllQueuedNow() async {
    for item in queue.items where item.state == .queued {
      await deliver(item.id, nativeTiming: nativeSubmissionModes?.canSteer == true ? .steer : nil)
      guard queue.items.allSatisfy({ $0.id != item.id }) else { return }
    }
  }

  /// Sends the messages that were sent while another was in flight, oldest first, once it was
  /// accepted. Stops at the first that does not go out, so order is kept.
  private func sendFollowUps() async {
    while !isSending, !isBlocked,
      let next = queue.items.first(where: { followUps.contains($0.id) }), next.state == .queued
    {
      guard await deliver(next.id) else { return }
    }
  }

  /// A stop can deliver an idle event before it returns. Keep queued work from draining until
  /// the host answers, preserving the draft and follow-ups when the stop fails.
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

  /// Sends the oldest queued message when no turn runs and nothing else is sending. Call it
  /// whenever the turn ends.
  /// - Parameter isRunning: A turn is running.
  public func drainQueue(isRunning: Bool) async {
    guard let next = queue.next(isRunning: isRunning, isBlocked: isSending || isBlocked)
    else { return }
    if await deliver(next.id) { await sendFollowUps() }
  }

  /// Takes the draft's uploaded files (into a core hold) and `@` paths for a queued message.
  private func takeExtras() throws -> MessageQueue.Extras {
    let held = try core.holdAttachments(sessionId: sessionID)
    if held != nil { refreshAttachments() }
    return MessageQueue.Extras(
      holdID: held?.id,
      files: held?.items.map { MessageQueue.File(name: $0.filename, isImage: $0.isImage) } ?? [],
      mentions: mentions)
  }

  /// Puts a hold's files back in the draft. A failure is shown and leaves them held.
  /// - Returns: Whether the draft has them again (or there were none).
  private func restoreHeldFiles(_ holdID: UInt64?) -> Bool {
    guard let holdID else { return true }
    do {
      try core.restoreHeldAttachments(sessionId: sessionID, hold: holdID)
    } catch {
      lastError = coreError(error)
      return false
    }
    refreshAttachments()
    return true
  }

  /// Forgets a hold's files. A failure is shown.
  private func discardHeldFiles(_ holdID: UInt64?) {
    guard let holdID else { return }
    do {
      try core.discardHeldAttachments(sessionId: sessionID, hold: holdID)
    } catch {
      lastError = coreError(error)
    }
  }

  /// Sends a queued message through the ledger.
  /// - Returns: Whether the server accepted it.
  @discardableResult
  private func deliver(_ id: Int, nativeTiming: NativeTiming? = nil) async -> Bool {
    guard !isStoppingSideChat else { return false }
    guard !isSending, !isBlocked else {
      lastError = .InvalidState(message: "Wait for the current send to finish.")
      return false
    }
    let message: MessageQueue.Item
    do {
      message = try queue.begin(id)
    } catch {
      lastError = Self.queueError(error)
      return false
    }
    isSending = true
    lastError = nil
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
        commandNotice = failure.message
        scheduleHostRecheck()
        return false
      }
      queue.finish(id, failure: Self.failureNote(failure))
      lastError = failure
      guard failure.isDeliveryUncertain else { return false }
      return awaitReceipt(for: message)
    }
  }

  private func awaitReceipt(for message: MessageQueue.Item) -> Bool {
    onSendConfirmed = { [weak self] in
      guard let self, queue.items.first(where: { $0.id == message.id })?.text == message.text else {
        return
      }
      queue.finish(message.id, failure: nil)
      followUps.remove(message.id)
    }
    return settleConfirmedSend()
  }

  private func postMessage(
    _ text: String, extras: MessageQueue.Extras, harness: String?, timing: NativeTiming?
  ) async throws -> MessageSent {
    if let timing {
      return try await core.submitNativeMessage(
        sessionId: sessionID, text: text, hold: extras.holdID,
        harness: harness, paths: extras.mentions,
        queueAfterTurn: timing == .queue)
    }
    return try await core.sendQueuedMessage(
      sessionId: sessionID, text: text, hold: extras.holdID,
      harness: harness, paths: extras.mentions)
  }

  /// Why a message did not go out; an unclear send warns before a retry.
  private static func failureNote(_ failure: CoreError) -> String {
    failure.isDeliveryUncertain
      ? "It may have been sent. Check the conversation before retrying." : failure.message
  }

  private static func queueError(_ error: MessageQueue.Refusal) -> CoreError {
    switch error {
    case .empty: .InvalidState(message: "Type a message to queue.")
    case .missing: .InvalidState(message: "That message is no longer queued.")
    case .sending: .InvalidState(message: "That message is being sent.")
    }
  }

  // MARK: - Unsent

  // The composer clears the moment Send is pressed. What left the field is kept as an
  // ``UnsentSend`` until the server accepts it: a refusal returns it to the field while the field
  // is still empty, and otherwise offers it back, so text typed since is never overwritten. It is
  // in the saved draft meanwhile, so quitting loses nothing, and it is never sent again on its own.
  /// Sends the draft with its uploaded files and `@` paths. While another send is in flight it
  /// joins the queue and leaves once that one is accepted. A message the server refuses because
  /// the session's host is offline waits in the queue for the host.
  func deliverMessage() async {
    guard !isSending else {
      if let queued = enqueueDraft() { followUps.insert(queued) }
      return
    }
    await beginMessage(nativeTiming: nil)?.value
  }

  /// Takes the current draft before another keystroke and starts its delivery to the host.
  private func beginMessage(nativeTiming: NativeTiming?) -> Task<Void, Never>? {
    let message = withReviewComments(draftMessage)
    let attached = Set(reviewComments.map(\.id))
    let draft = fieldDraft
    guard let extras = extrasToSend() else { return nil }
    let unsent = UnsentSend(draft: draft, extras: extras)
    let pendingRow = showSending(message, extras: extras)
    let withdrawFork = awaitsFork(message, extras: extras)
    let harness = configuration?.harness
    beginDelivery(unsent)
    return Task { [self] in
      defer { sendFinished?() }
      let failure = await finishDelivery { _, _ in
        let sent = try await postMessage(
          message, extras: extras, harness: harness, timing: nativeTiming)
        transcript?.messageAccepted(pendingRow, sent, queued: nativeTiming == .queue)
      }
      guard let failure else {
        reviewComments.removeAll { attached.contains($0.id) }
        if transcript?.isRunning == true || nativeTiming != nil { await refreshNativeQueue() }
        await sendFollowUps()
        return
      }
      // A message held for the host waits for it again when it goes out from the queue.
      withdrawFork?()
      transcript?.messageNotSent(pendingRow)
      guard nativeTiming == nil && failure.isHostOffline else {
        let restored = giveBack(unsent, failure: failure)
        if failure.isDeliveryUncertain {
          let revision = draftRevision
          onSendConfirmed = { [weak self] in
            guard let self else { return }
            if restored && draftRevision == revision { clearDraft() }
            unsentOffers.removeAll { $0.id == unsent.id }
            reviewComments.removeAll { attached.contains($0.id) }
          }
          settleConfirmedSend()
        }
        return
      }
      queue.hold(message, extras: extras)
      reviewComments.removeAll { attached.contains($0.id) }
      lastError = nil
      commandNotice = failure.message
      draftStored?(savedDraft)
      scheduleHostRecheck()
    }
  }

  private func extrasToSend() -> MessageQueue.Extras? {
    do {
      return try takeExtras()
    } catch {
      lastError = coreError(error)
      return nil
    }
  }

  /// Shows a message being sent as a transcript row until the server echoes it. A message that
  /// asks the agent to fork a side chat is never echoed here, so it gets no row.
  /// - Returns: The row's id, or `nil` when there is no row.
  func showSending(_ message: String, extras: MessageQueue.Extras) -> String? {
    if forksSideChat(message, extras: extras) { return nil }
    return transcript?.showSending(
      message, attachments: extras.files.map(PendingMessages.attachment))
  }

  /// Whether a message asks the session's agent to fork a side chat (web `isSideChatCommand`
  /// with `usesNativeSideChatFork`).
  func forksSideChat(_ message: String, extras: MessageQueue.Extras) -> Bool {
    let harness = transcript?.header?.settings?.harness
    // Tagged paths go ahead of the text, which is then an ordinary message.
    return extras.mentions.isEmpty && messageForksSideChat(harness: harness, text: message)
  }

  /// Starts the window's wait for the side chat a message going out asks the agent to fork.
  /// - Returns: What withdraws the wait; `nil` for any other message.
  private func awaitsFork(_ message: String, extras: MessageQueue.Extras) -> (@MainActor () -> Void)? {
    guard forksSideChat(message, extras: extras) else { return nil }
    return awaitSideChatFork?()
  }

  /// Sends the draft as a command the server runs (a skill, `/compact`). A command does not
  /// queue: while another send is in flight it stays in the field with the reason.
  /// - Parameter post: Posts the command's text for a session.
  func deliverCommand(
    _ post: (ClientCore, String, String) async throws -> MessageSent
  ) async {
    guard !refusesDuringSend() else { return }
    defer { sendFinished?() }
    let text = draftMessage
    let unsent = UnsentSend(draft: fieldDraft)
    transcript?.commandPosted()
    let failure = await deliver(unsent) { core, session in
      _ = try await post(core, session, text)
    }
    if let failure {
      giveBack(unsent, failure: failure)
    } else {
      await sendFollowUps()
    }
  }

  /// Says why a command that posts cannot run while a send is in flight.
  /// - Returns: Whether a send is in flight.
  func refusesDuringSend() -> Bool {
    guard isSending else { return false }
    lastError = .InvalidState(message: "Wait for the current send to finish.")
    return true
  }

  /// Puts the offered messages back in the field, oldest first, after what was typed since.
  /// Files that cannot return leave their message offered, with the reason shown.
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

  /// Posts a message that leaves the field now and is kept as `unsent` until the server answers.
  /// - Parameters:
  ///   - unsent: What the field held.
  ///   - post: Posts it for a session.
  /// - Returns: Why it was not accepted (also ``lastError``), or `nil` once it was.
  private func deliver(
    _ unsent: UnsentSend, _ post: (ClientCore, String) async throws -> Void
  ) async -> CoreError? {
    beginDelivery(unsent)
    return await finishDelivery(post)
  }

  private func beginDelivery(_ unsent: UnsentSend) {
    lastError = nil
    commandNotice = nil
    inFlight = unsent
    clearDraft()
    isSending = true
  }

  private func finishDelivery(_ post: (ClientCore, String) async throws -> Void) async -> CoreError?
  {
    defer {
      isSending = false
      refreshBlocked()
    }
    do {
      try await post(core, sessionID)
    } catch {
      await eventsBeforeAnswer()
      inFlight = nil
      let failure = coreError(error)
      lastError = failure
      return failure
    }
    inFlight = nil
    draftStored?(savedDraft)
    return nil
  }

  /// Returns a message that was not accepted: to the field while it is still empty, else as an
  /// offer the user restores or drops.
  @discardableResult
  private func giveBack(_ unsent: UnsentSend, failure: CoreError) -> Bool {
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
    do {
      _ = try core.acknowledgeUncertainSend(sessionId: sessionID)
      onSendConfirmed = nil
      lastError = nil
    } catch {
      lastError = coreError(error)
    }
    refreshBlocked()
  }

  /// A reconnect or live echo can settle a send after its POST has already failed.
  @discardableResult
  func settleConfirmedSend() -> Bool {
    guard let settle = onSendConfirmed, core.confirmReceivedSend(sessionId: sessionID) else {
      return false
    }
    onSendConfirmed = nil
    settle()
    if lastError?.isDeliveryUncertain == true { lastError = nil }
    refreshAttachments()
    refreshBlocked()
    draftStored?(savedDraft)
    return true
  }
}

// MARK: - UnsentSend

/// A message that left the composer when Send was pressed and that the server has not accepted:
/// what the field held and the files the core holds for it. It is never sent again on its own.
public struct UnsentSend: Equatable, Sendable {
  let id = UUID()
  /// The text, quotes and `@` paths the field held.
  public let draft: SavedDraft
  /// Its uploaded files (held in the core) and `@` paths.
  let extras: MessageQueue.Extras
  /// Why it did not go out; `nil` while it is in flight.
  public internal(set) var failure: String?

  init(draft: SavedDraft, extras: MessageQueue.Extras = MessageQueue.Extras()) {
    self.draft = draft
    self.extras = extras
  }
}

// MARK: - PendingAttachment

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
    id = UUID()
    self.filename = filename
    self.mediaType = mediaType
    self.data = data
  }
}

// MARK: - AttachmentUploadRequest

/// The platform task for one attempt. Cancelling before the core hands it a request is safe.
@MainActor
final class AttachmentUploadRequest: AttachmentTransport {
  private let http: any HttpTransport
  private let changed: @MainActor @Sendable () -> Void
  private var task: Task<HttpResponse, any Error>?
  private(set) var cancelled = false

  init(http: any HttpTransport, changed: @escaping @MainActor @Sendable () -> Void) {
    self.http = http
    self.changed = changed
  }

  nonisolated func sendUpload(request: HttpRequest, progress: AttachmentProgress)
    async
    throws(TransportError) -> HttpResponse
  {
    try await send(request, progress: progress)
  }

  private func send(_ request: HttpRequest, progress: AttachmentProgress)
    async
    throws(TransportError) -> HttpResponse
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
