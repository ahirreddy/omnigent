#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Observable
  private final class ViewerRoomFixture {
    var viewers = 2
    var split = false
    var shares = 0

    var conversation: ConversationViewState {
      let viewers = (0..<self.viewers).map {
        DetailSection(id: "viewer-\($0)", title: "Viewer \($0)", text: "Active")
      }
      return ConversationViewState(
        header: TranscriptFixture.header,
        sections: [EventSection(id: "presence", title: "Viewers", summary: "", details: viewers)])
    }
  }

  private struct ViewerRoomHarness: View {
    let fixture: ViewerRoomFixture

    var body: some View {
      let conversation = fixture.conversation
      let items = ConversationToolbarItems(
        state: conversation, extras: ConversationExtras(share: (ShareViewState(), ShareActions())),
        offersTerminal: false, tabsInTitlebar: true, isRegular: true, mode: .constant(.chat),
        showsInspector: .constant(false), showsInfo: .constant(false),
        showShare: { fixture.shares += 1 },
        titleMenu: AnyView(EmptyView()))
      AppShell(
        sidebar: SidebarFixture.state, selection: .constant(nil), searchText: .constant(""),
        actions: SidebarActions(sessions: SessionListActions()),
        tabs: (TabsState(tabs: [TabFixture.tab("a")], selectedID: "a"), TabActions())
      ) { _ in
        Group {
          if fixture.split {
            HSplitView {
              Text("Chat")
              Text("Second pane")
            }
          } else {
            Text("Chat")
          }
        }
        .toolbar { ConversationToolbar(items: items) }
        .titlebarTrailingItems(
          TitlebarTrailingItems.count(
            conversation, hasShare: true, tabsInTitlebar: true, isRegular: true))
      }
    }
  }

  extension AppShellResizeTests {
    @Test("The strip fits two and four viewers beside a chat or split")
    func viewerRoom() throws {
      let fixture = ViewerRoomFixture()
      let screen = titledShell(ViewerRoomHarness(fixture: fixture), width: 1_440)
      defer { screen.close() }
      let toolbar = try #require(screen.window.toolbar)
      var previous: (width: Int, occupied: CGFloat)?
      for (width, count, split) in [
        (1440, 2, false), (1440, 4, false), (920, 4, true), (920, 2, true), (1440, 4, true),
      ] {
        fixture.viewers = count
        fixture.split = split
        screen.window.setContentSize(CGSize(width: width, height: 700))
        screen.settle(0.4)
        let views = toolbar.items.compactMap(\.view)
        let strip = try #require(views.first)
        let controls = try #require(views.dropFirst().first)
        let gap =
          controls.convert(controls.bounds, to: nil).minX
          - strip.convert(strip.bounds, to: nil).maxX
        let presence = try #require(views.dropFirst(2).first)
        let occupied = strip.frame.width + presence.fittingSize.width
        #expect(!toolbar.items.contains(where: { !$0.isVisible }))
        #expect(toolbar.visibleItems?.contains(where: { $0.label == "Right panel" }) == true)
        #expect((18...32).contains(gap))
        if let previous {
          #expect(abs(occupied - previous.occupied - CGFloat(width - previous.width)) <= 1)
        }
        previous = (width, occupied)
      }

      let share = try #require(toolbar.visibleItems?.first { $0.label == "Share" }?.view)
      let bounds = share.convert(share.bounds, to: screen.host)
      try screen.click(CGPoint(x: bounds.midX, y: bounds.midY))
      #expect(fixture.shares == 1)
    }
  }
#endif
