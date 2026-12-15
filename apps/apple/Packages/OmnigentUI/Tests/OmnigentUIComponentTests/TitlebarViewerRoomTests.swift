#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Observation
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Observable
  private final class ViewerRoomFixture {
    let observation = NativeObservation()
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

  extension ViewerRoomFixture {
    func makeView() -> NSView {
      AppShell(
        sidebar: SidebarFixture.state, selection: .constant(nil), searchText: .constant(""),
        actions: SidebarActions(sessions: SessionListActions()),
        tabs: (TabsState(tabs: [TabFixture.tab("a")], selectedID: "a"), TabActions())
      ) { [self] _, context in
        let content = NativeSlot(frame: .zero)
        self.observation.start { [weak self] in
          (self?.conversation, self?.split)
        } deliver: { [weak self, weak content] state, split in
          guard let content, let state else { return }
          let items = ConversationToolbarItems(
            state: state, extras: ConversationExtras(share: (ShareViewState(), ShareActions())),
            offersTerminal: false, tabsInTitlebar: true, isRegular: true, mode: .constant(.chat),
            showsInspector: .constant(false), showsInfo: .constant(false),
            showShare: { [weak self] in self?.shares += 1 }, titleMenu: { [] })
          context.publishConversationToolbar?(items)
          context.titlebarTrailingItems?(
            TitlebarTrailingItems.count(
              state, hasShare: true, tabsInTitlebar: true, isRegular: true))
          let chat = NSTextField(labelWithString: "Chat")
          if split == true {
            let pair = NSSplitView()
            pair.isVertical = true
            pair.addArrangedSubview(chat)
            pair.addArrangedSubview(NSTextField(labelWithString: "Second pane"))
            content.content = pair
          } else {
            content.content = chat
          }
        }
        return content
      }.makeView()
    }
  }

  extension AppShellResizeTests {
    @Test("The strip fits two and four viewers beside a chat or split")
    func viewerRoom() async throws {
      let fixture = ViewerRoomFixture()
      let screen = titledShell(fixture.makeView(), width: 1_440)
      defer { screen.close() }
      let toolbar = try #require(screen.window.toolbar)
      var previous: (width: Int, occupied: CGFloat)?
      for (width, count, split) in [
        (1440, 2, false), (1440, 4, false), (920, 4, true), (920, 2, true), (1440, 4, true),
      ] {
        fixture.viewers = count
        fixture.split = split
        screen.window.setContentSize(CGSize(width: width, height: 700))
        await screen.settleTasks()
        let strip = try #require(
          toolbar.items.first { $0.itemIdentifier.rawValue == "workspace.tabs" }?.view)
        let controls = try #require(
          toolbar.items.first { $0.itemIdentifier.rawValue == "workspace.controls" }?.view)
        let gap =
          controls.convert(controls.bounds, to: nil).minX
          - strip.convert(strip.bounds, to: nil).maxX
        let presence = try #require(
          toolbar.items.first { $0.itemIdentifier.rawValue == "workspace.actions" }?.view)
        let occupied = strip.frame.width + presence.fittingSize.width
        let controlsOnScreen = toolbar.items.filter {
          $0.itemIdentifier.rawValue != "workspace.separator"
        }
        #expect(controlsOnScreen.allSatisfy { $0.isVisible })
        #expect(
          screen.visibleToolbarControls.contains {
            $0.accessibilityIdentifier() == "toggle-inspector"
          })
        #expect((18...32).contains(gap))
        if let previous {
          #expect(abs(occupied - previous.occupied - CGFloat(width - previous.width)) <= 1)
        }
        previous = (width, occupied)
      }

      let share = try #require(
        screen.visibleToolbarControls.first { $0.accessibilityIdentifier() == "header-share" })
      let bounds = share.convert(share.bounds, to: screen.host)
      try screen.click(CGPoint(x: bounds.midX, y: bounds.midY))
      #expect(fixture.shares == 1)
    }
  }
#endif
