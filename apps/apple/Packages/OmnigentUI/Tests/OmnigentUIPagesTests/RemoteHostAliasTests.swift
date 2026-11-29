import Foundation
import Testing

@testable import OmnigentUIComponents

@MainActor
struct RemoteHostAliasTests {
  @Test(
    "Config and SSH aliases merge, age at ten days, and pair only with a unique confirmed destination"
  )
  func mergeAndAge() async throws {
    let now = Date(timeIntervalSince1970: 2_000_000)
    let boundary = now.addingTimeInterval(-864_000)
    let readings = RemoteHostAliasReadings()
    await readings.refresh(
      .init(
        configured: { ["host.ssh", "host_missing.ssh", "host_old.ssh"] },
        sshFiles: { ["host.ssh": boundary, "host_old.ssh": boundary.addingTimeInterval(-1)] }))
    let report = RemoteHostInventory.Status(state: "running", hostname: "host.ssh")
    let wrong = RemoteHostInventory.Status(state: "running", hostname: "HOST_old.ssh")
    let reports = ["selector": report, "other": wrong]
    readings.match(reports: reports, failures: [:], now: now)
    #expect(readings.byHost["selector"] == RemoteHostAlias(id: "host.ssh", state: .available))
    #expect(readings.matching("OLD") == [RemoteHostAlias(id: "host_old.ssh", state: .archived)])
    #expect(
      readings.matching("missing") == [RemoteHostAlias(id: "host_missing.ssh", state: .missing)])
    readings.match(reports: reports, failures: ["selector": "Not reachable"], now: now)
    #expect(readings.byHost.isEmpty && readings.unmatched.count == 3)
    readings.match(reports: ["first": report, "second": report], failures: [:], now: now)
    #expect(readings.byHost.isEmpty && readings.unmatched.count == 3)
  }

  @Test("Failed reads retain independent sources and alias-only rows never become probe selectors")
  func unavailableSources() async {
    let aliases = RemoteHostInventory.AliasDiscovery(
      configured: { ["host_missing.ssh"] }, sshFiles: { throw CocoaError(.fileReadNoPermission) })
    let rows = RemoteHostReadings(known: [:])
    await rows.refresh(
      .init(
        tools: [], aliases: aliases, discover: { throw CocoaError(.fileReadNoPermission) },
        status: { _ in
          Issue.record("An alias was probed as a selector")
          return .init(state: "")
        }
      ), historical: [])
    #expect(rows.aliases.unmatched == [RemoteHostAlias(id: "host_missing.ssh", state: .unknown)])
    #expect(rows.aliases.sshError != nil)
    await rows.aliases.refresh(
      .init(
        configured: { throw CocoaError(.fileReadCorruptFile) }, sshFiles: { [:] }))
    rows.aliases.match(reports: [:], failures: [:])
    #expect(rows.aliases.unmatched == [RemoteHostAlias(id: "host_missing.ssh", state: .missing)])
    #expect(rows.aliases.configError != nil && rows.aliases.sshError == nil)
  }
}
