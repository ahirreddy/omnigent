#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  extension MacSidebarCellObservationTests {
    @Test("Counts and session status marks stay in one column when the cell is reused")
    func statusColumn() throws {
      let frame = CGRect(x: 0, y: 0, width: 248, height: 32)
      let face = MacSidebarSessionFace(frame: frame)
      var session = SessionSummary(id: "active", title: "Chat", attention: .working)
      face.show(row(session), in: .init())
      face.layoutSubtreeIfNeeded()
      let activity = try #require(face.activity)
      let center = activity.frame.midX
      session.attention = .unread
      face.show(row(session), in: .init())
      face.layoutSubtreeIfNeeded()
      let unread = try #require(
        face.subviews.compactMap { $0 as? NSImageView }.first {
          !$0.isHidden
        })
      #expect(unread.frame.midX == center && unread.frame.midY == frame.midY)
      let button = MacSidebarNavigationButton(frame: frame)
      var state = SidebarViewState(list: SessionListViewState(sessions: []))
      state.inboxCount = 108
      state.list.filterCounts = [.running: 10, .needsResponse: 1]
      var actions = SidebarActions(sessions: SessionListActions())
      actions.setQuickFilter = { _ in }
      var colors = Set<NSColor>()
      for item in [SidebarNavigationItem.inbox, .filter(.running), .filter(.needsResponse)] {
        let source = try #require(
          SidebarNavigationSource(item, state: state, selection: nil, actions: actions))
        button.show(source, environment: .init(), fonts: .init(), press: {})
        button.showBadge(source.snapshotBadge)
        button.layoutSubtreeIfNeeded()
        let count = try #require(
          button.subviews.compactMap { $0 as? NSTextField }.first {
            $0.stringValue == source.snapshotBadge
          })
        #expect(abs(count.frame.midX - center) <= 0.5)
        #expect(count.frame.width >= count.intrinsicContentSize.width)
        colors.insert(try #require(count.textColor))
      }
      #expect(colors.count == 3)
    }
  }
#endif
