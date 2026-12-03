import OmnigentViewTesting
import SwiftUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  @testable import OmnigentUITestSupport
#else
  import UIKit
#endif

@Suite("Native General settings switches")
@MainActor
struct SettingsSwitchRowTests {
  private func row(_ value: Binding<Bool>) -> SettingsSwitchRow {
    SettingsSwitchRow(
      title: "Always steer",
      detail: "Send follow-ups straight into the running turn instead of queuing them.",
      identifier: "settings.always-steer", isOn: value)
  }

  @Test("Switch actions write through and external preference changes reach the same control")
  func bindingAndAccessibility() {
    var enabled = false
    let model = row(Binding(get: { enabled }, set: { enabled = $0 }))
    let view = SettingsSwitchView(frame: .zero)
    var environment = EnvironmentValues()
    view.apply(model, in: environment)
    let toggle = view.toggle
    #if os(macOS)
      #expect(toggle.accessibilityLabel() == "Always steer")
      #expect(toggle.accessibilityIdentifier() == "settings.always-steer")
      toggle.performClick(nil)
    #else
      #expect(toggle.accessibilityLabel == "Always steer")
      #expect(toggle.accessibilityIdentifier == "settings.always-steer")
      toggle.setOn(true, animated: false)
      toggle.sendActions(for: .valueChanged)
    #endif
    #expect(enabled)
    enabled = false
    environment.isEnabled = false
    view.apply(model, in: environment)
    #expect(view.toggle === toggle)
    #expect(!toggle.isEnabled)
    #if os(macOS)
      #expect(toggle.state == .off)
    #else
      #expect(!toggle.isOn)
    #endif
  }

  @Test("The explanation wraps, and the switch follows the layout direction")
  func layout() {
    let model = row(.constant(true))
    let view = SettingsSwitchView(frame: .zero)
    var environment = EnvironmentValues()
    view.apply(model, in: environment)
    let wide = view.size(at: 520)
    let narrow = view.size(at: 180)
    #expect(narrow.height > wide.height)
    view.frame = CGRect(origin: .zero, size: narrow)
    #if os(macOS)
      view.layoutSubtreeIfNeeded()
    #else
      view.layoutIfNeeded()
    #endif
    #expect(view.toggle.frame.maxX == narrow.width)
    environment.layoutDirection = .rightToLeft
    view.apply(model, in: environment)
    #if os(macOS)
      view.layoutSubtreeIfNeeded()
    #else
      view.layoutIfNeeded()
      environment.dynamicTypeSize = .accessibility3
      view.apply(model, in: environment)
      #expect(view.size(at: narrow.width).height > narrow.height)
    #endif
    #expect(view.toggle.frame.minX == 0)
  }

  #if os(macOS)
    @Test("General search scrolls to an offscreen switch and edits the pane's defaults")
    func groupedGeneralForm() async throws {
      let name = "general-switches-\(UUID())"
      let store = try #require(UserDefaults(suiteName: name))
      defer { store.removePersistentDomain(forName: name) }
      let selection = EditedValue<SettingsReveal?>(nil)
      let screen = OffscreenWindow(
        Form {
          MacGeneralPreferenceSections()
          Text("Other settings").frame(height: 1200)
        }.formStyle(.grouped)
          .defaultAppStorage(store)
          .revealsSettingsRows(selection.binding), width: 450, height: 220)
      defer { screen.close() }
      try await screen.letTasksRun()
      let toggles = screen.allViews.compactMap { $0 as? NSSwitch }
      #expect(toggles.count == 6)
      let anchor = "settings.open-subagents-in-panel"
      let last = try #require(toggles.first { $0.accessibilityIdentifier() == anchor })
      #expect(!last.visibleRect.intersects(last.bounds))
      selection.value = SettingsReveal(anchor: anchor)
      try await screen.letTasksRun()
      #expect(screen.window.firstResponder === last)
      #expect(last.visibleRect.intersects(last.bounds))
      try screen.withAccessibilityTree {
        for toggle in toggles {
          _ = try screen.accessibilityElement(toggle.accessibilityIdentifier())
        }
      }
      try screen.click(last)
      #expect(store.bool(forKey: InterfacePreferences.openSubagentsInPanelKey))
      #expect(selection.value == nil)
      let scroll = try #require(last.enclosingScrollView)
      let document = try #require(scroll.documentView)
      let end = document.isFlipped ? document.bounds.maxY - 1 : document.bounds.minY
      document.scrollToVisible(CGRect(x: 0, y: end, width: 1, height: 1))
      try await screen.letTasksRun()
      let firstAnchor = "settings.submit-with-command-return"
      selection.value = SettingsReveal(anchor: firstAnchor)
      try await screen.letTasksRun()
      let first = try #require(screen.window.firstResponder as? NSSwitch)
      #expect(first.accessibilityIdentifier() == firstAnchor)
      #expect(first.visibleRect.intersects(first.bounds))
      try screen.click(first)
      #expect(store.bool(forKey: ComposerPreferences.submitWithCommandReturnKey))
      #expect(selection.value == nil)
    }

    @Test("Picking a search result focuses its native switch")
    func searchFocus() async throws {
      let selection = EditedValue<SettingsReveal?>(nil)
      let screen = OffscreenWindow(
        Form { ComposerSettingsSection() }.formStyle(.grouped)
          .revealsSettingsRows(selection.binding),
        width: 650, height: 350)
      defer { screen.close() }
      selection.value = SettingsReveal(anchor: "settings.always-steer")
      try await screen.letTasksRun()
      let toggle = try #require(
        screen.allViews.compactMap { $0 as? NSSwitch }.first {
          $0.accessibilityIdentifier() == "settings.always-steer"
        })
      #expect(screen.window.firstResponder === toggle)
      #expect(selection.value == nil)
    }
  #else
    @Test("The switch in the General form changes the project board preference")
    func touchForm() async throws {
      let suite = "native-settings-\(UUID())"
      let store = try #require(UserDefaults(suiteName: suite))
      defer { store.removePersistentDomain(forName: suite) }
      let screen = try InProcessWindow(
        controller: UIHostingController(
          rootView: Form { ProjectBoardSettingsSection() }.defaultAppStorage(store)))
      defer { screen.close() }
      await screen.settle()
      let toggle = try #require(
        screen.views(UISwitch.self).first {
          $0.accessibilityIdentifier == "settings.project-kanban-board"
        })
      #expect(toggle.isOn)
      toggle.setOn(false, animated: false)
      toggle.sendActions(for: .valueChanged)
      await screen.settle()
      #expect(store.object(forKey: InterfacePreferences.projectBoardKey) as? Bool == false)
    }
  #endif
}
