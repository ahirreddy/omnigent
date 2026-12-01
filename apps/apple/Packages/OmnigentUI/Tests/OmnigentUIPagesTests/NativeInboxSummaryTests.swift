import OmnigentViewTesting
import SwiftUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite("Inbox native notification summaries")
struct NativeInboxSummaryTests {
  private let now = Date(timeIntervalSince1970: 1_700_000_000)

  private func item(_ index: Int) -> InboxItem {
    InboxItem(
      id: "item-\(index)", kind: .unread, sessionId: "session-\(index)",
      sessionTitle: "Title \(index)", preview: "Update \(index)",
      date: now.addingTimeInterval(-Double(index)), isUnread: true)
  }

  @Test("Retained text wraps at compact widths and refreshes the current markers, context and age")
  func metricsAndUpdates() {
    var notification = item(0)
    notification.preview = String(repeating: "Longer headline ", count: 8)
    notification.agentName = "Agent"
    notification.executionContext = "Local"
    notification.isPinned = true
    let env = EnvironmentValues()
    let face = InboxSummaryFace(frame: .zero)
    let summary = InboxSummary(notification, now: now)
    #expect(summary.lines.contains("Pinned") && summary.lines.contains("Unread"))
    #expect(summary.source == "Title 0 · Agent" && summary.age.hasPrefix("Last activity"))
    #expect(face.update(summary, environment: env))
    #expect(!face.update(summary, environment: env))
    let wide = face.size(for: 520)
    #expect(face.size(for: 160).height > wide.height)
    #if os(iOS)
      var large = env
      large.dynamicTypeSize = .accessibility3
      face.update(summary, environment: large)
      #expect(face.size(for: 520).height > wide.height)
    #endif
    notification.isUnread = false
    notification.isPinned = false
    notification.preview = ""
    let read = InboxSummary(notification, now: now.addingTimeInterval(180))
    face.update(read, environment: env)
    #expect(read.headline == notification.kind.title && read.kind == "Read")
    #expect(
      !read.unread && !read.pinned && read.age != summary.age)
  }

  @Test("The normal list materializes visible faces and updates a mounted headline in place")
  func mountedFeed() async throws {
    var state = InboxViewState(items: (0..<250).map(item))
    state.now = now
    let store = try #require(UserDefaults(suiteName: "inbox-native-\(UUID())"))
    func list() -> some View {
      InboxView(state: state, actions: InboxActions()).defaultAppStorage(store)
    }
    #if os(macOS)
      let screen = OffscreenWindow(list(), width: 900, height: 640)
      defer { screen.close() }
      await screen.settleTasks()
      func faces() -> [InboxSummaryFace] { screen.allViews.compactMap { $0 as? InboxSummaryFace } }
    #else
      let host = UIHostingController(rootView: list())
      let screen = try InProcessWindow(
        controller: host, width: 375, height: 640, horizontalSizeClass: .compact)
      defer { screen.close() }
      await screen.settle()
      func faces() -> [InboxSummaryFace] { screen.views(InboxSummaryFace.self) }
    #endif
    let first = try #require(faces().first { $0.summary?.headline == "Update 0" })
    #expect(faces().count < 50)
    state.items[0].preview = "A new headline"
    state.items[0].isUnread = false
    #if os(macOS)
      screen.host.rootView = list()
      await screen.settleTasks()
    #else
      host.rootView = list()
      await screen.settle()
    #endif
    let updated = try #require(faces().first { $0.summary?.headline == "A new headline" })
    #expect(updated === first && updated.summary?.kind == "Read")
    #if os(macOS)
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      table.scrollRowToVisible(220)
      await screen.settleTasks()
      #expect(faces().contains { $0.summary?.headline == "Update 219" })
      #expect(faces().count < 50)
    #endif
  }
}
