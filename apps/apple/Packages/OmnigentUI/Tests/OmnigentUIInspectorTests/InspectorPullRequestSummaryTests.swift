#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  private func summary(
    _ edit: (inout PullRequestDetailViewState) -> Void = { _ in }, spy: PullRequestSpy,
    extras editExtras: (inout PullRequestPanelExtras) -> Void = { _ in }
  ) -> OffscreenWindow<NSView> {
    SystemSideEffects.reset()
    var state = PullRequestFixture.detail
    edit(&state)
    var extras = spy.extras
    editExtras(&extras)
    let view = PullRequestSummaryView(state: state, extras: extras, open: spy.open)
    return OffscreenWindow(view.makeView(in: .init()), width: 600, height: 500)
  }

  @Suite("Inspector: a pull request's summary", .serialized)
  @MainActor
  struct InspectorPullRequestSummaryTests {
    private let methods = PullRequestChoices.loaded([
      PullRequestChip(id: "squash", title: "Squash"),
      PullRequestChip(id: "merge", title: "Merge commit"),
    ])

    @Test("Sections with nothing to show hide, and a missing description says so")
    func emptySummary() throws {
      let screen = summary(spy: PullRequestSpy())
      defer { screen.close() }
      #expect(try screen.shows("No description provided."))
      for heading in ["REVIEWERS", "LABELS", "CHECKS"] {
        #expect(try !screen.shows(heading))
      }
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("The description renders as Markdown")
    func description() throws {
      let screen = summary({ $0.body = "Adds the **sidebar**" }, spy: PullRequestSpy())
      defer { screen.close() }
      #expect(try screen.shows("Adds the sidebar"))
      #expect(try !screen.shows("No description provided."))
    }

    @Test("A checks note shows even with no checks to list")
    func checksNote() throws {
      let screen = summary({ $0.checksNote = "Couldn't read the checks" }, spy: PullRequestSpy())
      defer { screen.close() }
      #expect(try screen.shows("CHECKS"))
      #expect(try screen.shows("Couldn't read the checks"))
    }

    @Test("A bucket opens to its checks; a check with a link opens its run")
    func checks() throws {
      let spy = PullRequestSpy()
      let run = URL(string: "https://example.test/run")
      let screen = summary(
        {
          $0.checks = [
            PullRequestCheckGroup(
              bucket: .passed, count: 2,
              runs: [
                PullRequestCheckGroup.Run(name: "lint", url: run),
                PullRequestCheckGroup.Run(name: "test", url: nil),
              ])
          ]
        }, spy: spy)
      defer { screen.close() }
      let outline = try #require(screen.allViews.compactMap { $0 as? PullRequestOutlineView }.first)
      #expect(outline.numberOfRows == 1)
      let disclosure = outline.frameOfOutlineCell(atRow: 0)
      try screen.click(
        outline.convert(CGPoint(x: disclosure.midX, y: disclosure.midY), to: screen.host))
      #expect(outline.numberOfRows == 3)
      let lint = try #require(
        outline.view(atColumn: 0, row: 1, makeIfNecessary: true) as? CheckOutlineCell)
      let unavailable = try #require(
        outline.view(atColumn: 0, row: 2, makeIfNecessary: true) as? CheckOutlineCell)
      #expect(lint.accessibilityURL() == run && unavailable.accessibilityURL() == nil)
      #expect(lint.accessibilityLabel() == "lint" && unavailable.accessibilityLabel() == "test")
      #expect(!unavailable.isAccessibilityEnabled() && !unavailable.accessibilityPerformPress())
      try screen.click(lint.convert(CGPoint(x: 4, y: lint.bounds.midY), to: screen.host))
      #expect(spy.opened == [run])
    }

    @Test("Each bucket has its own symbol, and problems don't look like passes")
    func buckets() {
      let symbols = PullRequestCheckGroup.Bucket.allCases.map(PullRequestChecksSection.symbol)
      #expect(Set(symbols).count == symbols.count)
      #expect(PullRequestChecksSection.color(.passed) != PullRequestChecksSection.color(.failed))
      #expect(PullRequestChecksSection.color(.pending) != PullRequestChecksSection.color(.passed))
      #expect(
        PullRequestChecksSection.color(.cancelled) == PullRequestChecksSection.color(.skipped))
    }

    @Test("Auto-merge explains itself and can be turned off")
    func autoMerge() throws {
      let spy = PullRequestSpy()
      let screen = summary({ $0.merge = .autoMerge }, spy: spy)
      defer { screen.close() }
      #expect(
        try screen.shows(
          "This pull request will merge automatically when all requirements are met."))
      try screen.clickControl(at: 0)
      #expect(spy.calls == ["disable auto-merge"])
    }

    @Test("Disable Auto-Merge is gone without the action, and off while busy")
    func autoMergeLimits() {
      let spy = PullRequestSpy()
      let without = summary(
        { $0.merge = .autoMerge }, spy: spy, extras: { $0.actions.disableAutoMerge = nil })
      defer { without.close() }
      #expect(without.controlFrames.isEmpty)
      let busy = summary({ $0.merge = .autoMerge }, spy: spy, extras: { $0.isBusy = true })
      defer { busy.close() }
      #expect(busy.controlFrames.isEmpty)
    }

    @Test("While checking it shows a spinner and why; nothing can be clicked")
    func checking() throws {
      let screen = summary({ $0.merge = .checking("Checking mergeability") }, spy: PullRequestSpy())
      defer { screen.close() }
      #expect(try screen.shows("Checking mergeability"))
      #expect(screen.allViews.contains { $0 is NSProgressIndicator })
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("Blocked explains why, and Merge can't be clicked")
    func blocked() throws {
      let screen = summary({ $0.merge = .blocked("Needs a review") }, spy: PullRequestSpy())
      defer { screen.close() }
      #expect(try screen.shows("Needs a review"))
      #expect(try screen.shows("Merge\u{2026}"))
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("Ready has a hint when there is one; busy or no action turns Merge off")
    func readyLimits() throws {
      let spy = PullRequestSpy()
      let hinted = summary({ $0.merge = .ready("Squash only") }, spy: spy)
      defer { hinted.close() }
      #expect(try hinted.shows("Squash only"))
      #expect(hinted.controlFrames.count == 1)

      let busy = summary({ $0.merge = .ready(nil) }, spy: spy, extras: { $0.isBusy = true })
      defer { busy.close() }
      #expect(busy.controlFrames.isEmpty)

      let without = summary(
        { $0.merge = .ready(nil) }, spy: spy, extras: { $0.actions.merge = nil })
      defer { without.close() }
      #expect(without.controlFrames.isEmpty)
    }

    @Test("Merge reads the methods, asks which, and merges with the one chosen")
    func merging() throws {
      let spy = PullRequestSpy()
      let screen = summary(
        { $0.merge = .ready(nil) }, spy: spy, extras: { $0.mergeMethods = methods })
      defer { screen.close() }
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.clickControl(at: 0)
      screen.settle(0.1)
      #expect(SystemSideEffects.record.alertMessages == ["Merge pull request #7?"])
      #expect(spy.calls == ["load methods", "merge merge"])
    }

    @Test("Cancelling the question merges nothing")
    func cancelMerge() throws {
      let spy = PullRequestSpy()
      let screen = summary(
        { $0.merge = .ready(nil) }, spy: spy, extras: { $0.mergeMethods = methods })
      defer { screen.close() }
      SystemSideEffects.answer(alert: .alertThirdButtonReturn)
      try screen.clickControl(at: 0)
      screen.settle(0.1)
      #expect(spy.calls == ["load methods"])
    }

    @Test("While the methods load it spins and asks nothing; a failed read says why")
    func methodStates() throws {
      let spy = PullRequestSpy()
      let loading = summary(
        { $0.merge = .ready(nil) }, spy: spy, extras: { $0.mergeMethods = .loading })
      defer { loading.close() }
      try loading.clickControl(at: 0)
      #expect(loading.allViews.contains { $0 is NSProgressIndicator })
      #expect(SystemSideEffects.record.alertMessages.isEmpty)

      let failed = summary(
        { $0.merge = .ready(nil) }, spy: spy, extras: { $0.mergeMethods = .failed("no") })
      defer { failed.close() }
      #expect(try !failed.shows("no"))
      try failed.clickControl(at: 0)
      #expect(try failed.shows("no"))
      #expect(SystemSideEffects.record.alertMessages.isEmpty)
    }
  }

  @Suite("Inspector: a pull request's people and labels", .serialized)
  @MainActor
  struct InspectorPullRequestPeopleTests {
    private let sam = PullRequestChip(
      id: "sam", title: "sam", detail: "Approved", systemImage: "checkmark.circle")
    private let bug = PullRequestChip(id: "bug", title: "bug", color: 0xD7_3A_4A)

    @Test("Both sections show side by side when they fit, and say when they're empty")
    func emptySections() throws {
      let screen = summary(
        {
          $0.showsReviewers = true
          $0.showsLabels = true
        }, spy: PullRequestSpy())
      defer { screen.close() }
      for line in ["REVIEWERS", "No reviewers assigned.", "LABELS", "None yet"] {
        #expect(try screen.shows(line))
      }
      // Nothing is editable here.
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("A reviewer shows their state, and a label its name")
    func filled() throws {
      let screen = summary(
        {
          $0.showsReviewers = true
          $0.reviewers = [sam, PullRequestChip(id: "kim", title: "kim")]
          $0.showsLabels = true
          $0.labels = [bug, PullRequestChip(id: "plain", title: "plain", detail: "No color")]
        }, spy: PullRequestSpy())
      defer { screen.close() }
      for line in ["sam", "Approved", "kim", "bug", "plain"] {
        #expect(try screen.shows(line))
      }
      #expect(try !screen.shows("No reviewers assigned."))
      #expect(try !screen.shows("None yet"))
    }

    @Test("Plus reads the choices for each section")
    func plusButtons() throws {
      let spy = PullRequestSpy()
      let screen = summary(
        {
          $0.showsReviewers = true
          $0.canEditReviewers = true
          $0.showsLabels = true
          $0.canEditLabels = true
        }, spy: spy)
      defer { screen.close() }
      #expect(screen.controlFrames.count == 2)
      try screen.clickControl(at: 0)
      try screen.clickControl(at: 1)
      #expect(spy.calls == ["load reviewers", "load labels"])
    }

    @Test("A pending request can be withdrawn from its row, and a review re-requested")
    func withdraw() throws {
      let spy = PullRequestSpy()
      let section = PullRequestReviewersSection(
        reviewers: [sam], requested: ["sam"], editable: true, extras: spy.extras)
      let screen = OffscreenWindow(section.makeView(in: .init()), width: 400, height: 200)
      defer { screen.close() }
      let rowMiddle = try chipCenter(in: screen, x: 30)
      let menu = try #require(try screen.contextMenu(at: rowMiddle))
      #expect(menu.titles == ["Withdraw Review Request"])
      try screen.choose("Withdraw Review Request", in: menu)
      #expect(spy.calls == ["reviewer sam false"])

      let reviewed = OffscreenWindow(
        PullRequestReviewersSection(reviewers: [sam], editable: true, extras: spy.extras).makeView(
          in: .init()),
        width: 400, height: 200)
      defer { reviewed.close() }
      // The plus, then the row's re-request button.
      try reviewed.clickControl(at: reviewed.controlFrames.count - 1)
      #expect(spy.calls == ["reviewer sam false", "reviewer sam true"])
    }

    @Test("A label can be removed from its chip, when editable")
    func removeLabel() throws {
      let spy = PullRequestSpy()
      let section = PullRequestLabelsSection(labels: [bug], editable: true, extras: spy.extras)
      let screen = OffscreenWindow(section.makeView(in: .init()), width: 400, height: 200)
      defer { screen.close() }
      let chip = try chipCenter(in: screen)
      let menu = try #require(try screen.contextMenu(at: chip))
      #expect(menu.titles == ["Remove Label"])
      try screen.choose("Remove Label", in: menu)
      #expect(spy.calls == ["label bug false"])
    }

    @Test("Without edit rights, no plus and an empty menu")
    func notEditable() throws {
      let spy = PullRequestSpy()
      let labels = OffscreenWindow(
        PullRequestLabelsSection(labels: [bug], editable: false, extras: spy.extras).makeView(
          in: .init()),
        width: 400, height: 200)
      defer { labels.close() }
      #expect(labels.controlFrames.isEmpty)
      let chip = try chipCenter(in: labels)
      #expect(try labels.contextMenu(at: chip)?.titles.isEmpty != false)

      let noAction = OffscreenWindow(
        PullRequestReviewersSection(
          reviewers: [sam], editable: true, extras: PullRequestPanelExtras()
        ).makeView(in: .init()),
        width: 400, height: 200)
      defer { noAction.close() }
      #expect(noAction.controlFrames.isEmpty)
    }

    /// A chip sits at the section's leading edge, below its heading, in the window's middle.
    private func chipCenter(in screen: OffscreenWindow<NSView>, x left: CGFloat = 20) throws
      -> CGPoint
    {
      CGPoint(x: left, y: screen.host.frame.midY + 10)
    }

    @Test("The choice list spins until it's read, and says when the read failed")
    func choicesStates() throws {
      func list(_ choices: PullRequestChoices) -> OffscreenWindow<NSView> {
        OffscreenWindow(
          PullRequestChoiceList(title: "Labels", choices: choices, selected: []) { _, _ in }
            .makeView(in: .init()),
          width: 300, height: 340)
      }
      let idle = list(.idle)
      defer { idle.close() }
      #expect(idle.allViews.contains { $0 is NSProgressIndicator })
      #expect(try idle.shows("Labels"))
      let loading = list(.loading)
      defer { loading.close() }
      #expect(loading.allViews.contains { $0 is NSProgressIndicator })
      let failed = list(.failed("boom"))
      defer { failed.close() }
      #expect(try failed.shows("boom"))
      // The provider had more labels than were read.
      let truncated = OffscreenWindow(
        PullRequestChoiceList(
          title: "Labels", choices: .loaded([PullRequestChip(id: "bug", title: "bug")]),
          selected: [], toggle: { _, _ in }, truncatedNoun: "labels"
        ).makeView(in: .init()),
        width: 300, height: 340)
      defer { truncated.close() }
      #expect(try truncated.shows("Showing the first 1 labels."))
    }

    @Test("Choices filter by name or detail, and toggling one reports it")
    func choices() throws {
      var toggled: [String] = []
      let list = PullRequestChoiceList(
        title: "Reviewers",
        choices: .loaded([
          PullRequestChip(id: "sam", title: "Sam", detail: "Maintainer"),
          PullRequestChip(id: "kim", title: "Kim"),
        ]),
        selected: ["sam"], toggle: { toggled.append("\($0) \($1)") })
      let screen = OffscreenWindow(list.makeView(in: .init()), width: 300, height: 340)
      defer { screen.close() }
      #expect(try screen.shows("Sam"))
      #expect(try screen.shows("Maintainer"))
      #expect(try screen.shows("Kim"))
      // The filter's own search and clear buttons are not choices.
      let filter = screen.allViews.compactMap { $0 as? NSSearchField }
      let checkboxes = screen.allViews.compactMap { $0 as? NSButton }
        .filter { $0.frame.width > 0 }
        .filter { button in !filter.contains { button.isDescendant(of: $0) } }
      #expect(checkboxes.count == 2)
      #expect(checkboxes.map(\.state).sorted { $0.rawValue < $1.rawValue } == [.off, .on])
      for checkbox in checkboxes { try screen.click(checkbox) }
      #expect(Set(toggled) == ["sam false", "kim true"])

      try screen.typeIntoField("MAINT")
      #expect(try screen.shows("Sam"))
      #expect(try !screen.shows("Kim"))
      try screen.typeIntoField("nobody")
      #expect(try !screen.shows("Sam"))
    }
  }
#endif
