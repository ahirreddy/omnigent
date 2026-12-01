#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Mobile sidebar session rows", .serialized)
  struct MobileSessionRowTests {
    private let session = SessionSummary(id: "s", title: "Check the build", updatedAt: 0)
    private let now = Date(timeIntervalSince1970: 3600)

    private func makeRow(
      _ session: SessionSummary, info: SessionRowInfo = .init(), unread: Bool = false,
      requests: Int = 0, details: Set<SessionRowDetail> = [.updated]
    ) -> SessionRow {
      SessionRow(
        session: session, info: info, isUnread: unread, attention: requests, details: details,
        now: now,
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
        List { row }, width: CGFloat(width), horizontalSizeClass: width < 500 ? .compact : .regular)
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

    @Test("One native face follows attention, metadata, age, and accessibility settings on reuse")
    func reuse() {
      let face = MobileSessionFaceView()
      let title = face.title
      var environment = EnvironmentValues()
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
      environment.dynamicTypeSize = .accessibility3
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
        List { row }, width: CGFloat(width), horizontalSizeClass: width < 500 ? .compact : .regular)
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
      let window = try InProcessWindow(Color.clear)
      defer { window.close() }
      var session = session
      session.attention = .working
      let row = makeRow(session)
      let face = MobileSessionFaceView()
      window.window.addSubview(face)
      var values = EnvironmentValues()
      values.appearsActive = true
      values.scenePhase = .active
      func draw() {
        face.show(row, labels: row.nativeText(row.visibleDetails), now: now, environment: values)
      }
      values._accessibilityReduceMotion = true
      draw()
      #expect(face.indicator.spinner == nil)
      #expect(!face.indicator.symbol.isHidden && face.indicator.symbol.image != nil)
      #expect(face.accessibilityLabel?.contains("Running") == true)
      values._accessibilityReduceMotion = false
      draw()
      let spinner = try #require(face.indicator.spinner)
      #expect(spinner.isAnimating)
      face.removeFromSuperview()
      #expect(!spinner.isAnimating && face.indicator.spinner == nil)
      window.window.addSubview(face)
      #expect(face.indicator.spinner?.isAnimating == true)
      values.scenePhase = .background
      draw()
      #expect(face.indicator.spinner == nil)
    }

    @Test("One native face follows live requests, background work, failure and draft precedence")
    func activeReuse() throws {
      let window = try InProcessWindow(Color.clear)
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

    @Test("Family controls, inline rename and bulk selection keep their existing interactions")
    func eligibility() {
      var row = makeRow(session)
      #expect(row.usesMobileSessionFace)
      row.family = .nested(continues: false)
      #expect(!row.usesMobileSessionFace)
      row.family = .head(isExpanded: true, toggle: {})
      #expect(!row.usesMobileSessionFace)
      row.family = .standalone
      row.inlineRename = .init(text: .constant("New title"), commit: {}, cancel: {})
      #expect(!row.usesMobileSessionFace)
      row.inlineRename = nil
      row.isSelecting = true
      #expect(!row.usesMobileSessionFace)
      for attention in [SessionAttentionState.working, .failed, .needsYou, .unread] {
        var session = session
        session.attention = attention
        #expect(makeRow(session).usesMobileSessionFace)
      }
    }
  }
#endif
