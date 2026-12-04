#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentDesktop

  @MainActor
  struct GeneralSettingsRetentionTests {
    @Observable final class WindowState {
      var scope = ServerWindowID(serverURL: URL(string: "https://first.example"))
      var shown = true
      var value = "First"
      let owner = MacGeneralSettingsRetention()
    }

    private struct Page: View {
      let state: WindowState

      var body: some View {
        Group {
          if state.shown {
            MacGeneralSettingsForm {
              Section("Service") {
                AppKitSettingsContent(
                  reuseID: "settings.service",
                  makeView: { NSButton() },
                  update: { button, _ in
                    button.title = state.value
                    button.setAccessibilityIdentifier("settings.service")
                  },
                  height: { _, _ in 24 }
                ).formRow
                TextField("Other setting", text: .constant("Hosted"))
              }
            }
          } else {
            Text("Conversation")
          }
        }
        .retainsGeneralSettings(in: state.owner, for: state.scope)
      }
    }

    private final class Snapshot {
      weak var control: NSButton?
      weak var document: NSView?
      weak var hostedField: NSTextField?

      init(_ screen: OffscreenWindow<Page>) throws {
        let button = try #require(
          screen.allViews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == "settings.service"
          })
        control = button
        document = try #require(button.enclosingScrollView?.documentView)
        hostedField = try #require(
          screen.allViews.compactMap { $0 as? NSTextField }.first {
            $0.isEditable
          })
      }
    }

    @Test func returnsToTheSameWindowWithCurrentValues() async throws {
      let state = WindowState()
      let screen = OffscreenWindow(Page(state: state), width: 540, height: 360)
      defer { screen.close() }
      await screen.settleTasks()
      let previous = try Snapshot(screen)
      state.shown = false
      #expect(
        await screen.waitUntil(timeout: .seconds(2)) {
          previous.hostedField == nil && (unsafe previous.document?.window) == nil
        })
      #expect(previous.document != nil)
      state.value = "Changed while away"
      state.shown = true
      #expect(
        await screen.waitUntil(timeout: .seconds(2)) {
          previous.control?.title == state.value
            && (unsafe previous.control?.window) === screen.window
        })
      let reopened = try Snapshot(screen)
      #expect(reopened.document === previous.document)
      #expect(reopened.control === previous.control)
      #expect(reopened.control?.accessibilityIdentifier() == "settings.service")
    }

    @Test func changingServersDropsTheOldDocumentAndLeavesOtherWindowsAlone() async throws {
      let state = WindowState()
      let other = WindowState()
      let screen = OffscreenWindow(Page(state: state), width: 540, height: 360)
      let second = OffscreenWindow(Page(state: other), width: 540, height: 360)
      defer {
        screen.close()
        second.close()
      }
      await screen.settleTasks()
      let original = try Snapshot(screen)
      let independent = try Snapshot(second)
      #expect(original.document !== independent.document)
      state.shown = false
      await screen.settleTasks()
      state.scope = state.scope.rebound(to: URL(string: "https://second.example"))
      #expect(await screen.waitUntil(timeout: .seconds(2)) { original.document == nil })
      #expect(original.control == nil)
      state.value = "Other server"
      state.shown = true
      await screen.settleTasks()
      let changed = try Snapshot(screen)
      #expect(changed.control?.title == state.value)
      #expect(independent.control?.title == other.value)
      let attached = unsafe independent.control?.window
      #expect(attached === second.window)
    }

    @Test func closingTheWindowReleasesItsParkedDocument() async throws {
      func closeWindow() async throws -> Snapshot {
        let state = WindowState()
        let screen = OffscreenWindow(Page(state: state), width: 540, height: 360)
        await screen.settleTasks()
        let old = try Snapshot(screen)
        state.shown = false
        await screen.settleTasks()
        screen.close()
        return old
      }
      let parked = try await closeWindow()
      for _ in 0..<20 where parked.document != nil {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(parked.document == nil)
      #expect(parked.control == nil)
    }
  }
#endif
