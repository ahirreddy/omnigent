import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit

  extension ComposerAccessoryTests {
    @Test("Upload updates retain the visible files and their keyboard and accessibility controls")
    func retainedDraftAttachments() throws {
      var state = ComposerSamples.idle
      state.attachments = (0..<48).map {
        DraftAttachment(
          id: String($0), title: "File \($0).txt", kind: .file, state: .uploading(progress: 0.1))
      }
      let model = ComposerScreenModel(state: state)
      let log = ComposerActionLog()
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      let collection = try #require(
        screen.allViews.compactMap { $0 as? MacDraftAttachmentScroll }.first?.collection)
      let last = IndexPath(item: 47, section: 0)
      collection.scrollToItems(at: [last], scrollPosition: .right)
      screen.settle()
      let chip = try #require((collection.item(at: last) as? MacDraftAttachmentItem)?.chip)
      let remove = try #require(
        chip.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "draft-attachment-remove-47"
        })
      #expect(screen.window.makeFirstResponder(remove))
      let offset = collection.enclosingScrollView?.contentView.bounds.origin
      model.state.attachments[0].state = .uploading(progress: 0.5)
      screen.settle()
      #expect(collection.enclosingScrollView?.contentView.bounds.origin == offset)
      model.state.attachments[47].state = .uncertain(message: "Check the upload")
      screen.settle()
      #expect(screen.window.firstResponder === remove)
      #expect(collection.visibleItems().count < state.attachments.count / 2)
      #expect((collection.item(at: last) as? MacDraftAttachmentItem)?.chip === chip)
      #expect(remove.accessibilityLabel() == "Remove File 47.txt")
      #expect(
        !chip.subviews.compactMap { $0 as? NSButton }.contains {
          !$0.isHidden && $0.accessibilityIdentifier() == "draft-attachment-retry-47"
        })
      try screen.press(keyCode: 49, characters: " ")
      #expect(log.events == ["removeAttachment:47"])
      #expect(remove.accessibilityPerformPress())
      #expect(log.events == ["removeAttachment:47", "removeAttachment:47"])
    }
  }
#else
  import UIKit

  extension ComposerTouchTests {
    @Test(
      "Touch draft files retain the visible controls and current upload actions",
      arguments: [393, 1024])
    @MainActor func touchDraftAttachments(width: Int) async throws {
      var files = (0..<48).map {
        DraftAttachment(
          id: String($0), title: "File \($0).txt", kind: .file, state: .uploading(progress: 0.1))
      }
      var retried: [DraftAttachment] = []
      var removed: [DraftAttachment] = []
      func strip() -> DraftAttachmentStrip {
        DraftAttachmentStrip(
          attachments: files, remove: { removed.append($0) }, retry: { retried.append($0) })
      }
      let host = strip().makeView(in: .init())
      let screen = try InProcessWindow(
        view: host, width: CGFloat(width), height: 80,
        horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let collection = try #require(screen.views(UICollectionView.self).first)
      let last = IndexPath(item: 47, section: 0)
      collection.scrollToItem(at: last, at: .right, animated: false)
      await screen.settle()
      let cell = try #require(collection.cellForItem(at: last) as? MobileDraftAttachmentCell)
      let offset = collection.contentOffset
      #expect(collection.visibleCells.count < files.count / 2)
      files[0].state = .uploading(progress: 0.9)
      host.apply(strip(), in: .init())
      await screen.settle()
      #expect(collection.contentOffset == offset)
      files[47].state = .failed(message: "Try again")
      host.apply(strip(), in: .init())
      await screen.settle()
      #expect(collection.cellForItem(at: last) === cell)
      let retry = try #require(
        cell.chip.subviews.compactMap { $0 as? UIButton }.first {
          $0.accessibilityIdentifier == "draft-attachment-retry-47"
        })
      let remove = try #require(
        cell.chip.subviews.compactMap { $0 as? UIButton }.first {
          $0.accessibilityIdentifier == "draft-attachment-remove-47"
        })
      #expect(!retry.isHidden && retry.bounds.width >= 44)
      retry.sendActions(for: .primaryActionTriggered)
      #expect(retried == [files[47]])
      files[47].state = .uncertain(message: "Check the upload")
      host.apply(strip(), in: .init())
      await screen.settle()
      #expect(retry.isHidden && !remove.isHidden)
      retry.sendActions(for: .primaryActionTriggered)
      remove.sendActions(for: .primaryActionTriggered)
      #expect(retried.count == 1 && removed == [files[47]])
    }
  }
#endif
