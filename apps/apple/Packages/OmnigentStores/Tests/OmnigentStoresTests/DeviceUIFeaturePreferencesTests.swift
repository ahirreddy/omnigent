import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@MainActor
struct DeviceUIFeaturePreferencesTests {
  @Test("Device UI overrides honor the server catalog, QuickPick gate and server scope")
  func deviceFeatureFlags() async throws {
    let server = RouteServer()
    let core = try #require(try await connectedStore(server).core)
    let suite = "feature-preferences-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let pages = PagesStore(core: core, defaults: defaults)
    pages.offeredBelong(to: "server-a\nviewer")
    server.route(
      "/v1/info",
      .json(#"{"features":{"quick_pick_palette":false,"canvas":false,"sidebar_grouping_ui":true}}"#)
    )
    #expect(await pages.loadOffered() == nil)
    pages.setOverride(.enabled, for: .canvas)
    #expect(pages.override(for: .canvas) == .automatic)
    pages.setOverride(.enabled, for: .quickPick)
    pages.setOverride(.enabled, for: .canvas)
    pages.setOverride(.enabled, for: .projectRepository)
    pages.setOverride(.disabled, for: .sidebarGrouping)
    #expect(pages.offered?.canvas == true && !pages.sidebarGroupingEnabled)
    #expect(pages.override(for: .projectRepository) == .automatic)
    let reopened = PagesStore(core: core, defaults: defaults)
    reopened.offeredBelong(to: "server-a\nanother-viewer")
    #expect(await reopened.loadOffered() == nil && reopened.offered?.canvas == true)
    pages.setOverride(.disabled, for: .quickPick)
    #expect(pages.offered?.canvas == false && pages.sidebarGroupingEnabled)
    pages.offeredBelong(to: "server-b\nviewer")
    #expect(await pages.loadOffered() == nil && pages.quickPickEnabled == false)
    pages.offeredBelong(to: "server-a\nviewer")
    #expect(await pages.loadOffered() == nil)
    pages.clearUIFeatureOverrides()
    #expect(
      pages.override(for: .quickPick) == .automatic && pages.override(for: .canvas) == .automatic)
    server.route("/v1/info", .json(#"{"features":{"canvas":true}}"#))
    #expect(await pages.loadOffered() == nil && pages.featureDefault(.quickPick) == nil)
    pages.setOverride(.enabled, for: .quickPick)
    #expect(pages.override(for: .quickPick) == .automatic)
  }
}
