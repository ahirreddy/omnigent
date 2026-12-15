#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Policies, clicked", .serialized)
  @MainActor
  struct SettingsPoliciesTests {
    private let log = ActionLog()
    private let store: UserDefaults

    init() throws {
      store = try #require(UserDefaults(suiteName: "settings-policies-\(UUID())"))
    }

    private func actions(adds: Bool = true) -> ServerSettingsActions {
      var actions = ServerSettingsActions()
      let log = log
      actions.addPolicy = { template, name, values in
        let sorted = values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        log.record("add \(template.id) [\(name)] \(sorted)")
        return adds
      }
      actions.setPolicyEnabled = { log.record("enabled \($0.id) \($1)") }
      actions.deletePolicy = { log.record("delete \($0.id)") }
      return actions
    }

    private var template: PolicyTemplate {
      PolicyTemplate(
        id: "budget", name: "Budget", detail: "Limits spend", suggestedName: "budget-1",
        params: [PolicyTemplate.Param(id: "limit", kind: .text, defaultValue: "10")])
    }

    @Test("the switch and Delete act on that policy, and Delete asks first")
    func rows() throws {
      let rows = [
        ServerSettingRow(id: "p1", name: "One", detail: "First"),
        ServerSettingRow(id: "p2", name: "Managed", isReadOnly: true),
      ]
      let actions = actions()
      SystemSideEffects.reset()
      let host = NativeSlot(frame: .zero)
      let pane = PoliciesPane(policies: rows, actions: actions)
      host.content = pane.makeView(in: NativeViewContext(view: host))
      let screen = OffscreenWindow(host, width: 800, height: 600)
      defer { screen.close() }
      #expect(try screen.shows("From the server's config file"))
      let toggles = screen.allViews.compactMap { $0 as? NSSwitch }
      let personal = try #require(toggles.first { $0.accessibilityLabel() == "One" })
      let managed = try #require(toggles.first { $0.accessibilityLabel() == "Managed" })
      try screen.click(personal)
      #expect(log.entries == ["enabled p1 false"])
      try screen.click(managed)
      #expect(log.entries.count == 1, "a managed policy can't change")
      let delete = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityLabel() == "Delete One"
        })
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try screen.click(delete)
      #expect(SystemSideEffects.record.alertMessages == ["Remove One?"])
      #expect(log.entries.count == 1)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.click(delete)
      #expect(log.entries.last == "delete p1")
    }

    @Test("no policies says so")
    func none() throws {
      let screen = OffscreenWindow(
        PoliciesPane(policies: [], actions: ServerSettingsActions()).makeView(in: .init()),
        width: 800, height: 600)
      defer { screen.close() }
      #expect(try screen.shows("No default policies."))
      #expect(screen.controlFrames.isEmpty)
    }

    private func addSheet(
      templates: [PolicyTemplate], adds: Bool = true, errorMessage: String? = nil
    ) throws -> OffscreenWindow<NSView> {
      let actions = actions(adds: adds)
      let screen = settingsForm(store: store) {
        PoliciesPane(
          policies: [], templates: templates, actions: actions, errorMessage: errorMessage)
      }
      try screen.clickControl(at: 0)
      try #require(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      return screen
    }

    /// In the sheet: a template's row is the first plain button; Cancel and Add end the footer.
    private func chooseFirst<Content>(_ screen: OffscreenWindow<Content>) throws {
      try screen.clickButton(at: 0)
      screen.settle(0.2)
    }

    @Test("choosing a template fills its suggested name and defaults, and Add sends them")
    func add() async throws {
      let screen = try addSheet(templates: [template])
      defer { screen.close() }
      try chooseFirst(screen)
      let name = try #require(screen.textFields.first)
      #expect(name.stringValue == "budget-1")
      let limit = try #require(screen.textFields.last)
      #expect(limit.stringValue == "10")
      try screen.replaceText(in: limit, with: "25")
      // Change Policy, Cancel, Add.
      try screen.clickButton(at: 2)
      try await screen.letTasksRun()
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      #expect(log.entries == [#"add budget [budget-1] ["limit=25"]"#])
    }

    @Test("a policy can't be added with a blank name, and spaces aren't a name")
    func blankName() async throws {
      let screen = try addSheet(templates: [template])
      defer { screen.close() }
      try chooseFirst(screen)
      let name = try #require(screen.textFields.first)
      try screen.replaceText(in: name, with: "   ")
      // Change Policy, Cancel: Add is off.
      #expect(screen.buttonFrames.count == 2)
      try screen.replaceText(in: name, with: " kept ")
      try screen.clickButton(at: 2)
      try await screen.letTasksRun()
      #expect(log.entries.first?.contains("[kept]") == true, "\(log.entries)")
    }

    @Test("a refused policy stays open and always says something")
    func refused() async throws {
      let screen = try addSheet(templates: [template], adds: false)
      defer { screen.close() }
      try chooseFirst(screen)
      try screen.clickButton(at: 2)
      try await screen.letTasksRun()
      #expect(screen.window.attachedSheet != nil)
      #expect(log.entries.count == 1)
      #expect(try screen.shows("The policy could not be added."))
      let explained = try addSheet(templates: [template], adds: false, errorMessage: "Duplicate")
      defer { explained.close() }
      try chooseFirst(explained)
      try explained.clickButton(at: 2)
      try await explained.letTasksRun()
      #expect(try explained.shows("Duplicate"))
    }

    @Test("Change Policy goes back to the list, and the filter narrows it")
    func changeAndFilter() throws {
      let other = PolicyTemplate(
        id: "other", name: "Other", detail: "", suggestedName: "other-1", params: [])
      let screen = try addSheet(templates: [template, other])
      defer { screen.close() }
      let filter = try #require(screen.textFields.first)
      // Two template rows, then Cancel; Add is off.
      #expect(screen.buttonFrames.count == 3)
      try screen.replaceText(in: filter, with: "Bud")
      #expect(screen.buttonFrames.count == 2)
      try screen.replaceText(in: filter, with: "nothing")
      #expect(screen.buttonFrames.count == 1)
      #expect(try screen.shows("No policies match your filter."))
      try screen.replaceText(in: filter, with: "")
      try chooseFirst(screen)
      try screen.clickButton(at: 0)
      screen.settle(0.2)
      #expect(try screen.shows("Other"), "the whole list is back")
      #expect(try !screen.shows("Limits spend") == false)
    }

    @Test("every kind of parameter has its control and writes its value")
    func parameterKinds() async throws {
      typealias Param = PolicyTemplate.Param
      let template = PolicyTemplate(
        id: "kinds", name: "Kinds", detail: "", suggestedName: "kinds-1",
        params: [
          Param(id: "flag", kind: .boolean, detail: "A switch", defaultValue: "false"),
          Param(id: "pick", kind: .choice, defaultValue: "", options: ["x", "y"]),
          Param(id: "many", kind: .multiChoice, defaultValue: "", options: ["m", "n"]),
          Param(id: "list", kind: .list, defaultValue: ""),
          Param(id: "object", kind: .object, defaultValue: ""),
          Param(id: "count", kind: .integer, defaultValue: "1"),
        ])
      let screen = try addSheet(templates: [template])
      defer { screen.close() }
      try chooseFirst(screen)
      let toggles = screen.switches
      #expect(toggles.count == 3, "flag, m and n")
      try screen.set(toggles[0], isOn: true)
      try screen.set(toggles[2], isOn: true)
      try screen.set(toggles[1], isOn: true)
      try screen.set(toggles[2], isOn: false)
      try screen.choose("y", inPopUp: try #require(screen.popUps.first))
      let object = try #require(
        screen.textFields.first { $0.placeholderString == "JSON object" })
      try screen.replaceText(in: object, with: #"{"k":1}"#)
      let list = try #require(
        screen.textFields.first { $0.placeholderString == "Comma-separated" })
      try screen.replaceText(in: list, with: "a, b")
      try screen.clickButton(at: 2)
      try await screen.letTasksRun()
      let sent = try #require(log.entries.first)
      #expect(sent.contains("flag=true"), "\(sent)")
      #expect(sent.contains("many=m"), "\(sent)")
      #expect(sent.contains("pick=y"), "\(sent)")
      #expect(sent.contains(#""list=a, b""#), "\(sent)")
      #expect(sent.contains(#"object={\"k\":1}"#), "\(sent)")
    }

    @Test("Cancel, by its button or Escape, closes the sheet and adds nothing")
    func cancels() async throws {
      let clicked = try addSheet(templates: [template])
      defer { clicked.close() }
      try chooseFirst(clicked)
      // Change Policy, Cancel, Add.
      try clicked.clickButton(at: 1)
      #expect(MainLoop.settle(until: { clicked.window.attachedSheet == nil }))
      let escaped = try addSheet(templates: [template])
      defer { escaped.close() }
      try chooseFirst(escaped)
      _ = escaped.activeWindow.makeFirstResponder(nil)
      try escaped.press(keyCode: 53, characters: "\u{1B}")
      #expect(MainLoop.settle(until: { escaped.window.attachedSheet == nil }))
      try await escaped.letTasksRun()
      #expect(log.entries.isEmpty)
    }

    @Test("Return adds the chosen policy, and does nothing before one is chosen")
    func returnAdds() async throws {
      let screen = try addSheet(templates: [template])
      defer { screen.close() }
      // Each press is with no field focused, so the key goes to the sheet's default button.
      _ = screen.activeWindow.makeFirstResponder(nil)
      try screen.press(keyCode: 36, characters: "\r")
      try await screen.letTasksRun()
      #expect(log.entries.isEmpty, "no policy chosen yet")
      #expect(screen.window.attachedSheet != nil)
      try chooseFirst(screen)
      _ = screen.activeWindow.makeFirstResponder(nil)
      try screen.press(keyCode: 36, characters: "\r")
      try await screen.letTasksRun()
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      #expect(log.entries == [#"add budget [budget-1] ["limit=10"]"#])
    }

    @Test("no templates yet says Loading; a template repeated by the registry doesn't crash")
    func loadingAndRepeats() throws {
      let loading = try addSheet(templates: [])
      defer { loading.close() }
      #expect(try loading.shows("Loading policies\u{2026}"))
      let repeated = PolicyTemplate(
        id: "r", name: "R", detail: "", suggestedName: "r-1",
        params: [
          PolicyTemplate.Param(id: "same", kind: .text, defaultValue: "first"),
          PolicyTemplate.Param(id: "same", kind: .text, defaultValue: "second"),
        ])
      let screen = try addSheet(templates: [repeated])
      defer { screen.close() }
      try chooseFirst(screen)
      #expect(screen.textFields.last?.stringValue == "first")
    }
  }

  extension SettingsPoliciesTests {
    @Test("Recycled policy controls keep their focus and recheck permissions after a refresh")
    func refreshedRows() throws {
      var rows = (0..<400).map { ServerSettingRow(id: "\($0)", name: "Policy \($0)") }
      var pending: PolicyRemoval?
      func list() -> MacPolicyTable {
        MacPolicyTable(
          rows: rows, setEnabled: actions().setPolicyEnabled, remove: actions().deletePolicy,
          requestRemoval: { pending = $0 })
      }
      let host = BoundControl(list(), in: .init())
      let screen = OffscreenWindow(host, width: 620, height: 350)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      table.scrollRowToVisible(320)
      screen.settle()
      let top = table.rows(in: table.visibleRect).location
      let offset = table.rect(ofRow: top).minY - table.visibleRect.minY
      #expect(top > 300)
      #expect(screen.allViews.compactMap { $0 as? MacPolicyCell }.count < 40)
      let row = top + 1
      let cell = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: false))
      let toggle = try #require(cell.subviews.compactMap { $0 as? NSSwitch }.first)
      let trash = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      #expect(toggle.accessibilityLabel() == "Policy \(row)")
      #expect(screen.window.makeFirstResponder(toggle))
      rows.insert(ServerSettingRow(id: "new", name: "New"), at: 0)
      rows[row + 1].name = "Revised"
      host.apply(list(), in: .init())
      screen.settle()
      #expect(screen.window.firstResponder === toggle)
      #expect(toggle.accessibilityLabel() == "Revised")
      #expect(abs(table.rect(ofRow: top + 1).minY - table.visibleRect.minY - offset) < 1)
      try screen.click(toggle)
      #expect(log.entries == ["enabled \(row) false"])
      try screen.click(trash)
      let confirmation = try #require(pending)
      #expect(confirmation.name == "Revised")
      rows[row + 1].isReadOnly = true
      host.apply(list(), in: .init())
      screen.settle()
      #expect(!toggle.isEnabled)
      #expect(trash.isHidden)
      confirmation.confirm()
      #expect(log.entries == ["enabled \(row) false"])
    }

    @Test("Right-to-left policy rows mirror their controls and wrap in a resized window")
    func rightToLeft() throws {
      let policy = ServerSettingRow(
        id: "long", name: String(repeating: "Long policy ", count: 9),
        detail: String(repeating: "A detailed description. ", count: 10))
      let screen = OffscreenWindow(
        BoundControl(
          MacPolicyTable(
            rows: [policy], setEnabled: actions().setPolicyEnabled, remove: actions().deletePolicy,
            requestRemoval: { _ in }
          ), in: NativeViewContext().setting(\.layoutDirection, .rightToLeft)), width: 700,
        height: 400)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let wide = table.rect(ofRow: 0).height
      screen.window.setContentSize(CGSize(width: 340, height: 400))
      screen.settle()
      #expect(table.rect(ofRow: 0).height > wide)
      let cell = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: false))
      let labels = cell.subviews.compactMap { $0 as? NSTextField }
      let name = try #require(labels.first { $0.stringValue == policy.name })
      let detail = try #require(labels.first { $0.stringValue == policy.detail })
      let toggle = try #require(cell.subviews.compactMap { $0 as? NSSwitch }.first)
      let trash = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      #expect(toggle.userInterfaceLayoutDirection == .rightToLeft)
      #expect(name.alignment == .right)
      #expect(detail.alignment == .right)
      #expect(trash.frame.maxX <= toggle.frame.minX)
      #expect(toggle.frame.maxX <= name.frame.minX)
      #expect(cell.bounds.contains(name.frame))
      #expect(cell.bounds.contains(detail.frame))
      #expect(detail.frame.maxY <= name.frame.minY)
      screen.window.setContentSize(CGSize(width: 700, height: 400))
      screen.settle()
      #expect(table.rect(ofRow: 0).height == wide)
    }
  }
#endif
