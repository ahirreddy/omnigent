#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentUITestSupport
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents

  @MainActor
  struct RemoteHostHistoryTests {
    @Test("An active terminal survives dismissing the manager; metadata survives restarting Omni")
    func history() async throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let history = RemoteHostLaunchHistory(defaults: defaults)
      let server = try #require(URL(string: "https://example.test/service?workspace=one"))
      let other = try #require(URL(string: "https://example.test/service?workspace=two"))
      var send: (@MainActor (RemoteHostEvent) -> Void)?
      let provider = RemoteHostProvider(name: "Test", instanceTypes: []) { _, _, _, emit in
        send = emit
        return AnyView(Text("Setup"))
      }
      let terminal = try history.start(
        .launch("large"), name: "build", server: server, provider: provider)
      #expect(history.terminals[terminal.id] === terminal)
      #expect(throws: (any Error).self) {
        try history.start(.restart("large"), name: "build", server: other, provider: provider)
      }
      send?(.hostname("build.example.test"))
      #expect(history.records(for: server).first?.status(active: true) == "SSH connected")
      send?(.exited(7))
      await Task.yield()
      let restored = RemoteHostLaunchHistory(defaults: defaults)
      let record = try #require(restored.records(for: server).first)
      #expect(record.id == terminal.id && record.hostname == "build.example.test")
      #expect(record.name == "build" && record.operation == .launch("large"))
      #expect(record.status(active: false) == "Failed (exit 7)")
      #expect(restored.records(for: other).isEmpty && restored.terminals.isEmpty)
      let next = try history.start(
        .extend("overnight"), name: "build", server: server, provider: provider)
      #expect(history.records(for: server).first?.id == next.id)
      history.end(next.id)
      #expect(history.terminals[next.id] == nil)
      #expect(history.records(for: server).first?.status(active: false) == "Terminal ended")
    }
    @Test("Launching a remote host uses the chosen instance type and this sheet's server")
    func remoteHostPicker() async throws {
      let choices = NewSessionOptionLog()
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let history = RemoteHostLaunchHistory(defaults: defaults)
      let sizes = ["Small", "Large"]
      func run(
        _ task: RemoteHostOperation, _: String, _ url: URL,
        _ emit: @escaping @MainActor (RemoteHostEvent) -> Void
      ) -> AnyView {
        choices.events.append("\(task.detail ?? "") \(url.absoluteString)")
        emit(.hostname("test-machine"))
        return AnyView(Text("Interactive prompt"))
      }
      let provider = RemoteHostProvider(name: "Compute", instanceTypes: sizes, run: run)
      let sheet = ConnectHostSheet(serverURL: "https://example.test") {}
        .environment(
          \.remoteHostProviderSource, RemoteHostProviderSource(history: history) { provider })
      let screen = OffscreenWindow(ComposerSheetHost(sheet: sheet))
      defer { screen.close() }
      await screen.drainTasks()
      let menu = try screen.menu(at: 0)
      try screen.choose("Large", in: menu)
      try screen.tapButton(1)
      await screen.drainTasks()
      #expect(try screen.shows("Interactive prompt"))
      #expect(choices.events == ["Large https://example.test"])
    }

    @Test("A cached host offers restart and each extension period for that exact instance")
    func cachedHostActions() async throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let history = RemoteHostLaunchHistory(defaults: defaults)
      var target: String?
      let provider = RemoteHostProvider(
        name: "Compute", instanceTypes: ["small"],
        knownInstances: ["worker": "worker.example.test"],
        supportsNames: true, canRestart: true, extensionModes: ["default", "overnight", "workweek"]
      ) { operation, name, _, _ in
        if operation == .extend("overnight") { target = name }
        return AnyView(Text("Extension output"))
      }
      let sheet = ConnectHostSheet(serverURL: "https://example.test") {}
        .environment(
          \.remoteHostProviderSource, RemoteHostProviderSource(history: history) { provider })
      let screen = OffscreenWindow(ComposerSheetHost(sheet: sheet))
      defer { screen.close() }
      await screen.drainTasks()
      #expect(try screen.shows("worker.example.test"))
      let actions = try screen.menu(at: 1)
      #expect(actions.item(withTitle: "Restart…") != nil)
      let modes = try #require(actions.item(withTitle: "Extend")?.submenu)
      try screen.choose("Overnight", in: modes)
      await screen.drainTasks()
      #expect(target == "worker")
      #expect(try screen.shows("Extension output"))
    }

  }
#endif
