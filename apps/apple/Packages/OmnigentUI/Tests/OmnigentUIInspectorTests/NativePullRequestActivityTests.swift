import OmnigentViewTesting
import SwiftUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTextReading
#else
  import UIKit
#endif

@MainActor
@Suite("Pull request activity")
struct NativePullRequestActivityTests {
  private let providerURL = URL(string: "https://example.test/p/1")

  private func event() -> PullRequestTimelineRow {
    .init(
      id: "event", kind: .forcePush(previousSHA: "cafefeed12"), author: "Contributor",
      date: Date(timeIntervalSince1970: 100), sha: "abcd12345", message: "Rebase the branch",
      url: providerURL)
  }

  @Test("A mixed feed preserves provider order for ties and puts undated activity last")
  func feedOrdering() {
    var state = PullRequestDetailViewState(
      url: "https://example.test/p/1", title: "Review", numberLabel: "#1", status: .open,
      context: "project", providerName: "Provider")
    let dated = event().date
    state.comments = [
      .init(id: "undated", author: "Reviewer", date: nil, body: "", url: nil),
      .init(id: "second", author: "Reviewer", date: dated, body: "", url: nil),
      .init(id: "first", author: "Reviewer", date: dated, body: "", url: nil),
    ]
    #expect(state.feed.map(\.id) == ["comment-undated", "comment-second", "comment-first"])
    var undated = event()
    undated.id = "undated"
    undated.date = nil
    state.timeline = [undated, event()]
    #expect(
      state.feed.map(\.id) == [
        "comment-second", "comment-first", "event-event", "comment-undated", "event-undated",
      ])
  }

  @Test("A force push retains the previous and current commit, even without a link")
  func eventParts() {
    let linked = PullRequestActivity(event: event())
    #expect(linked.parts.map(\.text) == ["Contributor", "force-pushed", "from", "cafefee", "to"])
    #expect(
      linked.link == "abcd123" && linked.fullSHA == "abcd12345"
        && linked.previousSHA == "cafefeed12")
    var unlinked = event()
    unlinked.url = nil
    #expect(PullRequestActivity(event: unlinked).parts.last?.text == "abcd123")
    unlinked.sha = nil
    #expect(PullRequestActivity(event: unlinked).parts.last?.text == "the branch")
  }

  @Test("The metadata, message and actionable commit fit narrow and right-to-left layouts")
  func geometry() throws {
    let style = PullRequestActivityStyle(EnvironmentValues())
    let activity = PullRequestActivity(event: event())
    let content = PullRequestActivityFace.Content(activity, style: style, dateText: "1 hour ago")
    let narrow = PullRequestActivityLayout(width: 170, content: content)
    let wide = PullRequestActivityLayout(width: 640, content: content)
    #expect(narrow.size.height > wide.size.height)
    #expect(!narrow.heading.intersects(narrow.action) && !narrow.age.intersects(narrow.message))
    #expect(wide.action.minX >= wide.heading.maxX && wide.age.minX >= wide.action.maxX)
    var mirrored = EnvironmentValues()
    mirrored.layoutDirection = .rightToLeft
    let rtl = PullRequestActivityFace.Content(
      activity, style: .init(mirrored), dateText: "1 hour ago")
    let reflected = PullRequestActivityLayout(width: 640, content: rtl)
    #expect(abs(reflected.action.maxX - (640 - wide.action.minX)) < 0.5)
  }

  @Test("The mixed feed keeps the Markdown tools, author metadata and current provider action")
  func mountedFeed() async throws {
    let origin = try #require(providerURL)
    var state = PullRequestDetailViewState(
      url: origin.absoluteString, title: "Review", numberLabel: "#1", status: .open,
      context: "project", providerName: "Provider")
    state.comments = [
      .init(
        id: "comment", author: "Reviewer", date: Date(timeIntervalSince1970: 50),
        body: "**Review note**", url: providerURL)
    ]
    state.timeline = [event()]
    var extras = PullRequestPanelExtras()
    extras.commentTools = { _ in AnyView(Text("Review actions")) }
    var opened: [URL] = []
    func timeline() -> PullRequestCommentsView {
      PullRequestCommentsView(state: state, extras: extras, open: { opened.append($0) })
    }
    #if os(macOS)
      let screen = OffscreenWindow(timeline(), width: 520, height: 400)
      defer { screen.close() }
      await screen.settleTasks()
      func faces() -> [PullRequestActivityFace] {
        screen.allViews.compactMap { $0 as? PullRequestActivityFace }
      }
      #expect(
        try screen.shows("Review note") && screen.shows("Review actions")
          && screen.shows("Reviewer"))
    #else
      let host = UIHostingController(rootView: timeline())
      let screen = try InProcessWindow(
        controller: host, width: 340, height: 400, horizontalSizeClass: .compact)
      defer { screen.close() }
      await screen.settle()
      func faces() -> [PullRequestActivityFace] { screen.views(PullRequestActivityFace.self) }
    #endif
    let first = try #require(faces().first { $0.content?.activity.message == "Rebase the branch" })
    #expect(faces().contains { $0.content?.activity.isComment == true })
    #expect(first.linkButton.bounds.width > 0)
    #expect(faces().allSatisfy { $0.bounds.height > 0 && $0.bounds.width > 0 })
    let next = origin.appendingPathComponent("new")
    state.timeline[0].url = next
    #if os(macOS)
      screen.host.rootView = timeline()
      await screen.settleTasks()
      first.linkButton.performClick(nil)
    #else
      host.rootView = timeline()
      await screen.settle()
      first.linkButton.sendActions(for: .touchUpInside)
    #endif
    #expect(faces().contains { $0 === first } && opened == [next])
  }

  #if os(macOS)

    @Test("A revisited comment reuses its card and reads current edits, width, style and actions")
    func revisitedComment() async throws {
      let origin = try #require(providerURL)
      var state = PullRequestDetailViewState(
        url: origin.absoluteString, title: "Review", numberLabel: "#1", status: .open,
        context: "project", providerName: "Provider")
      state.comments = (0..<36).map { index in
        .init(
          id: "comment-\(index)", author: "Reviewer",
          date: Date(timeIntervalSince1970: Double(index)),
          body: "Original \(index)", url: origin)
      }
      var mirrored = false
      var actions: [URL] = []
      func view() -> some View {
        var extras = PullRequestPanelExtras()
        let label = mirrored ? "Updated actions" : "Original actions"
        extras.commentTools = { _ in AnyView(Text(label)) }
        return PullRequestCommentsView(state: state, extras: extras, open: { actions.append($0) })
          .environment(\.layoutDirection, mirrored ? .rightToLeft : .leftToRight)
      }
      let screen = OffscreenWindow(view(), width: 470, height: 250)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.allViews.compactMap { $0 as? MacPRActivityTable }.first)
      func card() -> MacPRCommentCell? {
        table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacPRCommentCell
      }
      table.scrollRowToVisible(0)
      await screen.settleTasks()
      let original = try #require(card())
      let width = original.bounds.width
      table.scrollRowToVisible(18)
      await screen.settleTasks()
      let next = origin.appendingPathComponent("edit")
      state.comments[0].url = next
      state.comments[0].body = "**Changed content**"
      mirrored = true
      screen.window.setContentSize(NSSize(width: 350, height: 250))
      screen.host.rootView = view()
      await screen.settleTasks()
      table.scrollRowToVisible(0)
      await screen.settleTasks()
      #expect(card() === original && original.bounds.width < width)
      #expect(try screen.shows("Changed content") && screen.shows("Updated actions"))
      let header = try #require(
        screen.allViews.compactMap { $0 as? PullRequestActivityFace }
          .first { $0.isDescendant(of: original) })
      #expect(header.content?.style.rtl == true)
      header.linkButton.performClick(nil)
      #expect(actions == [next])
    }

    @Test("Opening a long activity feed prepares its newest comments first")
    func initialViewport() async throws {
      var state = PullRequestDetailViewState(
        url: "https://example.test/p/1", title: "Review", numberLabel: "#1", status: .open,
        context: "project", providerName: "Provider")
      state.comments = (0..<120).map { index in
        .init(
          id: String(index), author: "Reviewer", date: Date(timeIntervalSince1970: Double(index)),
          body: "Comment \(index)", url: nil)
      }
      var prepared: Set<String> = []
      var extras = PullRequestPanelExtras()
      extras.commentTools = { id in
        prepared.insert(id)
        return nil
      }
      let screen = OffscreenWindow(
        PullRequestCommentsView(state: state, extras: extras, open: nil),
        width: 460, height: 320)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.allViews.compactMap { $0 as? MacPRActivityTable }.first)
      #expect(NSMaxRange(table.rows(in: table.visibleRect)) == 120)
      #expect(prepared.contains("119") && !prepared.contains("0"))
    }

    @Test("Reading older activity stays put on append, while a pinned reader follows")
    func scrollPosition() async throws {
      var state = PullRequestDetailViewState(
        url: "https://example.test/p/1", title: "Review", numberLabel: "#1", status: .open,
        context: "project", providerName: "Provider")
      func change(_ index: Int) -> PullRequestTimelineRow {
        .init(
          id: "change-\(index)", kind: .commit, author: "Contributor",
          date: Date(timeIntervalSince1970: Double(index)), sha: "a1b2c3d",
          message: "Update \(index)", url: providerURL)
      }
      state.timeline = (0..<100).map(change)
      func view() -> PullRequestCommentsView {
        PullRequestCommentsView(state: state, extras: .init(), open: nil)
      }
      let screen = OffscreenWindow(view(), width: 400, height: 320)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.allViews.compactMap { $0 as? MacPRActivityTable }.first)
      func lastVisible() -> Int { NSMaxRange(table.rows(in: table.visibleRect)) - 1 }
      #expect(lastVisible() == 99)
      table.scrollRowToVisible(26)
      await screen.settleTasks()
      let reading = lastVisible()
      #expect(reading < 99)
      state.timeline.append(change(100))
      screen.host.rootView = view()
      await screen.settleTasks()
      #expect(lastVisible() == reading)
      table.scrollRowToVisible(100)
      await screen.settleTasks()
      state.timeline.append(change(101))
      screen.host.rootView = view()
      await screen.settleTasks()
      #expect(lastVisible() == 101)
    }
  #endif
}
