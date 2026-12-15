#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite("Native pull request choices", .serialized)
  struct MacPullRequestChoiceTests {
    struct Contents {
      let model: EditedValue<[PullRequestChip]>
      let selected: EditedValue<Set<String>>
      let calls: EditedValue<[String]>
      var picker: PullRequestReviewerPicker {
        PullRequestReviewerPicker(
          choices: .loaded(model.value), requested: selected.value,
          author: "Person 0", truncated: true,
          toggle: { id, add in calls.value.append("\(id) \(add)") })
      }
    }

    @Test("Reviewer controls reuse the right provider ID after scrolling and reordering")
    func scrollAndRefresh() async throws {
      let choices =
        (0..<160).map { index in
          PullRequestChip(
            id: "user:person-\(index)", title: "Person \(index)", detail: "Contributor")
        } + [PullRequestChip(id: "team:ui", title: "Interface", detail: "Team owning the UI")]
      let model = EditedValue(choices)
      let selected = EditedValue(Set(["team:ui"]))
      let calls = EditedValue([String]())
      let source = Contents(model: model, selected: selected, calls: calls)
      let host = source.picker.makeView(in: .init())
      let screen = OffscreenWindow(host, width: 310, height: 345)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(
        screen.allViews.compactMap { $0 as? MacPullRequestChoiceTable }.first)
      #expect(table.numberOfRows == 162)
      #expect(screen.allViews.compactMap { $0 as? MacPullRequestChoiceCell }.count < 24)
      let last = table.numberOfRows - 1
      table.scrollRowToVisible(last)
      table.selectRowIndexes(IndexSet(integer: last), byExtendingSelection: false)
      await screen.settleTasks()
      let cell = try #require(
        table.view(atColumn: 0, row: last, makeIfNecessary: false) as? MacPullRequestChoiceCell)
      #expect(cell.check.state == .on)
      #expect(screen.window.makeFirstResponder(table))
      try screen.press(keyCode: 49, characters: " ")
      #expect(calls.value == ["team:ui false"])
      selected.value = []
      host.show(source.picker, in: .init())
      await screen.settleTasks()
      #expect(cell.check.state == .off)
      #expect(screen.window.makeFirstResponder(cell.check))
      model.value.append(.init(id: "user:added", title: "Added reviewer"))
      host.show(source.picker, in: .init())
      await screen.settleTasks()
      let movedRow = table.numberOfRows - 1
      let moved = try #require(
        table.view(atColumn: 0, row: movedRow, makeIfNecessary: false) as? MacPullRequestChoiceCell)
      #expect(table.selectedRow == movedRow)
      #expect(screen.window.firstResponder === moved.check)
      #expect(moved.check.accessibilityLabel() == "Interface, Team owning the UI")
      try screen.withAccessibilityTree {
        let element = try screen.accessibilityElement("pr-choice-team:ui")
        let control = try #require(element as? any NSAccessibilityProtocol)
        #expect(control.accessibilityRole() == .checkBox)
        #expect(control.accessibilityValue() as? Bool == false)
        #expect(control.accessibilityPerformPress())
      }
      #expect(calls.value.last == "team:ui true")
    }

    @Test("A typed team can be requested through the picker checkbox")
    func typedTeam() async throws {
      let calls = EditedValue([String]())
      let screen = OffscreenWindow(
        Contents(model: EditedValue([]), selected: EditedValue([]), calls: calls).picker.makeView(
          in: .init()), width: 310,
        height: 345)
      defer { screen.close() }
      await screen.settleTasks()
      try screen.typeIntoField("org/n")
      await screen.settleTasks()
      let typed = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "pr-reviewer-typed"
        })
      try screen.type("ew-team")
      await screen.settleTasks()
      #expect(typed.accessibilityLabel() == "Request review from Team new-team")
      try screen.click(typed)
      #expect(calls.value.last == "team:new-team true")
    }

    @Test("Long choice details wrap in narrow right-to-left layouts")
    func choiceGeometry() {
      let model = RequestChoiceRow.choice(
        .init(
          id: "ui", title: "Client interface",
          detail: "Review interface changes for the desktop and phone clients."))
      let style = MacChoiceStyle(bodySize: 13, captionSize: 11, rtl: false, failure: .systemRed)
      let mirrored = MacChoiceStyle(bodySize: 13, captionSize: 11, rtl: true, failure: .systemRed)
      let wide = style.geometry(for: model, width: 320)
      let narrow = style.geometry(for: model, width: 150)
      let rtl = mirrored.geometry(for: model, width: 150)
      #expect(narrow.height > wide.height)
      #expect(narrow.detail.minY >= narrow.title.maxY && narrow.detail.maxY <= narrow.height)
      #expect(rtl.check.minX == 150 - narrow.check.maxX)
      #expect(rtl.title.minX == 150 - narrow.title.maxX)
    }
  }
#endif
