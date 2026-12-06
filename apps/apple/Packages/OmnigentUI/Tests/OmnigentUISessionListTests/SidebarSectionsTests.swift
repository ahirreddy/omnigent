import Foundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

@Suite("Sidebar grouping")
struct SidebarSectionsTests {
  @Test("Recents take the latest root conversations across projects and pins")
  func recents() {
    var archived = SessionSummary(id: "archived", title: "Archived", updatedAt: 1200)
    archived.isArchived = true
    var run = SessionSummary(id: "run", title: "Scheduled run", updatedAt: 1100)
    run.isAutomationRun = true
    let draft = SessionSummary(id: "draft", title: "Draft", updatedAt: 850)
    let pin = SessionSummary(id: "pin", title: "Pinned", updatedAt: 800, isPinned: true)
    let oldPin = SessionSummary(id: "old-pin", title: "Older pin", updatedAt: 10, isPinned: true)
    var state = FamilyFixture.state([oldPin, pin, archived, run, draft] + FamilyFixture.sessions)
    state.nestedDrafts[draft.id] = FamilyFixture.coordinator.id
    state.projects = [
      SessionProject(id: "project", name: "Project", sessionIds: [FamilyFixture.solo.id])
    ]
    #expect(SidebarSections.recents(state).map(\.id) == ["pin", "solo", "coord", "old-pin"])
    #expect(SidebarSections.recents(state, limit: 2).map(\.id) == ["pin", "solo"])
  }

  @Test("status grouping keeps Pinned on top and uses the web's buckets")
  func statusSections() {
    var state = PreviewData.sidebar
    state.display.groupBy = .status
    let sections = SidebarSections.sections(state)
    #expect(
      sections.map(\.title) == ["Pinned", "Needs attention", "Unread", "Working", "Done"])
    let ids = Dictionary(uniqueKeysWithValues: sections.map { ($0.title, $0.sessions.map(\.id)) })
    #expect(ids["Pinned"] == ["sess_p1"])
    // Pending and failed share a bucket; unread wins over a draft.
    #expect(ids["Needs attention"] == ["sess_a2", "sess_a3"])
    #expect(ids["Unread"] == ["sess_y1"])
    #expect(sections[1].showsDisplayMenu)
  }

  @Test("status grouping keeps an empty Working section")
  func statusKeepsWorking() {
    var state = PreviewData.sidebar
    state.display.groupBy = .status
    state.list.sessions = state.list.sessions.filter { $0.attention != .working }
    #expect(
      SidebarSections.sections(state).first { $0.title == "Working" }?.sessions.isEmpty == true)
  }

  @Test("date and harness grouping use the web's titles and order")
  func dateAndHarnessSections() {
    var state = PreviewData.sidebar
    state.display.groupBy = .updated
    #expect(
      SidebarSections.sections(state).map(\.title) == [
        "Pinned", "Updated today", "Updated yesterday", "Updated in the last 7 days",
        "Updated in the last 30 days", "Updated earlier",
      ])
    state.display.groupBy = .harness
    let harness = SidebarSections.sections(state).dropFirst().map(\.title)
    #expect(harness == harness.sorted { $0.localizedCompare($1) == .orderedAscending })
  }

  @Test("date buckets follow local midnights, seven and thirty days back inclusive")
  func dateBuckets() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let now = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 9)))
    let daysAgo = { (days: Int) in
      calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
    }
    let bucket = SidebarSections.DateBuckets(now: now, calendar: calendar).bucket(for:)
    #expect(bucket(daysAgo(0)) == "today")
    #expect(bucket(daysAgo(0).addingTimeInterval(-1)) == "yesterday")
    #expect(bucket(daysAgo(7)) == "in the last 7 days")
    #expect(bucket(daysAgo(8)) == "in the last 30 days")
    #expect(bucket(daysAgo(30)) == "in the last 30 days")
    #expect(bucket(daysAgo(30).addingTimeInterval(-1)) == "earlier")
  }
}

#if os(macOS)
  extension SidebarSectionsTests {
    @Test("The table reuses grouped rows until a row, status or local date changes")
    @MainActor func retainedGrouping() throws {
      let groups = MacSidebarGroups()
      let behavior = SidebarBehavior()
      var state = FamilyFixture.state()
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
      func current() -> MacSidebarGroups.Snapshot {
        let next = groups.snapshot(state, behavior: behavior, calendar: calendar)
        #expect(
          next.sections == SidebarSections.sections(behavior.holding(state), calendar: calendar))
        return next
      }

      state.display.groupBy = .status
      let status = current()
      state.collapsedFamilies.insert("coord")
      #expect(current() === status)
      state.list.unreadIds.insert("solo")
      let unread = current()
      #expect(unread !== status)
      #expect(
        unread.sections.first(where: { $0.title == "Unread" })?.sessions.contains(
          FamilyFixture.solo) == true)

      state.display.groupBy = .updated
      state.list.now = Date(timeIntervalSince1970: 1_000_000)
      let dated = current()
      state.list.now = try #require(state.list.now).addingTimeInterval(60)
      #expect(current() === dated)
      state.list.now = try #require(state.list.now).addingTimeInterval(86_400)
      #expect(current() !== dated)
      calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
      let local = current()
      state.list.sessions[0].updatedAt += 1
      #expect(current() !== local)
      state.display.groupBy = .harness
      let harness = current()
      state.rowInfo["solo", default: .init()].harness = "codex"
      #expect(current() !== harness)
    }
  }
#endif
