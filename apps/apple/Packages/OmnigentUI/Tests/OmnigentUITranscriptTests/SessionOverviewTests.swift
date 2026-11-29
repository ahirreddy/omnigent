import OmnigentWorkspaceUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI

  @testable import OmnigentUITestSupport
#endif

/// The session overview (the web's `session_overview`): the cost chip, the overview's rows read
/// from the core's usage section, and the agents' cost tags.
@Suite("Session overview", .serialized)
@MainActor
struct SessionOverviewTests {
  private func usage(
    cost: String? = "$0.05", models: String? = "dear\t$0.05\nfree\t", tokens: String? = "12400"
  )
    -> EventSection
  {
    var details: [DetailSection] = []
    if let cost {
      details.append(DetailSection(id: "overview_cost", title: "Session cost", text: cost))
    }
    if let models {
      details.append(DetailSection(id: "overview_models", title: "Cost by model", text: models))
    }
    if let tokens {
      details.append(DetailSection(id: "overview_tokens", title: "Tokens", text: tokens))
    }
    return EventSection(id: "usage", title: "Usage", summary: "", details: details)
  }

  @Test("the overview reads the session's cost, each model's and the tokens")
  func reading() {
    let overview = SessionOverviewReading(usage())
    #expect(overview.cost == "$0.05")
    #expect(overview.models.map(\.model) == ["dear", "free"])
    #expect(overview.models.map(\.cost) == ["$0.05", ""], "an unpriced model shows no cost")
    #expect(overview.tokens == 12_400)
    #expect(SessionOverviewReading.tokens(842) == "842")
    #expect(SessionOverviewReading.tokens(12_400) == "12.4K")
    let empty = SessionOverviewReading(nil)
    #expect(empty.cost == nil && empty.models.isEmpty && empty.tokens == nil)
  }

  #if os(macOS)
    private func chip(_ offers: Bool, sections: [EventSection]) -> OffscreenWindow<AnyView> {
      var state = PreviewData.conversation
      state.sections = sections
      return transcriptScreen(
        SessionCostChip(state: state, costs: nil).environment(\.offersSessionOverview, offers),
        width: 200, height: 60)
    }

    @Test("A wide session docks its overview and gives the workspace precedence")
    func wideOverview() throws {
      let suite = "overview-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      func showsDock(width: CGFloat, workspace: Bool = false, offered: Bool = true) throws -> Bool {
        let chrome = SessionChrome(
          state: PreviewData.conversation, extras: ConversationExtras(),
          actions: ConversationActions(), mode: .constant(.chat),
          showsInspector: .constant(workspace),
          inspectorTab: .constant(.files), fork: .constant(nil))
        var contentWidth: CGFloat = 0
        let screen = transcriptScreen(
          Text("Conversation").frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGFloat.self) {
              $0.size.width
            } action: {
              contentWidth = $0
            }
            .sessionChrome(chrome).modifier(SessionOverviewWindowWidth())
            .environment(\.offersSessionOverview, offered).defaultAppStorage(defaults),
          width: width, height: 540)
        defer { screen.close() }
        let shown = try screen.shows("Session overview")
        if !workspace { #expect(contentWidth == width - (shown ? 256 : 0)) }
        return shown
      }
      #expect(try showsDock(width: 1_280))
      #expect(try !showsDock(width: 1_279))
      #expect(try !showsDock(width: 1_280, workspace: true))
      #expect(try !showsDock(width: 1_280, offered: false))
      defaults.set("closed", forKey: "omnigent:session-overview-docked")
      #expect(try !showsDock(width: 1_280))
    }

    @Test("Files changed and Lines show while the workspace has changes; Lines once counted")
    func changeRows() throws {
      let counted = ChangesList(
        files: [
          ChangedFile(path: "a.swift", status: .modified, linesAdded: 10, linesRemoved: 4),
          ChangedFile(path: "b.swift", status: .created),
        ],
        totals: ChangeTotals(created: 1, modified: 1, linesAdded: 10, linesRemoved: 4))
      let rows = transcriptScreen(
        Form { SessionOverviewChangeRows(list: counted) }, width: 320, height: 160)
      defer { rows.close() }
      for text in ["Files changed", "2", "Lines", "+10", "\u{2212}4"] {
        #expect(try rows.shows(text), "\(text)")
      }
      let uncounted = ChangesList(
        files: [ChangedFile(path: "a.swift", status: .modified)], totals: ChangeTotals(modified: 1))
      let plain = transcriptScreen(
        Form { SessionOverviewChangeRows(list: uncounted) }, width: 320, height: 160)
      defer { plain.close() }
      #expect(try plain.shows("Files changed"))
      #expect(try !plain.shows("Lines"))
      let clean = transcriptScreen(
        Form {
          SessionOverviewChangeRows(list: ChangesList(files: [], totals: ChangeTotals()))
          Text("Tokens")
        }, width: 320, height: 160)
      defer { clean.close() }
      #expect(try !clean.shows("Files changed"))
    }

    @Test("the chip shows the session's cost only where the server offers the overview")
    func chipShows() throws {
      let offered = chip(true, sections: [usage()])
      defer { offered.close() }
      #expect(try offered.shows("$0.05"))
      let unknown = chip(true, sections: [])
      defer { unknown.close() }
      #expect(try unknown.shows("\u{2014}"))
      let off = chip(false, sections: [usage()])
      defer { off.close() }
      #expect(try !off.shows("$0.05"))
    }
  #endif
}
