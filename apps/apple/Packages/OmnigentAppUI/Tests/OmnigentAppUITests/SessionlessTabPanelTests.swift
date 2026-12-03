#if os(macOS)
  import AppKit
  import OmnigentUIComponents
  import Testing

  @testable import OmnigentAppUI

  @MainActor
  @Suite("Session-less New Tab picker", .serialized)
  struct SessionlessTabPanelTests {
    private let first = SessionlessTabOption(id: "one", title: "First", workspace: "/workspace")
    private let second = SessionlessTabOption(id: "two", title: "Second", workspace: "")

    @Test("a filtered selection follows its session and activates the current handler")
    func currentSelection() throws {
      var opened: [String] = []
      let panel = SessionlessTabPanel { action in action?() }
      defer { panel.close() }
      panel.show(
        [first, second], issue: nil, locale: .current, newSession: {},
        choose: { opened.append("old " + $0) })
      panel.choices.move(1)
      panel.choices.move(1)
      panel.show(
        [second, first], issue: nil, locale: .current, newSession: {}, choose: { opened.append($0) }
      )
      #expect(panel.choices.table.selectedRow == 0)
      #expect(
        panel.control(
          panel.search, textView: NSTextView(),
          doCommandBy: #selector(NSResponder.insertNewline(_:))))
      #expect(opened == ["two"])
      panel.choices.filter("WORKSPACE")
      #expect(panel.choices.table.numberOfRows == 1)
      panel.choices.activateSelection()
      #expect(opened == ["two", "one"])
    }

    @Test("removed and disabled sessions cannot launch, and an empty search can be dismissed")
    func unavailableAndDismissal() throws {
      var opened: [String] = []
      var dismissals = 0
      let panel = SessionlessTabPanel { action in
        dismissals += 1
        action?()
      }
      defer { panel.close() }
      panel.show(
        [first], issue: nil, locale: .current, newSession: {}, choose: { opened.append($0) })
      let table = panel.choices.table
      let previous = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSButton)
      panel.show([], issue: nil, locale: .current, newSession: {}, choose: { opened.append($0) })
      previous.performClick(nil)
      #expect(opened.isEmpty && dismissals == 0)
      panel.show(
        [second], issue: .missingConnector, locale: .current, newSession: {},
        choose: { opened.append($0) })
      let disabled = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSButton)
      #expect(!disabled.isEnabled && !disabled.accessibilityPerformPress())
      panel.choices.activateSelection()
      panel.choices.filter("unmatched")
      #expect(table.numberOfRows == 0)
      panel.cancelOperation(nil)
      #expect(opened.isEmpty && dismissals == 1)
    }
  }
#endif
