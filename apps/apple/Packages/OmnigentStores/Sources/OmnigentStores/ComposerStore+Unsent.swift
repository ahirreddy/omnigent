import OmnigentCoreFFI

/// The composer clears the moment Send is pressed. What left the field is kept as an
/// ``UnsentSend`` until the server accepts it: a refusal returns it to the field while the field
/// is still empty, and otherwise offers it back, so text typed since is never overwritten. It is
/// in the saved draft meanwhile, so quitting loses nothing, and it is never sent again on its own.
extension ComposerStore {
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
  func beginMessage(nativeTiming: NativeTiming?) -> Task<Void, Never>? {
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
  func awaitsFork(_ message: String, extras: MessageQueue.Extras) -> (@MainActor () -> Void)? {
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
