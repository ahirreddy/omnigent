#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension RemoteHostHistoryTests {
    @Test("Activity labels wrap beside the live terminal button in either layout direction")
    func activityRowLayout() throws {
      let view = HostActivityView(frame: .zero)
      var environment = EnvironmentValues()
      let summary = String(repeating: "Checking connected resources ", count: 4)
      let live = MacHostActivityRow(name: "worker", summary: summary, date: "Today", open: {})
      for direction in [LayoutDirection.leftToRight, .rightToLeft] {
        environment.layoutDirection = direction
        view.show(live, environment: environment)
        let wide = view.place(at: 640, apply: false)
        let narrow = view.place(at: 280, apply: true)
        #expect(narrow > wide)
        let button = try #require(view.subviews.compactMap { $0 as? NSButton }.first)
        let detail = try #require(
          view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == summary })
        #expect(!button.frame.intersects(detail.frame))
        #expect((button.frame.minX < detail.frame.minX) == (direction == .rightToLeft))
      }
      view.show(
        MacHostActivityRow(name: "worker", summary: summary, date: "Today", open: nil),
        environment: environment)
      #expect(!view.subviews.contains { $0 is NSButton })
    }

    @Test("An older live terminal reopens from its activity row after dismissing Host Manager")
    func openHistoricalTerminal() async throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let history = RemoteHostLaunchHistory(defaults: defaults)
      let server = try #require(URL(string: "https://example.test/first"))
      let other = try #require(URL(string: "https://example.test/second"))
      let provider = RemoteHostProvider(name: "Test", instanceTypes: []) { operation, _, _, emit in
        if operation == .stop { emit(.exited(0)) }
        return AnyView(Text("Terminal output for \(operation.label)"))
      }
      let oldest = try history.start(
        .tool(id: "check", title: "Diagnostics"), name: "worker", server: server, provider: provider
      )
      for _ in 0..<24 {
        _ = try history.start(.stop, name: "worker", server: server, provider: provider)
      }
      _ = try history.start(
        .tool(id: "other", title: "Other operation"), name: "other", server: other,
        provider: provider)
      let sheet = ConnectHostSheet(serverURL: server.absoluteString) {}
        .environment(
          \.remoteHostProviderSource, RemoteHostProviderSource(history: history) { provider })
      for _ in 0..<2 {
        let screen = OffscreenWindow(sheet, width: 640, height: 500)
        defer { screen.close() }
        await screen.drainTasks()
        let scroll = try #require(
          screen.allViews.compactMap { $0 as? NSScrollView }.first {
            ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height
          })
        var end = scroll.contentView.bounds
        end.origin.y = try #require(scroll.documentView).frame.maxY
        scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(end).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        let ready = await screen.waitUntil {
          screen.allViews.compactMap { $0 as? NSButton }.contains {
            $0.title == "Open Terminal" && !$0.visibleRect.isEmpty
              && !$0.isHiddenOrHasHiddenAncestor
          }
        }
        try #require(ready)
        #expect(try screen.shows("Diagnostics · In progress"))
        #expect(try !screen.shows("Other operation"))
        let button = try #require(
          screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Open Terminal" })
        try screen.click(button)
        #expect(try await screen.waitUntil { try screen.shows("Terminal output for Diagnostics") })
        #expect(history.terminals[oldest.id] === oldest)
      }
    }
  }
#endif
