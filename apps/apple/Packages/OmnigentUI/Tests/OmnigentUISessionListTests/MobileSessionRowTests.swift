#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Mobile sidebar session rows", .serialized)
  struct MobileSessionRowTests {
    let session = SessionSummary(id: "s", title: "Check the build", updatedAt: 0)
    let now = Date(timeIntervalSince1970: 3600)

    func makeRow(
      _ session: SessionSummary, info: SessionRowInfo = .init(), unread: Bool = false,
      requests: Int = 0, details: Set<SessionRowDetail> = [.updated], live: Bool = false
    ) -> SessionRow {
      SessionRow(
        session: session, info: info, isUnread: unread, attention: requests, details: details,
        now: live ? nil : now,
        menu: .init(
          session: session, isUnread: unread, isShared: info.isShared, pinLimitReached: false,
          projects: [], actions: .init(setUnread: { _, _ in }), rename: {}, confirmDelete: {},
          confirmLeave: {}, confirmStop: {}))
    }

    @Test(
      "Idle session rows expose the same text and single accessible action surface",
      arguments: [393, 1024])
    func visibleRow(width: Int) async throws {
      var info = SessionRowInfo(harness: "codex", branch: "topic", isShared: true)
      info.goal = .init(objective: "Run the checks", status: "active")
      var row = makeRow(session, info: info, unread: true, details: [.updated, .branch])
      row.project = .init(id: "project", name: "Examples", sessionIds: [session.id])
      row.harnessIcon = .colorWhileActive
      let window = try InProcessWindow(
        view: row.makeView(), width: CGFloat(width),
        horizontalSizeClass: width < 500 ? .compact : .regular)
      defer { window.close() }
      await window.settle()
      let face = try #require(window.views(MobileSessionFaceView.self).first)
      #expect(!face.isUserInteractionEnabled)
      #expect(face.title.text == session.title)
      #expect(face.indicator.ageLabel.text == "1h")
      let labels = window.views(UILabel.self).compactMap(\.text)
      #expect(labels.contains("Active · Run the checks"))
      #expect(labels.contains("Examples · topic"))
      let element = try window.element("session-row-s")
      #expect(element.accessibilityLabel == row.accessibilityText(for: row.visibleDetails))
      #expect(element.accessibilityCustomActions?.contains { $0.name == "Mark as read" } == true)
    }

    @Test("The foldable shelf uses body-sized titles and aligns Recents before their harness icons")
    func foldableTitles() {
      var row = makeRow(session, info: SessionRowInfo(harness: "codex"))
      row.harnessIcon = .colorWhileActive
      let face = MobileSessionFaceView(frame: CGRect(x: 0, y: 0, width: 280, height: 48))
      var environment = NativeViewContext()
      func draw(_ posture: HingePosture) -> CGFloat {
        environment.hingePosture = posture
        face.show(
          row, labels: row.nativeText(row.visibleDetails), now: now, environment: environment)
        face.layoutIfNeeded()
        return face.title.font.pointSize
      }
      let standard = draw(.unavailable)
      #expect(face.title.frame.minX > 0)
      environment.isPhoneRecentSession = true
      #expect(draw(.fullyOpen) > standard)
      #expect(face.title.frame.minX == 0)
      environment.isPhoneRecentSession = false
      #expect(draw(.unavailable) == standard)
      #expect(face.title.frame.minX > 0)
    }

    @Test("One native face follows attention, metadata, age, and accessibility settings on reuse")
    func reuse() {
      let face = MobileSessionFaceView()
      let title = face.title
      var environment = NativeViewContext()
      func draw(_ row: SessionRow, at offset: TimeInterval = 0) {
        face.show(
          row, labels: row.nativeText(row.visibleDetails), now: now.addingTimeInterval(offset),
          environment: environment)
      }
      var session = session
      var info = SessionRowInfo(hasDraft: true, isDisconnected: true)
      session.attention = .unread
      session.isMuted = true
      var row = makeRow(session, info: info, unread: true)
      #expect(row.quietIndicator == .disconnected)
      draw(row)
      #expect(face.indicator.ageLabel.isHidden)
      #expect(face.accessibilityLabel?.contains("Disconnected") == true)
      info.isDisconnected = false
      row = makeRow(session, info: info, unread: true)
      #expect(row.quietIndicator == .unread)
      draw(row)
      session.attention = .idle
      row = makeRow(session, info: info)
      #expect(row.quietIndicator == .draft)
      draw(row)
      info.hasDraft = false
      row = makeRow(session, info: info)
      #expect(row.quietIndicator == .muted)
      draw(row)
      session.isMuted = false
      row = makeRow(session, info: info)
      #expect(row.quietIndicator == .age)
      draw(row, at: 3600)
      #expect(!face.indicator.ageLabel.isHidden && face.indicator.ageLabel.text == "2h")
      let normal = face.idealSize.height
      environment.dynamicTypeSize = .init(.accessibilityExtraLarge)
      environment.layoutDirection = .rightToLeft
      draw(row)
      #expect(face.idealSize.height > normal)
      #expect(face.effectiveUserInterfaceLayoutDirection == .rightToLeft)
      #expect(face.title === title)
      row = makeRow(session, details: [])
      #expect(row.quietIndicator == .none)
      draw(row)
      #expect(face.indicator.ageLabel.isHidden)
    }

    @Test(
      "Active rows retain their request badge, goal and VoiceOver actions", arguments: [393, 1024])
    func requests(width: Int) async throws {
      var session = session
      session.attention = .needsYou
      var info = SessionRowInfo(hasDraft: true)
      info.goal = .init(objective: "Run the checks", status: "active")
      let row = makeRow(session, info: info, unread: true, requests: 4)
      let window = try InProcessWindow(
        view: row.makeView(), width: CGFloat(width),
        horizontalSizeClass: width < 500 ? .compact : .regular)
      defer { window.close() }
      await window.settle()
      let face = try #require(window.views(MobileSessionFaceView.self).first)
      #expect(face.indicator.ageLabel.isHidden && face.indicator.symbol.isHidden)
      let labels = window.views(UILabel.self).compactMap(\.text)
      #expect(labels.contains("Needs you"))
      #expect(labels.contains("4"))
      #expect(labels.contains("Active · Run the checks"))
      let element = try window.element("session-row-s")
      #expect(element.accessibilityLabel == row.accessibilityText(for: row.visibleDetails))
      #expect(element.accessibilityLabel?.contains("Needs you, 4 requests") == true)
      #expect(element.accessibilityCustomActions?.contains { $0.name == "Mark as read" } == true)
    }

    @Test("The running glyph respects reduced motion, scene activity and window attachment")
    func runningMotion() throws {
      let window = try InProcessWindow(view: UIView())
      defer { window.close() }
      var session = session
      session.attention = .working
      let row = makeRow(session)
      let face = MobileSessionFaceView()
      window.window.addSubview(face)
      var values = NativeViewContext()
      values.appearsActive = true
      values.windowIsActive = true
      func draw() {
        face.show(row, labels: row.nativeText(row.visibleDetails), now: now, environment: values)
      }
      values.accessibilityReduceMotion = true
      draw()
      #expect(face.indicator.spinner == nil)
      #expect(!face.indicator.symbol.isHidden && face.indicator.symbol.image != nil)
      #expect(face.accessibilityLabel?.contains("Running") == true)
      values.accessibilityReduceMotion = false
      draw()
      let spinner = try #require(face.indicator.spinner)
      #expect(spinner.isAnimating)
      face.removeFromSuperview()
      #expect(!spinner.isAnimating && face.indicator.spinner == nil)
      window.window.addSubview(face)
      #expect(face.indicator.spinner?.isAnimating == true)
      values.windowIsActive = false
      draw()
      #expect(face.indicator.spinner == nil)
    }

    @Test("One native face follows live requests, background work, failure and draft precedence")
    func activeReuse() throws {
      let window = try InProcessWindow(view: UIView())
      defer { window.close() }
      var session = session
      session.attention = .working
      var info = SessionRowInfo(hasDraft: true)
      info.backgroundOnly = true
      let face = MobileSessionFaceView()
      window.window.addSubview(face)
      func draw(unread: Bool = false, requests: Int = 0) {
        let row = makeRow(session, info: info, unread: unread, requests: requests)
        face.show(row, labels: row.nativeText(row.visibleDetails), now: now, environment: .init())
      }
      draw()
      #expect(face.indicator.spinner == nil && !face.indicator.symbol.isHidden)
      #expect(face.accessibilityLabel?.contains("Working in the background") == true)
      draw(unread: true)
      #expect(face.indicator.symbol.isHidden && face.indicator.ageLabel.isHidden)
      #expect(face.accessibilityLabel?.contains("Unread") == true)
      session.attention = .failed
      draw()
      #expect(!face.indicator.symbol.isHidden)
      #expect(face.accessibilityLabel?.contains("Failed") == true)
      session.attention = .needsYou
      draw(requests: 2)
      #expect(face.accessibilityLabel?.contains("2 requests") == true)
      let count = try #require(window.views(UILabel.self).first { $0.text == "2" })
      #expect(!count.isHidden)
      draw(requests: 1)
      #expect(count.isHidden)
      #expect(face.accessibilityLabel?.contains("requests") == false)
      session.attention = .idle
      draw()
      #expect(!face.indicator.symbol.isHidden)
      #expect(face.accessibilityLabel?.contains("Draft") == true)
      info.hasDraft = false
      draw()
      #expect(!face.indicator.ageLabel.isHidden && face.indicator.ageLabel.text == "1h")
    }

  }

  extension MobileSessionRowTests {
    @Test("Standalone family controls remain separate from the checked row")
    func standaloneControls() async throws {
      var row = makeRow(session)
      var toggles = 0
      row.family = .head(isExpanded: true, toggle: { toggles += 1 })
      row.isSelecting = true
      row.isChecked = true
      let window = try InProcessWindow(view: row.makeView())
      defer { window.close() }
      await window.settle()
      let face = try #require(window.views(MobileSessionFaceView.self).first)
      #expect(face.isAccessibilityElement && face.accessibilityTraits.contains(.selected))
      try await window.activate("session-family-toggle-s")
      #expect(toggles == 1)
    }

    @Test("A standalone row edits the caller's binding and commits once on Return")
    func standaloneEditor() async throws {
      var row = makeRow(session)
      var begins = 0
      var draft = "New title"
      var saves: [String] = []
      row.beginInlineRename = { begins += 1 }
      let window = try InProcessWindow(view: row.makeView())
      defer { window.close() }
      await window.settle()
      let cell = try #require(window.views(MobileRecentSessionCell.self).first)
      let face = try #require(window.views(MobileSessionFaceView.self).first)
      cell.startEditing()
      #expect(begins == 1 && face.titleEditor == nil)
      row.inlineRename = .init(
        text: NativeValue(get: { draft }, set: { draft = $0 }), commit: { saves.append(draft) },
        cancel: {})
      cell.show(row.standaloneSource, environment: .init())
      let field = try #require(face.titleEditor)
      #expect(field.text == draft && !face.isAccessibilityElement)
      #expect(cell.menuConfiguration() == nil)
      field.text = "Edited"
      field.sendActions(for: .editingChanged)
      #expect(draft == "Edited")
      cell.show(row.standaloneSource, environment: .init())
      #expect(face.titleEditor === field)
      field.becomeFirstResponder()
      #expect(field.delegate?.textFieldShouldReturn?(field) == true)
      #expect(saves == ["Edited"])
      row.inlineRename = nil
      cell.show(row.standaloneSource, environment: .init())
      #expect(face.isAccessibilityElement && face.titleEditor == nil)
      #expect(cell.menuConfiguration() != nil)
    }
  }
  extension MobileSessionRowTests {
    @Test("Attached live session ages update together and stop after reuse or detachment")
    func liveAge() throws {
      let screen = try InProcessWindow(view: UIView())
      defer { screen.close() }
      let window = screen.window
      let first = MobileSessionFaceView()
      let second = MobileSessionFaceView()
      var environment = NativeViewContext()
      environment.windowIsActive = true
      let clock = MobileSessionAgeClock.shared
      let session = SessionSummary(id: "aged", title: "Joined session", updatedAt: 0)
      let row = makeRow(session, live: true)
      func show(_ view: MobileSessionFaceView, _ row: SessionRow) {
        view.show(
          row, labels: row.nativeText(row.visibleDetails), now: now, environment: environment)
      }
      for view in [first, second] {
        window.addSubview(view)
        show(view, row)
      }
      let later = now.addingTimeInterval(3600)
      clock.refresh(at: later)
      #expect(first.indicator.ageLabel.text == "2h")
      #expect(second.indicator.ageLabel.text == "2h")
      second.removeFromSuperview()
      show(first, makeRow(session))
      clock.refresh(at: later.addingTimeInterval(3600))
      #expect(first.indicator.ageLabel.text == "1h")
      #expect(second.indicator.ageLabel.text == "2h")
      window.addSubview(second)
      #expect(
        second.indicator.ageLabel.text == RelativeTime.short(session.updatedDate, now: Date()))
      #expect(second.accessibilityLabel == row.accessibilityText(for: row.visibleDetails))
      environment.windowIsActive = false
      show(second, row)
      clock.refresh(at: later)
      #expect(second.indicator.ageLabel.text == "1h")
      environment.windowIsActive = true
      var active = session
      active.attention = .working
      let activeRow = makeRow(active, live: true)
      show(second, activeRow)
      clock.refresh(at: later)
      #expect(second.indicator.ageLabel.isHidden)
      #expect(
        second.accessibilityLabel == activeRow.accessibilityText(for: activeRow.visibleDetails))
    }

    @Test(
      "A scrolled sidebar retains its native session, selection and position as attention changes",
      arguments: [393, 1024])
    func liveRowRetention(width: Int) async throws {
      let sessions = (0..<100).map {
        SessionSummary(id: "r\($0)", title: "Row \($0)", updatedAt: Int64(1000 - $0))
      }
      let state = SidebarViewState(list: .init(sessions: sessions))
      let live = LiveRow()
      var actions = SidebarActions(sessions: .init())
      actions.live = .init(
        row: { id, _ in live.row?.session.id == id ? live.row : nil }, counts: { .init() })
      let sidebar = SidebarView(
        state: state,
        selection: NativeValue(get: { live.selection }, set: { live.selection = $0 }),
        searchText: .constant(""), actions: actions)
      let screen = try InProcessWindow(
        view: sidebar.makeView(), width: CGFloat(width), height: 520,
        horizontalSizeClass: width == 393 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let scroll = try #require(
        screen.views(UIScrollView.self).first { $0.contentSize.height > 1500 })
      scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height / 2), animated: false)
      await screen.settle()
      let original = try #require(visibleFace(in: scroll, screen: screen))
      let session = try #require(sessions.first { $0.title == original.title.text })
      live.selection = .session(session.id)
      await screen.settle()
      let point = original.convert(CGPoint.zero, to: screen.window)
      let offset = scroll.contentOffset.y
      live.row = SidebarRowContent(session: session)
      for attention in [SessionAttentionState.working, .idle] {
        live.row?.session.attention = attention
        await screen.settle()
        #expect(visibleFace(in: scroll, screen: screen) === original)
        #expect(original.indicator.ageLabel.isHidden == (attention == .working))
        #expect(live.selection == .session(session.id))
        #expect(abs(scroll.contentOffset.y - offset) < 1)
        #expect(abs(original.convert(CGPoint.zero, to: screen.window).y - point.y) < 1)
      }
    }

    private func visibleFace(in scroll: UIScrollView, screen: InProcessWindow)
      -> MobileSessionFaceView?
    {
      let center = CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY)
      let cell: UIView?
      if let table = scroll as? UITableView, let path = table.indexPathForRow(at: center) {
        cell = table.cellForRow(at: path)
      } else if let list = scroll as? UICollectionView,
        let path = list.indexPathForItem(at: center)
      {
        cell = list.cellForItem(at: path)
      } else {
        return nil
      }
      guard let cell else { return nil }
      return screen.views(MobileSessionFaceView.self).first { $0.isDescendant(of: cell) }
    }

    @MainActor @Observable final class LiveRow {
      var row: SidebarRowContent?
      var selection: SidebarDestination?
    }
  }
#endif
