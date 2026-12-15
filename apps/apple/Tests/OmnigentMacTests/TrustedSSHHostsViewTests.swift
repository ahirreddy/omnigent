import AppKit
import OmnigentBrowser
import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentDesktop

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

@MainActor
@Suite("Trusted Remote Hosts", .enabled(if: HostedOffscreen.isAllowed), .serialized)
struct TrustedSSHHostsViewTests {
  private let identity = String(repeating: "a", count: 32)

  private func screen(_ defaults: UserDefaults, hosts: TrustedSSHHosts, server: URL? = nil)
    -> OffscreenWindow<NSView>
  {
    let provider = DefaultBrowserEngineProvider()
    let environment = BrowserEnvironment(
      directory: nil, provider: provider,
      preferences: BrowserPreferences(defaults: defaults, provider: provider), defaults: defaults)
    let section = TrustedSSHHostsView(hosts: hosts, browser: environment, server: server)
    var context = NativeViewContext()
    context.isRightToLeft = server != nil
    return OffscreenWindow(
      section.makeView(in: context),
      width: server == nil ? 620 : 360, height: 430)
  }

  @Test("General confirms trust, validates addresses, and closes an obsolete preview sheet")
  func grant() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hosts = TrustedSSHHosts(defaults: defaults)
    let server = try #require(URL(string: "https://example.org/service"))
    let screen = screen(defaults, hosts: hosts)
    defer { screen.close() }
    #expect(
      screen.allViews.contains {
        ($0 as? NSTextField)?.stringValue.contains("verify its identity") == true
      })
    hosts.record(server: server, hostID: identity, destination: "lab")
    #expect(await screen.waitUntil { screen.allViews.contains { $0 is TrustedSSHHostRow } })
    let row = try #require(screen.allViews.compactMap { $0 as? TrustedSSHHostRow }.first)
    #expect(unsafe row.superview is SettingsDocument)
    let buttons = row.subviews.compactMap { $0 as? NSButton }
    let trust = try #require(buttons.first { $0.title == "Trust…" })
    let open = try #require(buttons.first { $0.title == "Open Preview…" })
    let revoke = try #require(buttons.first { $0.title == "Revoke" })
    SystemSideEffects.answer(alert: .alertSecondButtonReturn, for: screen.window)
    trust.performClick(nil)
    #expect(hosts.records.first?.trusted == false && open.isHidden)
    SystemSideEffects.answer(alert: .alertFirstButtonReturn, for: screen.window)
    trust.performClick(nil)
    #expect(await screen.waitUntil { !open.isHidden && trust.isHidden })
    #expect(hosts.records.first?.trusted == true)
    try await checkAddressSheet(open, screen: screen)
    open.performClick(nil)
    #expect(await screen.waitUntil { screen.window.attachedSheet != nil })
    hosts.record(server: server, hostID: identity, destination: "new-alias")
    #expect(await screen.waitUntil { screen.window.attachedSheet == nil && !trust.isHidden })
    #expect(hosts.records.first?.trusted == false)
    trust.performClick(nil)
    #expect(await screen.waitUntil { !revoke.isHidden })
    revoke.performClick(nil)
    #expect(hosts.records.first?.trusted == false)
  }

  private func checkAddressSheet(
    _ open: NSButton, screen: OffscreenWindow<NSView>
  ) async throws {
    open.performClick(nil)
    #expect(await screen.waitUntil { screen.window.attachedSheet != nil })
    let address = try #require(
      screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
    #expect(screen.activeWindow.initialFirstResponder === address)
    address.stringValue = "https://example.org"
    try screen.press(keyCode: 36, characters: "\r")
    #expect(
      screen.allViews.contains {
        ($0 as? NSTextField)?.stringValue.contains("loopback address") == true
      })
    #expect(screen.window.attachedSheet != nil)
    try screen.press(keyCode: 53, characters: "\u{1B}")
    #expect(await screen.waitUntil { screen.window.attachedSheet == nil })
  }

  @Test("A permitted preview fills the sheet until Done closes its content once")
  func preview() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hosts = TrustedSSHHosts(defaults: defaults)
    let server = try #require(URL(string: "https://example.org/service"))
    hosts.record(server: server, hostID: identity, destination: "lab")
    let record = try #require(hosts.records.first)
    hosts.setTrusted(true, for: record)
    let screen = OffscreenWindow(NSView())
    defer { screen.close() }
    let content = NSViewController()
    content.view = NSView()
    var opened: [URL] = []
    var closed = 0
    let preview = ForwardedPreviewController(
      hosts: hosts, record: record, locale: .current
    ) { url in
      opened.append(url)
      return (content, { closed += 1 })
    }
    let panel = preview.present(in: screen.window)
    #expect(await screen.waitUntil { screen.activeWindow === panel })
    let field = try #require(panel.initialFirstResponder as? NSTextField)
    field.stringValue = "  http://localhost:3000/path  "
    let submit = try #require(
      screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Open" })
    submit.performClick(nil)
    #expect(opened.map(\.absoluteString) == ["http://localhost:3000/path"] && closed == 0)
    #expect(
      await screen.waitUntil { content.view.frame.width >= 640 && content.view.frame.height > 300 })
    let finish = try #require(
      screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Done" })
    finish.performClick(nil)
    #expect(await screen.waitUntil { closed == 1 && screen.window.attachedSheet == nil })
  }

  @Test("Host Manager scopes the selectable ID and destructive action to the current server")
  func scope() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hosts = TrustedSSHHosts(defaults: defaults)
    let server = try #require(URL(string: "https://example.org/service"))
    let other = try #require(URL(string: "https://example.org/other"))
    hosts.record(server: server, hostID: identity, destination: "lab")
    hosts.record(server: other, hostID: identity, destination: "other")
    hosts.setTrusted(true, for: try #require(hosts.records(for: server).first))
    let screen = screen(defaults, hosts: hosts, server: server)
    defer { screen.close() }
    await screen.settleTasks()
    let rows = screen.allViews.compactMap { $0 as? TrustedSSHHostRow }
    #expect(rows.count == 1)
    let row = try #require(rows.first)
    let label = try #require(
      row.subviews.compactMap { $0 as? NSTextField }.first { $0.isSelectable })
    #expect(label.stringValue == identity && label.alignment == .right)
    let buttons = row.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
    let forget = try #require(buttons.first { $0.title == "Forget" })
    #expect(forget.hasDestructiveAction)
    #expect(
      buttons.allSatisfy { row.bounds.contains($0.frame) && $0.frame.minY >= label.frame.maxY })
    forget.performClick(nil)
    #expect(hosts.records.count == 1 && hosts.records.first?.destination == "other")
    #expect(await screen.waitUntil { !screen.allViews.contains { $0 is TrustedSSHHostRow } })
  }
}
