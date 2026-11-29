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

    @Test("A live manager shows provider state, size and shutdown before any operation")
    func liveList() async throws {
      let live = RemoteHostInventory(
        tools: [], discover: { ["build": "node.example.test", "other": "spare.example.test"] },
        status: { _ in
          .init(state: "running", region: "east", type: "medium", shutdown: "2026-10-07T01:00:00Z")
        })
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let history = RemoteHostLaunchHistory(defaults: defaults)
      var target: String?
      let provider = RemoteHostProvider(
        name: "Compute", instanceTypes: ["small"], canRestart: true, live: live
      ) { operation, name, server, _ in
        if operation == .connect { target = "\(name) on \(server.absoluteString)" }
        return AnyView(Text("Host connection"))
      }
      let sheet = ConnectHostSheet(serverURL: "https://example.test") {}
        .environment(
          \.remoteHostProviderSource, RemoteHostProviderSource(history: history) { provider })
      let screen = OffscreenWindow(
        ComposerSheetHost(sheet: sheet.environment(\.scenePhase, .active)))
      defer { screen.close() }
      #expect(try await screen.waitUntil { try screen.shows("Running") })
      #expect(try screen.shows("node.example.test"))
      #expect(try screen.shows("medium · east"))
      #expect(try screen.shows("spare.example.test"))
      let searchField = try #require(screen.fields.first)
      try screen.type("NODE", intoField: 0)
      #expect(try await screen.waitUntil { try !screen.shows("spare.example.test") })
      #expect(try screen.shows("node.example.test"))
      try screen.type("missing")
      #expect(try await screen.waitUntil { try screen.shows("No matching hosts.") })
      searchField.currentEditor()?.selectAll(nil)
      try screen.press(keyCode: 51, characters: "\u{7f}")
      #expect(try await screen.waitUntil { try screen.shows("spare.example.test") })
      try screen.type("build", intoField: 0)
      #expect(try await screen.waitUntil { try !screen.shows("spare.example.test") })
      let actions = try screen.menu(at: 0)
      for title in ["Start", "Connect Omni", "Stop…", "Restart…"] {
        #expect(actions.item(withTitle: title) != nil)
      }
      try screen.choose("Connect Omni", in: actions)
      #expect(try await screen.waitUntil { try screen.shows("Host connection") })
      #expect(target == "build on https://example.test")
    }

    @Test("A configured host is visible immediately and a search includes the collapsed archive")
    func findConfiguredHosts() async throws {
      let aliases = RemoteHostInventory.AliasDiscovery(
        configured: { ["compute_missing.ssh"] },
        sshFiles: { ["compute_old.ssh": Date.distantPast] })
      let live = RemoteHostInventory(
        tools: [], aliases: aliases, discover: { [:] },
        status: { _ in
          Issue.record("Unexpected status probe")
          return .init(state: "")
        })
      let provider = RemoteHostProvider(
        name: "Compute", instanceTypes: [], live: live, run: { _, _, _, _ in AnyView(EmptyView()) })
      let screen = OffscreenWindow(
        Form {
          RemoteHostList(provider: provider, defaultType: "small", records: []) { _, _ in }
        }.formStyle(.grouped).environment(\.scenePhase, .active))
      defer { screen.close() }
      #expect(try await screen.waitUntil { try screen.shows("compute_missing.ssh") })
      #expect(try screen.shows("Archived hosts (1)"))
      #expect(try !screen.shows("compute_old.ssh"))
      try screen.type("OLD", intoField: 0)
      #expect(try await screen.waitUntil { try screen.shows("compute_old.ssh") })
      #expect(try !screen.shows("compute_missing.ssh"))
      #expect(screen.menus.isEmpty)
    }

    @Test("Rediscovery replaces cached names and a failed probe keeps its last reading")
    func refreshReports() async {
      let readings = RemoteHostReadings(known: ["removed": "removed.test"])
      let healthy = RemoteHostInventory(
        tools: [], discover: { ["new": "new.test"] },
        status: { _ in
          .init(state: "running")
        })
      await readings.refresh(healthy, historical: ["previous"])
      #expect(readings.discovered == ["new": "new.test"])
      #expect(readings.reports["previous"]?.state == "running")
      let changed = RemoteHostInventory(
        tools: [], discover: { ["new": "new.test"] },
        status: { name in
          if name == "new" { throw URLError(.timedOut) }
          return .init(state: "stopped")
        })
      await readings.refresh(changed, historical: ["previous"])
      #expect(readings.reports["previous"]?.state == "stopped")
      #expect(readings.failures["new"] != nil && readings.reports["new"]?.state == "running")
    }

  }
#endif
