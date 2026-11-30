#if os(macOS)
  import Observation
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Inspector: watching pull requests while on screen", .serialized)
  @MainActor
  struct InspectorPullRequestWatchTests {
    final class Watches {
      var started: [Bool] = []
      var stopped = 0
    }

    /// The scene phase and tab visibility a test moves by hand.
    @Observable final class Place {
      var phase: ScenePhase = .active
      var hidden = false
      var allowsFiles = false
    }

    private struct Host<Content: View>: View {
      let place: Place
      @ViewBuilder let content: Content

      var body: some View {
        content
          .environment(\.scenePhase, place.phase)
          .environment(\.isTabContentHidden, place.hidden)
      }
    }

    private func settle(_ screen: OffscreenWindow<AnyView>) async throws {
      try await Task.sleep(for: .milliseconds(30))
      screen.settle(0.05)
    }

    @Test("A view on screen watches; the background and a hidden tab stop it; back, it resumes")
    func watchesOnlyOnScreen() async throws {
      let (watches, place) = (Watches(), Place())
      let screen = OffscreenWindow(
        AnyView(
          Host(place: place) {
            Text("Pull requests").whileVisible { resumed in watches.started.append(resumed) }
          }),
        width: 300, height: 100)
      defer { screen.close() }
      try await settle(screen)
      #expect(watches.started == [false])

      place.phase = .background
      try await settle(screen)
      #expect(watches.started == [false])
      place.phase = .active
      try await settle(screen)
      #expect(watches.started == [false, true], "it shows again after the background")

      place.hidden = true
      try await settle(screen)
      #expect(watches.started == [false, true])
    }

    @Test("Granting and revoking access on screen starts and cancels its PR watcher")
    func accessChanges() async throws {
      let (watches, place) = (Watches(), Place())
      let screen = OffscreenWindow(
        AnyView(PermissionWatch(place: place, watches: watches)), width: 300, height: 100)
      defer { screen.close() }
      try await settle(screen)
      #expect(watches.started.isEmpty)
      place.allowsFiles = true
      try await settle(screen)
      #expect(watches.started == [false])
      place.allowsFiles = false
      try await settle(screen)
      #expect(watches.stopped == 1)
    }

    private struct PermissionWatch: View {
      let place: Place
      let watches: Watches

      var body: some View {
        var watch: (@MainActor (Bool) async -> Void)?
        if place.allowsFiles {
          watch = { resumed in
            watches.started.append(resumed)
            try? await Task.sleep(for: .seconds(30))
            watches.stopped += 1
          }
        }
        return Text("Pull requests").whileVisible(watch).environment(\.scenePhase, .active)
      }
    }

    @Test("The Pull Requests tab watches through its action")
    func panelWatches() async throws {
      let (watches, place) = (Watches(), Place())
      var extras = PullRequestPanelExtras()
      extras.actions.watch = { resumed in watches.started.append(resumed) }
      let screen = OffscreenWindow(
        AnyView(
          Host(place: place) {
            PullRequestsPanel(
              state: .loaded([], synced: true), extras: extras, open: nil, refresh: nil)
          }),
        width: 400, height: 300)
      defer { screen.close() }
      try await settle(screen)
      #expect(watches.started == [false])
    }
  }
#endif
