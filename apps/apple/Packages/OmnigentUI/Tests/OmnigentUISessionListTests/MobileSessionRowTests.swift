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
      details: Set<SessionRowDetail> = [.updated]
    ) -> SessionRow {
      SessionRow(
        session: session, info: info, isUnread: unread, attention: 0, details: details,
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
      #expect(face.ageLabel.text == "1h")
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
      #expect(face.ageLabel.isHidden)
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
      #expect(!face.ageLabel.isHidden && face.ageLabel.text == "2h")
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
      #expect(face.ageLabel.isHidden)
    }

    @Test("Interactive family, rename, select and active rows keep their existing controls")
    func eligibility() {
      var row = makeRow(session)
      #expect(row.usesMobileQuietFace)
      row.family = .nested(continues: false)
      #expect(!row.usesMobileQuietFace)
      row.family = .head(isExpanded: true, toggle: {})
      #expect(!row.usesMobileQuietFace)
      row.family = .standalone
      row.inlineRename = .init(text: .constant("New title"), commit: {}, cancel: {})
      #expect(!row.usesMobileQuietFace)
      row.inlineRename = nil
      row.isSelecting = true
      #expect(!row.usesMobileQuietFace)
      for attention in [SessionAttentionState.working, .failed, .needsYou, .unread] {
        var session = session
        session.attention = attention
        #expect(makeRow(session).usesMobileQuietFace == (attention == .unread))
      }
    }
  }
#endif
