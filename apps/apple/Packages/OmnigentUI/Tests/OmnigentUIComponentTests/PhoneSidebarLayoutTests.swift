#if os(iOS)
  import Foundation
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Foldable phone sidebar")
  struct PhoneSidebarLayoutTests {
    @Test("The closed display reveals its sidebar beneath the chat")
    func folded() {
      let layout = PhoneSidebarLayout(posture: .closed, width: 382)
      #expect(layout == .folded)
      #expect(layout.sidebarWidth(in: 382) == 358)
    }

    @Test("The unfolded portrait drawer and landscape columns use the available width")
    func unfolded() {
      let portrait = PhoneSidebarLayout(posture: .fullyOpen, width: 669)
      #expect(portrait == .drawer)
      #expect(portrait.sidebarWidth(in: 669) == 320)
      let landscape = PhoneSidebarLayout(posture: .fullyOpen, width: 951)
      #expect(landscape == .columns)
      #expect(landscape.sidebarWidth(in: 951) == 320)
      #expect(landscape.sidebarWidth(in: 867) == 320)
      #expect(PhoneSidebarLayout(posture: .partiallyOpen, width: 669) == .drawer)
    }

    @Test("Choosing a chat in a temporary drawer preserves the landscape sidebar preference")
    func visibilityAcrossRotation() {
      var visibility = PhoneSidebarVisibility()
      #expect(visibility[.columns])
      #expect(!visibility[.folded])
      visibility[.drawer] = true
      visibility[.columns] = false
      #expect(visibility[.folded])
      visibility[.folded] = false
      #expect(!visibility[.columns])
      #expect(!visibility[.drawer])
    }
  }
#endif
