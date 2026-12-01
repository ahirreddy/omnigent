#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("UIKit work folds", .serialized)
  @MainActor
  struct TranscriptCollectionFoldTests {
    @Test(
      "A history fold reuses its UIKit button and creates detail content only while open",
      arguments: [false, true])
    func workedFold(regular: Bool) async throws {
      let conversation = collectionSession(turns: 0)
      conversation.state.rows = [
        TranscriptFixture.user("u1", "Short?"),
        TranscriptFixture.toolCall("t1"),
        TranscriptFixture.answer("a1", "Yes.", responseID: "resp-1"),
      ]
      let screen = try await collectionScreen(
        conversation,
        size: CGSize(width: regular ? 834 : 320, height: 840),
        layoutWidth: regular ? .regular : .compact)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      #expect(controller.cellKind(at: index) == .native(.worked))
      let cell = try #require(controller.realizedHost(at: index) as? TranscriptCollectionFoldView)
      let button = cell.button
      let closed = controller.model.height(at: index)
      #expect(button.accessibilityLabel == "1 step")
      #expect(button.accessibilityValue == "Collapsed")
      #expect(!cell.subviews.contains { $0 is any UIContentView })
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(controller.model.height(at: index) > closed)
      #expect(button.accessibilityValue == "Expanded")
      let reused = TranscriptCollectionFoldView(
        style: controller.textStyle, disclosures: controller.disclosures)
      reused.show(
        controller.model.rows[index], version: controller.model.version(at: index),
        width: controller.model.width)
      #expect(reused.button.accessibilityValue == "Expanded")
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(cell.button === button)
      #expect(!cell.subviews.contains { $0 is any UIContentView })
      #expect(controller.model.height(at: index) == closed)
    }

    @Test("A live fold follows its turn until the reader chooses and survives cell reuse")
    func liveFold() throws {
      let style = textRowStyle()
      let disclosures = TranscriptDisclosures()
      let view = TranscriptCollectionFoldView(style: style, disclosures: disclosures)
      func row(_ id: String, live: Bool) -> TranscriptTableRow {
        let step = TranscriptItem.activity(
          TranscriptFixture.activityRow(.error, id: id, title: "Step"))
        return TranscriptTableRow(
          .segment(
            SegmentEntry(
              segment:
                .worked(id: id, responseID: "r", items: [step], isLive: live), decorations: [:],
              duration: nil)))
      }
      view.show(row("first", live: true), version: 0, width: 320)
      #expect(view.button.accessibilityValue == "Expanded")
      view.show(row("first", live: false), version: 1, width: 320)
      #expect(view.button.accessibilityValue == "Collapsed")
      view.button.sendActions(for: .primaryActionTriggered)
      view.show(row("second", live: false), version: 0, width: 834)
      #expect(view.button.accessibilityValue == "Collapsed")
      view.show(row("first", live: false), version: 1, width: 834)
      #expect(view.button.accessibilityValue == "Expanded")
    }
  }
#endif
