import Foundation
import Testing

@testable import OmnigentDesktop

@Suite("Sandbox runtime controls")
struct SandboxRuntimeTests {
  private let runner = FakeRunner()
  private let host = "omnigent-example-123"
  private let id = UUID().uuidString.lowercased()

  private var runtime: SandboxRuntime {
    SandboxRuntime(executable: URL(filePath: "/usr/local/bin/example"), runner: runner)
  }

  private func status(
    _ state: String, flavor: String = "standard", profile: String = "example-x86",
    replacement: String? = nil
  ) -> FakeRunner.Behavior {
    let json = """
      {"example":{"name":"\(host)","state":"\(state)","execution_profile":"\(profile)",
      "flavor":"\(flavor)","environment_id":"\(replacement ?? id)"}}
      """
    return { process in
      process.print(json)
      process.exit(.exited(0))
    }
  }

  @Test("a running machine gets one temporary extension and is never stopped")
  func active() async throws {
    runner.script(status("ACTIVE"), status("ACTIVE"), { $0.exit(.exited(0)) })
    let snapshot = try await runtime.status(of: host)
    #expect(snapshot.action == .keepAwake)
    try await runtime.apply(snapshot)
    #expect(
      runner.launches.map(\.arguments) == [
        ["status", host, "--json", "--quiet"],
        ["status", host, "--json", "--quiet"],
        ["extend", host, "--for", "24h", "--quiet"],
      ])
  }

  @Test(
    "resizing stopped machines only touches the confirmed identity and verifies the result",
    arguments: ["standard", "small"])
  func resize(_ flavor: String) async throws {
    let target = flavor == "standard" ? "small" : "standard"
    let before = status("STOPPED", flavor: flavor)
    runner.script(before, before, { $0.exit(.exited(0)) }, status("STOPPED", flavor: target))
    let snapshot = try await runtime.status(of: host)
    #expect(snapshot.action == (target == "small" ? .longRunning : .standard))
    try await runtime.apply(snapshot)
    #expect(
      runner.launches.dropFirst(2).map(\.arguments) == [
        ["set-flavor", "--env-id", id, "--flavor", target, "--json", "--quiet"],
        ["status", "--env-id", id, "--json", "--quiet"],
      ])
  }

  @Test("name reuse, a wake, and a size change each invalidate prior confirmation")
  func revalidate() async throws {
    let stopped = status("STOPPED")
    for changed in [
      status("STOPPED", replacement: UUID().uuidString), status("ACTIVE"),
      status("STOPPED", flavor: "small"),
    ] {
      runner.script(stopped, changed)
      let snapshot = try await runtime.status(of: host)
      await #expect(throws: SandboxRuntime.Failure.changed) { try await runtime.apply(snapshot) }
    }
    #expect(runner.launches.allSatisfy { $0.arguments.first == "status" })
  }

  @Test("unknown machines and already long-running active machines have no action")
  func readOnly() async throws {
    runner.script(
      status("DELETING"), status("STOPPED", profile: "example-arm"),
      status("ACTIVE", flavor: "small"), status("ACTIVE", flavor: "future"))
    for _ in 0..<4 {
      let snapshot = try await runtime.status(of: host)
      #expect(snapshot.action == nil)
    }
    await #expect(throws: SandboxRuntime.Failure.changed) {
      try await runtime.status(of: "--help")
    }
    #expect(runner.launches.count == 4)
  }

  @Test("a failed or unconfirmed write is reported without a retry")
  func refused() async throws {
    let stopped = status("STOPPED")
    runner.script(
      stopped, stopped,
      { process in
        process.print("Not enabled", stream: .standardError)
        process.exit(.exited(1))
      }, stopped, { $0.exit(.exited(0)) }, stopped)
    let snapshot = try await runtime.status(of: host)
    await #expect(throws: SandboxRuntime.Failure.command("Not enabled")) {
      try await runtime.apply(snapshot)
    }
    await #expect(throws: SandboxRuntime.Failure.unconfirmed) { try await runtime.apply(snapshot) }
    #expect(runner.launches.filter { $0.arguments.first == "set-flavor" }.count == 2)
  }
}
