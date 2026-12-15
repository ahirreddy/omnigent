#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Transcript failure cards", .serialized)
  @MainActor
  struct TranscriptErrorCardTests {
    private struct ForkCase {
      let code: String
      let title: String
      let elsewhere: Bool
    }

    private func errorRow(
      code: String? = nil, remediation: String? = nil, extra: [DetailSection] = [],
      recovery: FailureRecovery? = nil, status: String? = nil
    ) -> (Row, Activity) {
      var details = extra
      if let code { details.append(DetailSection(id: "code", title: "Code", text: code)) }
      if let remediation {
        details.append(DetailSection(id: "remediation", title: "Fix", text: remediation))
      }
      details.append(DetailSection(id: "cause", title: "Cause", text: "The cause"))
      let activity = Activity(
        kind: .error, title: "Turn failed", summary: "The message", status: status,
        details: details, isFailure: true, recovery: recovery)
      return (Row(id: "row", role: .tool, activity: activity), activity)
    }

    private func card(_ pair: (Row, Activity), actions: ConversationActions = ConversationActions())
      -> OffscreenWindow<NSView>
    {
      transcriptScreen(
        { context in ErrorRowView(row: pair.0, activity: pair.1).makeView(in: context) },
        actions: actions)
    }

    @Test("The card says what failed, why and what to do")
    func content() throws {
      let screen = card(errorRow(remediation: "omnigent login"))
      defer { screen.close() }
      for text in ["Turn failed", "The message", "The cause", "omnigent login"] {
        #expect(try screen.shows(text), "\(text)")
      }
    }

    @Test("A headline repeating the message isn't said twice")
    func repeatedHeadline() throws {
      let activity = Activity(kind: .error, title: "Same", summary: "Same", isFailure: true)
      let screen = transcriptScreen(
        { context in
          ErrorRowView(row: Row(id: "row", role: .tool, activity: activity), activity: activity)
            .makeView(in: context)
        })
      defer { screen.close() }
      #expect(try screen.shownText().count { $0.contains("Same") } == 1)
    }

    @Test("Retry and Resume are titled by what they do, and retry that row")
    func recovery() throws {
      #expect(FailureRecovery.continue.title == "Retry")
      #expect(FailureRecovery.resume.title == "Resume")
      #expect(FailureRecovery.continue.help != FailureRecovery.resume.help)

      for (recovery, title) in [(FailureRecovery.continue, "Retry"), (.resume, "Resume")] {
        let log = HostLog()
        var actions = ConversationActions()
        actions.retryFailedTurn = { log.add($0.id) }
        let screen = card(errorRow(recovery: recovery), actions: actions)
        defer { screen.close() }
        #expect(try screen.shows(title))
        try screen.clickControl(at: screen.controlFrames.count - 1)
        #expect(log.entries == ["row"])
      }
    }

    @Test("No Retry without a recovery rule or without a host for it")
    func noRecovery() throws {
      var actions = ConversationActions()
      actions.retryFailedTurn = { _ in }
      let noRule = card(errorRow(), actions: actions)
      defer { noRule.close() }
      #expect(try !noRule.shows("Retry"))
      let noHost = card(errorRow(recovery: .continue))
      defer { noHost.close() }
      #expect(try !noHost.shows("Retry"))
    }

    @Test("A failure only a new session gets past offers the fork it needs")
    func fork() throws {
      let cases = [
        ForkCase(
          code: "workspace_missing", title: "Continue in Another Directory\u{2026}", elsewhere: true
        ),
        ForkCase(code: "session_agent_missing", title: "Fork Session\u{2026}", elsewhere: false),
        ForkCase(
          code: "codex_compaction_model_failed", title: "Fork Session\u{2026}", elsewhere: false),
      ]
      for forkCase in cases {
        let (code, title, elsewhere) = (forkCase.code, forkCase.title, forkCase.elsewhere)
        var chosen: [Bool] = []
        var actions = ConversationActions()
        actions.forkToRecover = { chosen.append($0) }
        let screen = card(errorRow(code: code), actions: actions)
        defer { screen.close() }
        #expect(try screen.shows(title))
        #expect(ErrorRowView.isWorkspaceMissing(errorRow(code: code).1) == elsewhere)
        let frames = screen.controlFrames
        let fork = try #require(frames.dropFirst().first)
        try screen.click(CGPoint(x: fork.midX, y: fork.midY))
        #expect(chosen == [elsewhere], "\(code)")
      }
    }

    @Test("Diagnostics stay folded, and the inline details aren't repeated in them")
    func diagnostics() throws {
      let extra = [DetailSection(id: "trace", title: "Trace", text: "Frame one")]
      let screen = card(errorRow(remediation: "fix it", extra: extra))
      defer { screen.close() }
      #expect(try screen.shows("View Diagnostics"))
      #expect(try !screen.shows("Frame one"))

      let plain = card(errorRow())
      defer { plain.close() }
      #expect(try !plain.shows("View Diagnostics"))
    }

    @Test("A notice reads as a notice")
    func neutral() throws {
      let screen = card(errorRow(status: "info"))
      defer { screen.close() }
      #expect(try screen.shows("Turn failed"))
    }

    @Test("A pending sign-in fetches its link on click and says what it found")
    func signInFlow() async throws {
      var outcomes: [SignInOutcome] = [
        .failed("timed out"), .notPending,
      ]
      var calls = 0
      var actions = ConversationActions()
      actions.openSignIn = {
        calls += 1
        return outcomes.removeFirst()
      }
      let screen = card(errorRow(code: "databricks_sign_in_pending"), actions: actions)
      defer { screen.close() }
      #expect(try screen.shows("Open Sign-In Link"))
      let link = try #require(screen.controlFrames.dropFirst().first)
      try screen.click(CGPoint(x: link.midX, y: link.midY))
      try await letTasksRun(screen)
      #expect(calls == 1)
      #expect(try screen.shows("Could not reach the host for a fresh link: timed out"))
      try screen.click(CGPoint(x: link.midX, y: link.midY))
      try await letTasksRun(screen)
      #expect(calls == 2)
      #expect(try screen.shows("No sign-in is pending in the terminal any more."))
    }

    @Test("A fetched one-time code is offered to copy until the prompt is gone")
    func signInCodes() {
      let display = ErrorSignInActions.display
      #expect(display(.opened(code: "ABCD"), nil) == ("ABCD", nil))
      #expect(display(.opened(code: nil), "OLD") == (nil, nil))
      #expect(display(.notPending, "OLD").0 == nil)
      #expect(display(.failed("x"), "OLD").0 == "OLD")
    }

    @Test("Only a pending sign-in code shows the link, and only with a host")
    func signInGate() throws {
      var actions = ConversationActions()
      actions.openSignIn = { .notPending }
      let other = card(errorRow(code: "rate_limited"), actions: actions)
      defer { other.close() }
      #expect(try !other.shows("Open Sign-In Link"))
      let noHost = card(errorRow(code: "databricks_sign_in_pending"))
      defer { noHost.close() }
      #expect(try !noHost.shows("Open Sign-In Link"))
    }

    @Test("The CLI's recovery links offer the same sign-in and fork")
    func recoveryLinks() throws {
      var chosen: [Bool] = []
      var actions = ConversationActions()
      actions.forkToRecover = { chosen.append($0) }
      actions.openSignIn = { .notPending }
      let pair = errorRow(code: "session_agent_missing")
      let screen = transcriptScreen(
        { context in ErrorRecoveryLinks(row: pair.0, activity: pair.1).makeView(in: context) },
        actions: actions)
      defer { screen.close() }
      #expect(try screen.shows("Fork Session\u{2026}"))
      #expect(try !screen.shows("Open Sign-In Link"))
      try screen.clickControl(at: 0)
      #expect(chosen == [false])

      let pending = errorRow(code: "databricks_sign_in_pending")
      let signIn = transcriptScreen(
        { context in ErrorRecoveryLinks(row: pending.0, activity: pending.1).makeView(in: context)
        }, actions: actions)
      defer { signIn.close() }
      #expect(try signIn.shows("Open Sign-In Link"))
    }
  }

  // MARK: Copying and diagnostics, by click

  extension TranscriptErrorCardTests {
    @Test("Copy error copies the failure's message, or the row's own text when it has one")
    func copiesError() throws {
      SystemSideEffects.reset()
      let summarized = card(errorRow())
      defer { summarized.close() }
      #expect(summarized.controlFrames.count == 1, "Copy error is the card's only control")
      try summarized.clickControl(at: 0)
      #expect(copiedText() == "The message")

      let (row, activity) = errorRow()
      let worded = card((Row(id: row.id, role: .tool, text: "Raw failure text"), activity))
      defer { worded.close() }
      try worded.clickControl(at: 0)
      #expect(copiedText() == "Raw failure text")
    }

    @Test("Copy Recovery Command copies the command the card shows, and says it did")
    func copiesRecoveryCommand() throws {
      SystemSideEffects.reset()
      let screen = card(errorRow(remediation: "omnigent login"))
      defer { screen.close() }
      #expect(try screen.shows("Copy Recovery Command"))
      // Copy error leads the card; the recovery command's button is the action row's only one.
      #expect(screen.controlFrames.count == 2)
      try screen.clickControl(at: 1)
      #expect(copiedText() == "omnigent login")
      #expect(try screen.shows("Copied"))
    }

    @Test("View Diagnostics opens to the details the card keeps folded, and closes again")
    func diagnosticsOpen() async throws {
      let extra = [DetailSection(id: "trace", title: "Trace", text: "Frame one")]
      let screen = card(errorRow(extra: extra))
      defer { screen.close() }
      #expect(try !screen.shows("Frame one"))
      func disclosureValue() -> String? {
        screen.allViews.compactMap { $0 as? NSButton }
          .first { $0.title == "View Diagnostics" }?.accessibilityValue() as? String
      }
      let disclosure = screen.controlFrames.count - 1
      #expect(disclosureValue() == "Collapsed")
      try screen.clickControl(at: disclosure)
      await screen.settleTasks()
      #expect(disclosureValue() == "Expanded")
      #expect(try screen.shows("Frame one"))
      #expect(try screen.shownText().count { $0.contains("The cause") } == 1, "not repeated")
      try screen.clickControl(at: disclosure)
      await screen.settleTasks()
      #expect(disclosureValue() == "Collapsed")
      #expect(try !screen.shows("Frame one"))
    }
  }

  extension TranscriptErrorCardTests {
    private func button(_ id: String, in card: MacErrorActivity) throws -> NSButton {
      try #require(
        card.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "error-\(id)-row"
        })
    }

    @Test("Native error cards keep recovery actions, selectable commands and folded diagnostics")
    func nativeRecovery() async throws {
      SystemSideEffects.reset()
      var retried: [Row] = []
      var forks: [Bool] = []
      var actions = ConversationActions()
      actions.retryFailedTurn = { retried.append($0) }
      actions.forkToRecover = { forks.append($0) }
      var row = errorRow(
        code: "workspace_missing", remediation: "recover",
        extra: [.init(id: "trace", title: "Trace", text: "Frame one")], recovery: .resume
      ).0
      row.text = "Raw failure"
      let screen = try await textTableScreen([row], actions: actions)
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let card = try #require(cell.content as? MacErrorActivity)
      #expect(card.accessibilityLabel() == "Error: Turn failed")
      let selectable = card.subviews.compactMap { $0 as? NSTextField }.filter(\.isSelectable)
      #expect(selectable.map(\.stringValue) == ["The message", "recover"])
      let copy = try #require(card.subviews.compactMap { $0 as? MacToolCopyButton }.first)
      try screen.click(copy)
      #expect(copiedText() == "Raw failure")
      let retry = try button("retry", in: card)
      #expect(retry.title == "Resume" && retry.toolTip == FailureRecovery.resume.help)
      try screen.click(retry)
      try screen.click(button("fork", in: card))
      #expect(retried == [row] && forks == [true])
      try screen.click(button("copy-recovery", in: card))
      #expect(copiedText() == "recover")
      let diagnostics = try button("diagnostics", in: card)
      let closed = cell.idealHeight
      #expect(try !screen.shows("Frame one"))
      try screen.click(diagnostics)
      #expect(await screen.waitUntil { controller.model.height(at: index) > closed })
      #expect(try screen.shows("Frame one"))
      #expect(try screen.shownText().count { $0.contains("The cause") } == 1)
      #expect(controller.disclosures.madeChoice("error-row") == true)
      #expect(diagnostics.accessibilityPerformPress())
      #expect(await screen.waitUntil { controller.model.height(at: index) == closed })
    }

    @Test("The native sign-in action fetches on demand and discards an expired code")
    func nativeSignIn() async throws {
      SystemSideEffects.reset()
      var outcomes: [SignInOutcome] = [.opened(code: "ABCD"), .failed("offline"), .notPending]
      var actions = ConversationActions()
      actions.openSignIn = { outcomes.removeFirst() }
      let row = errorRow(code: "databricks_sign_in_pending").0
      let screen = try await textTableScreen([row], actions: actions)
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let card = try #require(screen.allViews.compactMap { $0 as? MacErrorActivity }.first)
      let link = try button("sign-in", in: card)
      let copy = try button("sign-in-code", in: card)
      #expect(outcomes.count == 3 && copy.isHidden)
      let initial = card.height
      try screen.click(link)
      #expect(await screen.waitUntil { !copy.isHidden && link.isEnabled })
      try screen.click(copy)
      #expect(copiedText() == "ABCD")
      try screen.click(link)
      #expect(
        await screen.waitUntil { controller.model.height(at: index) > initial + Theme.Spacing.row })
      #expect(!copy.isHidden)
      #expect(try screen.shows("Could not reach the host for a fresh link: offline"))
      try screen.click(link)
      #expect(await screen.waitUntil { copy.isHidden && link.isEnabled })
      #expect(try screen.shows("No sign-in is pending in the terminal any more."))
      #expect(outcomes.isEmpty)
    }

    @Test("An in-flight sign-in response cannot change a reused error card")
    func nativeReuse() async throws {
      var pending: CheckedContinuation<SignInOutcome, Never>?
      defer { pending?.resume(returning: .notPending) }
      var finished = false
      var actions = ConversationActions()
      actions.openSignIn = {
        defer { finished = true }
        return await withCheckedContinuation { pending = $0 }
      }
      let row = errorRow(code: "databricks_sign_in_pending", recovery: .continue).0
      let screen = try await textTableScreen([row], actions: actions)
      defer { screen.close() }
      let card = try #require(screen.allViews.compactMap { $0 as? MacErrorActivity }.first)
      let link = try button("sign-in", in: card)
      let copy = try button("sign-in-code", in: card)
      #expect(try button("retry", in: card).isHidden)
      #expect(link.accessibilityPerformPress())
      #expect(!link.accessibilityPerformPress())
      try #require(await screen.waitUntil { pending != nil })
      let continuation = try #require(pending)
      pending = nil
      let next = Row(
        id: "other", role: .tool,
        activity: errorRow(code: "databricks_sign_in_pending", status: "info").1)
      card.show(next, width: 380)
      continuation.resume(returning: .opened(code: "OLD"))
      #expect(await screen.waitUntil { finished })
      #expect(link.isEnabled && copy.isHidden)
      #expect(card.accessibilityLabel() == "Notice: Turn failed")
      #expect(!card.subviews.contains { $0 is MacToolRawSections })
    }
  }
#endif
