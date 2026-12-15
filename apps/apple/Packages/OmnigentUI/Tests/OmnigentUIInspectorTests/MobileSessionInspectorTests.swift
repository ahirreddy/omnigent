#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor @Suite("Mobile session Info", .serialized)
  struct MobileSessionInspectorTests {
    @Test("Usage, plan and presence retain their own rows even with repeated display text")
    func sections() {
      let state = ConversationViewState(
        header: SessionHeader(id: "parent", title: "Session"),
        sections: [
          EventSection(
            id: "presence", title: "", summary: "",
            details: [
              DetailSection(id: "one", title: "Reader", text: "Idle")
            ]),
          EventSection(
            id: "todos", title: "", summary: "",
            details: [
              DetailSection(id: "one", title: "Completed: Review", text: "Review")
            ]),
          EventSection(
            id: "usage", title: "", summary: "",
            details: [
              DetailSection(id: "context_tokens", title: "", text: "90"),
              DetailSection(id: "context_window", title: "", text: "100"),
              DetailSection(id: "usage_by_model", title: "", text: "model: 10\nmodel: 10"),
            ]),
        ])
      let rows = MobileSessionRows(SessionInspectorSections(state), expanded: [], canOpen: false)
      #expect(rows.snapshot.sectionIdentifiers == [.session, .usage, .plan, .viewers])
      #expect(
        rows.snapshot.itemIdentifiers(inSection: .usage) == [.progress, .model(0), .model(1)])
      #expect(rows.content[.progress] == .progress(0.9, "90 of 100 context tokens"))
      #expect(
        rows.content[.todo("one")] == .todo(.init(id: "one", state: .completed, text: "Review")))
      #expect(
        rows.content[.viewer("one")] == .viewer(.init(id: "one", name: "Reader", isIdle: true)))
    }

    @Test("Info uses one scrolling table and keeps the path action on reused file rows")
    func changedFiles() async throws {
      let files = (0..<180).map { index in
        DetailSection(id: "file-\(index)", title: "src/part\(index).swift", text: "modified")
      }
      let state = ConversationViewState(
        header: SessionHeader(id: "parent", title: "Session"),
        sections: [
          EventSection(id: "files-a", title: "Files", summary: "180 files", details: files)
        ])
      let screen = try InProcessWindow(
        view: SessionInspectorView(state: state).makeView(), width: 320, height: 620)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(
        screen.views(UITableView.self).first { $0.delegate is MobileSessionInspectorController })
      #expect(table.accessibilityIdentifier == "session-inspector")
      #expect(table.numberOfRows(inSection: 0) == 2)
      #expect(table.numberOfRows(inSection: 1) == 180)
      #expect(table.dataSource?.tableView?(table, titleForFooterInSection: 1) == "180 files")
      #expect(table.visibleCells.count < files.count / 2)
      let last = IndexPath(row: 179, section: 1)
      table.scrollToRow(at: last, at: .bottom, animated: false)
      await screen.settle()
      let cell = try #require(table.cellForRow(at: last))
      #expect(cell.accessibilityLabel == "src/part179.swift, modified")
      #expect(cell.accessibilityCustomActions?.map(\.name) == ["Copy Path"])
      #expect(
        table.delegate?.tableView?(table, contextMenuConfigurationForRowAt: last, point: .zero)
          != nil)
    }

    @Test(
      "A live update keeps text selection and the copy control and uses the new child destination")
    func updates() async throws {
      let controller = MobileSessionInspectorController(style: .insetGrouped)
      let window = try InProcessWindow(controller: controller)
      defer { window.close() }
      var state = ConversationViewState(
        header: SessionHeader(id: "parent", title: "Session", failureMessage: "Keep the selection"),
        sections: [EventSection(id: "child-a", title: "Tester", summary: "Starting")])
      var opened: [String] = []
      var environment = NativeViewContext()
      environment.conversationActions.openSession = { opened.append($0) }
      controller.update(SessionInspectorSections(state), environment: environment)
      await window.settle()
      let table = try #require(controller.tableView)
      let child = IndexPath(row: 0, section: 1)
      #expect(!controller.tableView(table, shouldHighlightRowAt: child))
      let copy = try #require(window.views(MobileToolCopyButton.self).first)
      #expect(copy.accessibilityLabel == "Copy session ID")
      let text = try #require(
        window.views(UITextView.self).first { $0.text == "Keep the selection" })
      #expect(text.isSelectable && !text.isEditable)
      text.selectedRange = NSRange(location: 5, length: 3)
      state.header.status = .running
      state.sections[0].sessionId = "child"
      state.sections[0].summary = "Ready"
      controller.update(SessionInspectorSections(state), environment: environment)
      await window.settle()
      #expect(window.views(MobileToolCopyButton.self).first === copy)
      #expect(text.window != nil && text.selectedRange == NSRange(location: 5, length: 3))
      let status = table.cellForRow(at: IndexPath(row: 0, section: 0))
      #expect(
        (status?.contentConfiguration as? UIListContentConfiguration)?.secondaryText == "Running")
      #expect(controller.tableView(table, shouldHighlightRowAt: child))
      controller.tableView(table, didSelectRowAt: child)
      #expect(opened == ["child"])
    }

    @Test("Lifecycle and resources with the same IDs disclose independently")
    func lifecycle() throws {
      let detail = DetailSection(id: "body", title: "Output", text: "Value")
      let state = ConversationViewState(
        header: SessionHeader(id: "parent", title: "Session"),
        rows: [
          Row(
            id: "first", role: .tool, activity: Activity(kind: .resource, title: "Ready"),
            isActivityOnly: true),
          Row(
            id: "shared", role: .tool,
            activity: Activity(
              kind: .clientTask, title: "Recorded", status: "completed", details: [detail]),
            isActivityOnly: true),
        ],
        sections: [EventSection(id: "shared", title: "Extra", summary: "", details: [detail])])
      let sections = SessionInspectorSections(state)
      let closed = MobileSessionRows(
        sections, expanded: [.history, .resource("shared")], canOpen: false)
      #expect(
        closed.snapshot.itemIdentifiers(inSection: .lifecycle) == [
          .history, .activity("shared"), .activity("first"),
        ])
      #expect(closed.content[.activity("first")]?.selectable == false)
      let open = MobileSessionRows(
        sections, expanded: [.history, .resource("shared"), .activity("shared")], canOpen: false)
      #expect(open.snapshot.itemIdentifiers(inSection: .other).count == 2)
      let items = open.snapshot.itemIdentifiers(inSection: .lifecycle)
      #expect(items.count == 4)
      guard case .resource(let value, true) = open.content[.activity("shared")] else {
        Issue.record("Missing recorded activity")
        return
      }
      #expect(value.section.summary.contains("Nothing runs on this device."))
      #expect(value.activitySymbol == ActivityKind.clientTask.systemImage)
      let key = try #require(items.dropFirst(2).first)
      guard case .activityDetail = key else {
        Issue.record("Activity did not retain its own detail identity")
        return
      }
    }

    @Test("Disclosure survives a status change but starts closed in a different session")
    func disclosure() async throws {
      var state = ConversationViewState(
        header: SessionHeader(id: "first", title: "Session"),
        rows: [
          Row(
            id: "start", role: .tool, activity: Activity(kind: .command, title: "Started"),
            isActivityOnly: true),
          Row(id: "message", role: .user, text: "Hi"),
        ],
        sections: [
          EventSection(
            id: "custom", title: "Extra", summary: "Details",
            details: [
              DetailSection(id: "item", title: "Title", text: "Value")
            ])
        ])
      let controller = MobileSessionInspectorController(style: .insetGrouped)
      let window = try InProcessWindow(controller: controller)
      defer { window.close() }
      func update() {
        controller.update(SessionInspectorSections(state), environment: NativeViewContext())
      }
      update()
      await window.settle()
      let table = try #require(controller.tableView)
      for section in [1, 2] {
        #expect(table.numberOfRows(inSection: section) == 1)
        controller.tableView(table, didSelectRowAt: IndexPath(row: 0, section: section))
        await window.settle()
      }
      let detail = try #require(window.views(MobileToolDetailSection.self).first)
      #expect(detail.accessibilityIdentifier == "activity-detail-custom-item")
      let text = try #require(window.views(UITextView.self).first { $0.text == "Value" })
      #expect(text.isSelectable && !text.isEditable)
      let copy = try #require(
        window.views(MobileToolCopyButton.self).first { $0.isDescendant(of: detail) })
      #expect(copy.accessibilityLabel == "Copy Title")
      state.header.status = .running
      state.sections[0].details[0].text = "Updated"
      update()
      await window.settle()
      #expect(copy.window != nil && text.text == "Updated")
      for section in [1, 2] { #expect(table.numberOfRows(inSection: section) == 2) }
      state.header.id = "second"
      update()
      await window.settle()
      for section in [1, 2] { #expect(table.numberOfRows(inSection: section) == 1) }
    }

    @Test(
      "An expanded resource shares code controls, selection and patch rendering with the transcript"
    )
    func resourceCode() async throws {
      let code = String(repeating: "a line of text ", count: 10)
      let state = ConversationViewState(
        header: SessionHeader(id: "session", title: "Session"),
        sections: [
          EventSection(
            id: "resource-notes", title: "Notes", summary: "",
            details: [
              DetailSection(id: "code", title: "Example", text: code, isCode: true),
              DetailSection(
                id: "diff", title: "Changes", text: "@@ -1 +1 @@\n-old\n+new", isCode: true),
            ])
        ])
      let controller = MobileSessionInspectorController(style: .insetGrouped)
      let window = try InProcessWindow(controller: controller, width: 390, height: 1_100)
      defer { window.close() }
      var wraps = true
      func update() {
        controller.update(
          SessionInspectorSections(state), environment: NativeViewContext(), wrapsCode: wraps
        ) {
          wraps = $0
        }
      }
      update()
      let table = try #require(controller.tableView)
      controller.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
      await window.settle()
      #expect(table.numberOfRows(inSection: 1) == 3)
      #expect(window.views(MobileToolDiffPanel.self).count == 1)
      let panel = try #require(window.views(MobileBoundedCodeBlock.Panel.self).first)
      let controls = try #require(window.views(MessageTextCodeControls.self).first)
      #expect(panel.text.text == code)
      panel.text.selectedRange = NSRange(location: 2, length: 4)
      controls.wrapButton.sendActions(for: .primaryActionTriggered)
      #expect(!wraps)
      update()
      await window.settle()
      #expect(!controls.wrapButton.accessibilityTraits.contains(.selected))
      #expect(panel.text.selectedRange == NSRange(location: 2, length: 4))
      #expect(panel.sideways.contentSize.width > panel.sideways.bounds.width)
    }

    @Test("A large resource keeps duplicate detail identifiers distinct and reports the remainder")
    func boundedDetails() {
      let limit = DetailSectionsView.defaultLimit
      let section = EventSection(
        id: "resource-a", title: "Resource", summary: "",
        details: Array(
          repeating: DetailSection(id: "part", title: "Item", text: "Value"), count: limit + 2))
      let state = ConversationViewState(
        header: SessionHeader(id: "session", title: "Session"), sections: [section])
      let rows = MobileSessionRows(
        SessionInspectorSections(state), expanded: [.resource(section.id)], canOpen: false)
      #expect(rows.snapshot.numberOfItems(inSection: .environment) == limit + 2)
      #expect(rows.content[.detail(parent: section.id, id: .remainder)] == .detail(.remainder(2)))
    }
  }
#endif
