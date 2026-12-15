#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The row's task indicators, pull request, context line and liveness, and the pickers a
  /// command opens.
  @Suite("Composer: indicators, context line and pickers", .serialized)
  @MainActor
  struct ComposerIndicatorTaskTests {
    private let log = ComposerActionLog()

    private func tray(_ tray: ComposerTray) -> OffscreenWindow<NSView> {
      openComposer(ComposerScreenModel(state: ComposerViewState(tray: tray)), log.actions)
    }

    @Test("the goal pill opens the current goal and distinguishes each reported status")
    func goal() throws {
      for (status, symbol) in [
        ("active", "target"), ("paused", "pause.circle"), ("complete", "checkmark.circle"),
        ("budgetLimited", "exclamationmark.circle"),
      ] {
        log.events = []
        var tray = ComposerTray()
        let goal = ComposerGoal(objective: "Ship it", status: status)
        #expect(goal.symbol == symbol)
        #expect(goal.detail.contains(goal.statusLabel))
        tray.indicators = ComposerTaskIndicators(goal: goal)
        let screen = self.tray(tray)
        defer { screen.close() }
        #expect(try screen.shows("Ship it"))
        #expect(try screen.shows(goal.statusLabel))
        let pill = try #require(screen.chips.first)
        try screen.click(screen.clickPoint(pill))
        #expect(log.events == ["openGoal"])
      }
    }

    @Test("CLI chat shows the current goal and opens its controls in a narrow pane")
    func cliGoal() throws {
      var tray = ComposerTray()
      tray.indicators.goal = ComposerGoal(
        objective: "Restore sync", status: "paused", canResume: true)
      let screen = OffscreenWindow(
        CLIStatusLine(
          state: ComposerViewState(tray: tray), actions: log.actions, warnings: [],
          showsWarnings: .constant(false)
        ).makeView(in: .init()),
        width: 390, height: 120)
      defer { screen.close() }
      #expect(try screen.shows("Restore sync"))
      #expect(try screen.shows("Paused"))
      try screen.tapButton(fromEnd: 0)
      #expect(log.events == ["openGoal"])
    }

    @Test("the background-task count opens its list, and an emptied list closes it")
    func backgroundTasks() async throws {
      var tray = ComposerTray()
      tray.indicators = ComposerTaskIndicators(
        backgroundTasks: 2,
        backgroundTaskList: [
          ComposerBackgroundTask(id: "1", title: "Server", command: "npm run dev"),
          ComposerBackgroundTask(id: "2", title: "Watcher"),
        ], backgroundTaskNote: "Stop them from the terminal.")
      let model = ComposerScreenModel(state: ComposerViewState(tray: tray))
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      #expect(try screen.shows("2"))
      let count = try #require(screen.chips.first)
      try screen.click(screen.clickPoint(count))
      #expect(MainLoop.settle(until: { screen.popoverWindow != nil }))
      model.state.tray?.indicators.backgroundTasks = 0
      #expect(try await screen.eventually { screen.popoverWindow == nil })
    }

    @Test("the pull request chip opens the tab; without a handler it can't be pressed")
    func pullRequestChip() throws {
      var tray = ComposerTray(pullRequest: "#2041")
      tray.pullRequestStatus = .open
      let screen = self.tray(tray)
      defer { screen.close() }
      #expect(try screen.shows("#2041"))
      let chip = try #require(screen.chips.first)
      try screen.click(screen.clickPoint(chip))
      #expect(log.events == ["pullRequests"])

      var actions = log.actions
      actions.extras.indicators.openPullRequests = nil
      let other = openComposer(
        ComposerScreenModel(state: ComposerViewState(tray: ComposerTray(pullRequest: "#1"))),
        actions)
      defer { other.close() }
      #expect(other.chips.isEmpty)
    }

    @Test("the pull request preview lists each one's repository, number, status and title")
    func pullRequestPreview() throws {
      let request = PullRequestSummary(
        id: "1", number: 12, title: "Fix the thing", repo: "omnigent", url: "https://x",
        status: .open,
        detail: "")
      let screen = OffscreenWindow(ComposerPullRequestPreview(pullRequests: [request]).makeView())
      defer { screen.close() }
      #expect(try screen.shows("omnigent #12"))
      #expect(try screen.shows("Fix the thing"))
    }

    @Test("resting on the pull request chip shows the preview; passing over it doesn't")
    func pullRequestHover() async throws {
      var tray = ComposerTray(pullRequest: "#12")
      tray.pullRequestPreview = [
        PullRequestSummary(
          id: "1", number: 12, title: "Fix the thing", repo: "omnigent", url: "https://x",
          status: .open)
      ]
      let screen = self.tray(tray)
      defer { screen.close() }
      let chip = try #require(screen.chips.first)
      let tracking = try #require(
        screen.allViews.compactMap { $0 as? ComposerHover }.first {
          $0.convert($0.bounds, to: screen.host).contains(screen.clickPoint(chip))
        })
      try tracking.hoveredByPointer(true)
      try tracking.hoveredByPointer(false)
      // Past the chip's delay before the preview opens, in real time.
      try await Task.sleep(for: .milliseconds(450))
      await screen.settleTasks()
      #expect(screen.popoverWindow == nil)

      try tracking.hoveredByPointer(true)
      #expect(screen.popoverWindow == nil)
      // The preview opens once the pointer has rested, however late this machine's timers run.
      #expect(try await screen.eventually { screen.popoverWindow != nil })
      try tracking.hoveredByPointer(false)
      #expect(try await screen.eventually { screen.popoverWindow == nil })
    }

    @Test("the context line says where it runs and opens the details")
    func contextLine() throws {
      let state = ComposerViewState(context: ComposerSamples.context)
      let screen = openComposer(ComposerScreenModel(state: state), log.actions)
      defer { screen.close() }
      #expect(try screen.shows("Codex"))
      let row = try #require(screen.chips.first)
      try screen.click(screen.clickPoint(row))
      #expect(MainLoop.settle(until: { screen.popoverWindow != nil }))
    }

    @Test("the context details name every part and say what wasn't reported")
    func contextDetails() throws {
      let full = OffscreenWindow(
        ExecutionContextDetails(context: ComposerSamples.context).makeView(in: .init()))
      defer { full.close() }
      #expect(try full.shows("Mac Studio \u{00B7} online"))
      #expect(try full.shows("/Users/ahir/src/omnigent"))
      #expect(try full.shows("auth-refresh"))

      var offline = ComposerSamples.context
      offline.isHostOnline = false
      offline.unavailableReason = "Connect this host."
      offline.branch = nil
      let warned = OffscreenWindow(ExecutionContextDetails(context: offline).makeView(in: .init()))
      defer { warned.close() }
      #expect(try warned.shows("Connect this host."))
      #expect(try warned.shows("Mac Studio \u{00B7} offline"))
      #expect(try warned.shows("Not reported"))

      var unknown = ComposerSamples.context
      unknown.isHostOnline = nil
      let plain = OffscreenWindow(ExecutionContextDetails(context: unknown).makeView(in: .init()))
      defer { plain.close() }
      #expect(try plain.shows("Mac Studio"))
    }

    // MARK: Pickers a command opens

    private func choose(_ command: String, in screen: OffscreenWindow<NSView>) async throws {
      try #require(await screen.eventually { screen.window.attachedSheet != nil })
      let button = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == command
        })
      #expect(button.isEnabled)
      try screen.click(button)
      try #require(await screen.eventually { screen.window.attachedSheet == nil })
    }

    @Test("/permissions asks in a dialog and switches to the answer")
    func approvalPicker() async throws {
      let model = ComposerScreenModel(
        state: ComposerViewState(approvalModes: ComposerSamples.codexModes()))
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      model.state.approvalPickerRequest += 1
      try await choose("composer-approval-picker-approve-for-me", in: screen)
      #expect(log.events == ["mode:approve-for-me"])
    }

    @Test("Choose Model asks in a dialog and takes the default or a model")
    func modelPicker() async throws {
      let model = ComposerScreenModel(
        state: ComposerViewState(configuration: ComposerSamples.codexConfiguration))
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      model.state.modelPickerRequest += 1
      try await choose("composer-model-picker-default", in: screen)
      model.state.modelPickerRequest += 1
      try await choose("composer-model-picker-gpt-5.2-codex", in: screen)
      #expect(log.events == ["model:default", "model:gpt-5.2-codex"])
    }

    @Test("a picker request with nothing to pick asks nothing")
    func pickerWithoutChoices() async throws {
      let model = ComposerScreenModel(state: ComposerViewState())
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      model.state.approvalPickerRequest += 1
      model.state.modelPickerRequest += 1
      await screen.settleTasks()
      #expect(screen.window.attachedSheet == nil)
      #expect(log.events.isEmpty)
    }
  }

  extension ComposerIndicatorTaskTests {
    @Test("Scrolling, replacing and disabling the linked PRs keeps each row's current action")
    func reusablePullRequestPreview() throws {
      var requests = (0..<80).map { index in
        PullRequestSummary(
          id: "request-\(index)", number: index, title: "Change \(index)",
          repo: "example/project", url: "https://example.com/pull/\(index)", status: .open)
      }
      var chosen: [String] = []
      let preview = ComposerPullRequestPreview(pullRequests: requests) { chosen.append($0) }
        .makeView()
      let screen = OffscreenWindow(preview, width: 360, height: 300)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? LinkedRequestTable }.first)
      #expect(table.numberOfRows == requests.count)
      let index = 70
      table.scrollRowToVisible(index)
      table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
      _ = screen.window.makeFirstResponder(table)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(chosen == [requests[index].url])
      let id = "composer-pr-\(requests[index].id)"
      func currentButton() throws -> NSButton {
        try #require(
          screen.allViews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == id
          })
      }
      let button = try currentButton()
      #expect(button.accessibilityLabel()?.contains(requests[index].title) == true)
      requests[index].title = "Updated change"
      requests[index].url = "https://example.com/review/updated"
      preview.apply(
        ComposerPullRequestPreview(pullRequests: requests) {
          chosen.append($0)
        })
      screen.settle()
      #expect(try currentButton() === button)
      #expect(button.accessibilityLabel()?.contains("Updated change") == true)
      #expect(button.accessibilityPerformPress())
      #expect(chosen.last == requests[index].url)
      preview.apply(ComposerPullRequestPreview(pullRequests: requests))
      screen.settle()
      #expect(try !currentButton().isEnabled)
      try screen.press(keyCode: 49, characters: " ")
      #expect(chosen.count == 2)
    }

    @Test("Inserting and reordering linked pull requests keeps the reader and keyboard selection")
    func previewKeepsReadingPosition() throws {
      var requests = (0..<100).map { index in
        PullRequestSummary(
          id: "request-\(index)", number: index, title: "Change \(index)",
          repo: "example/project", url: "https://example.com/pull/\(index)", status: .open)
      }
      var chosen: [String] = []
      let preview = ComposerPullRequestPreview(pullRequests: requests) { chosen.append($0) }
        .makeView()
      let screen = OffscreenWindow(preview, width: 360, height: 300)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? LinkedRequestTable }.first)
      let clip = try #require(table.enclosingScrollView?.contentView)
      let anchor = requests[42]
      let selection = requests[46]
      clip.scroll(to: CGPoint(x: 0, y: table.rect(ofRow: 42).minY + 7))
      table.selectRowIndexes(IndexSet(integer: 46), byExtendingSelection: false)
      _ = screen.window.makeFirstResponder(table)
      screen.settle()
      func offset() throws -> CGFloat {
        let index = try #require(requests.firstIndex { $0.id == anchor.id })
        return table.rect(ofRow: index).minY - table.visibleRect.minY
      }
      let initial = try offset()
      func check() throws {
        preview.apply(
          ComposerPullRequestPreview(pullRequests: requests) {
            chosen.append($0)
          })
        screen.settle()
        let updated = try offset()
        #expect(abs(updated - initial) < 0.5)
        let index = try #require(requests.firstIndex { $0.id == selection.id })
        #expect(table.selectedRow == index)
      }
      var older = requests[0]
      older.id = "older"
      requests.insert(older, at: 0)
      try check()
      let oldIndex = try #require(requests.firstIndex { $0.id == selection.id })
      requests.insert(requests.remove(at: oldIndex), at: 12)
      try check()
      try screen.press(keyCode: 36, characters: "\r")
      #expect(chosen == [selection.url])
    }
  }
#endif
