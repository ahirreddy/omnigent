#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @Suite("AppKit tab face")
  @MainActor
  struct MacTabFaceTests {
    @Test("Pinned and ordinary tabs in the window strip use the AppKit face")
    func windowStrip() {
      let ordinary = TabItemState(id: "session", kind: .chat, title: "Planning")
      let pinned = TabItemState(id: "page", kind: .browser, title: "Docs", isPinned: true)
      let state = TabsState(tabs: [pinned, ordinary], selectedID: "session")
      let screen = OffscreenWindow(
        TabStrip(state: state, actions: TabActions()).makeView(), width: 600,
        height: TabMetrics.stripHeight)
      defer { screen.close() }
      #expect(screen.allViews.compactMap { $0 as? MacTabFaceView }.count == 2)
    }

    @Test("A retained tab updates its title and switches activity marks without taking clicks")
    func updates() throws {
      var tab = TabItemState(id: "page", kind: .browser, title: "Loading", status: .loading)
      let view = MacTabFaceView(frame: NSRect(x: 0, y: 0, width: 174, height: TabMetrics.height))
      func update() {
        let face = MacTabFace(
          tab: tab, selected: true, shown: false, showsIcon: true,
          marks: TabFaceMarks(tab: tab, selected: true, hovered: false))
        view.show(face, environment: NativeViewContext())
        view.layoutSubtreeIfNeeded()
      }
      update()
      let title = try #require(view.subviews.compactMap { $0 as? NSTextField }.first)
      let spinner = try #require(view.subviews.compactMap { $0 as? NSProgressIndicator }.first)
      tab.title = "Page title"
      tab.status = .running
      update()
      #expect(title.stringValue == "Page title")
      #expect(view.subviews.contains { $0 === spinner })
      #expect(view.hitTest(NSPoint(x: 30, y: 15)) == nil)
      tab.status = .terminalActivity
      update()
      #expect(!view.subviews.contains { $0 === spinner })
      #expect(view.subviews.contains { $0 is LoopingLayerHost })
      tab.isPinned = true
      update()
      #expect(title.isHidden)
      #expect(!view.subviews.contains { $0 is LoopingLayerHost })
    }

    @Test("Selected, background, hovered, and pinned tabs reserve the right trailing marks")
    func trailingMarks() {
      var tab = TabItemState(id: "page", kind: .browser, title: "Page", status: .failed)
      tab.isPlayingAudio = true
      func marks(_ selected: Bool, _ hovered: Bool) -> TabFaceMarks {
        TabFaceMarks(tab: tab, selected: selected, hovered: hovered)
      }
      let current = marks(true, false)
      #expect(current.audio && current.close && current.status == .failed)
      let background = marks(false, false)
      #expect(!background.audio && !background.close && background.status == .failed)
      let hovered = marks(false, true)
      #expect(!hovered.audio && hovered.close && hovered.status == .none)
      tab.status = .none
      #expect(marks(false, false).audio)
      tab.isClosable = false
      #expect(marks(false, true).audio && !marks(false, true).close)
      tab.isPinned = true
      let pinned = marks(true, true)
      #expect(!pinned.audio && !pinned.close && pinned.status == .none)
    }
  }
#endif
