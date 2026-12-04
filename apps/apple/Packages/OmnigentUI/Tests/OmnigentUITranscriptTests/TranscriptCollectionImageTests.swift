#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite(.serialized)
  struct TranscriptCollectionImageTests {
    private func reader(
      read: @escaping @MainActor (String) async throws -> Data,
      open: @escaping @MainActor (WorkspaceFileTarget) -> Void = { _ in }
    ) -> WorkspaceFileLinks {
      WorkspaceFileLinks(
        root: { "/fixture" }, home: { "/home" },
        listFolder: { _ in .init(files: []) }, readImage: read, open: open)
    }

    private var widePNG: Data {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let size = CGSize(width: 720, height: 360)
      return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
        UIColor.blue.setFill()
        context.fill(CGRect(origin: .zero, size: size))
      }
    }

    private func loaded(_ window: InProcessWindow, title: String) async throws
      -> MobileMarkdownImagePreview.Row
    {
      for _ in 0..<60 {
        if let row = window.views(MobileMarkdownImagePreview.Row.self).first(where: {
          $0.preview.accessibilityLabel == title && $0.preview.isEnabled
        }) {
          return row
        }
        await window.settle(.milliseconds(15))
      }
      throw CocoaError(.fileReadUnknown)
    }

    @Test func collectionControlsAndFallback() async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      var reads: [String] = []
      let links = reader { path in
        reads.append(path)
        return bytes
      }
      let chat = LiveConversation(
        .init(
          header: TranscriptFixture.header,
          rows: [
            TranscriptFixture.user("question", "Show me"),
            TranscriptFixture.answer("first", "![A chart](image.png)", responseID: "answer"),
          ]))
      let screen = try await collectionScreen(chat, renderer: .textKit, imageLinks: links)
      defer { screen.window.close() }
      let row = try await loaded(screen.window, title: "A chart")
      let cell = try #require(row.superview as? TranscriptCollectionImageCell)
      #expect(cell.kind == .native(.answer))
      #expect(cell.accessibilityIdentifier == "message-first")
      #expect(cell.accessibilityContainerType == .semanticGroup)
      #expect(
        !menuTitles(cell.messageMenu()).isEmpty
          && menuTitles(cell.messageMenu()).contains("Copy Message ID"))
      #expect(row.save.isEnabled && row.preview.accessibilityActivate())
      await screen.settle()
      #expect(screen.window.controller.presentedViewController is UINavigationController)
      screen.window.controller.dismiss(animated: false)
      let complex = textRow(TranscriptFixture.answer("mixed", "Above\n\n![A chart](image.png)"))
      let privateImage = textRow(
        TranscriptFixture.answer(
          "private",
          "![Review](https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc)"
        ))
      #expect(screen.controller.textStyle.message(for: complex, version: 1)?.collectionImage == nil)
      #expect(
        screen.controller.textStyle.message(for: privateImage, version: 1)?.collectionImage == nil)
      #expect(reads == ["image.png"])
    }

    @Test func reuseDropsLateReadAndRemeasuresAtTheCurrentWidth() async throws {
      let bytes = widePNG
      var blocked: CheckedContinuation<Data, Never>?
      defer { blocked?.resume(returning: bytes) }
      var reads: [String] = []
      let links = reader { path in
        reads.append(path)
        if path == "old.png" { return await withCheckedContinuation { blocked = $0 } }
        return bytes
      }
      let style = textRowStyle { $0.workspaceImageLinks = links }
      let cell = TranscriptCollectionImageCell(style: style)
      let old = textRow(TranscriptFixture.answer("old", "![Old](old.png)"))
      let new = textRow(TranscriptFixture.answer("new", "![New](new.png)"))
      cell.show(old, version: 0, width: 390)
      #expect(reads.isEmpty)
      let window = try InProcessWindow(view: UIView(), width: 390, height: 820)
      defer { window.close() }
      window.controller.view.addSubview(cell)
      for _ in 0..<60 where blocked == nil { await window.settle(.milliseconds(15)) }
      let continuation = try #require(blocked)
      let initial = try #require(window.views(MobileMarkdownImagePreview.Row.self).first)
      #expect(!initial.preview.accessibilityActivate())
      cell.show(new, version: 1, width: 390)
      let live = try await loaded(window, title: "New")
      #expect(live === initial)
      blocked = nil
      continuation.resume(returning: Data("Wrong".utf8))
      await window.settle()
      let original = cell.idealHeight(at: 390)
      cell.show(new, version: 1, width: 220)
      let narrow = cell.idealHeight(at: 220)
      cell.show(new, version: 1, width: 390)
      #expect(narrow < original && original == cell.idealHeight(at: 390))
      let sizer = TranscriptCollectionImageCell(style: style)
      sizer.show(new, version: 1, width: 220)
      #expect(sizer.idealHeight(at: 220) == narrow)
      #expect(live.preview.accessibilityLabel == "New" && live.preview.isEnabled)
      #expect(live.preview.accessibilityActivate())
      await window.settle()
      #expect(window.controller.presentedViewController is UINavigationController)
      cell.removeFromSuperview()
      let closing = ContinuousClock.now + .seconds(2)
      while window.controller.presentedViewController != nil && ContinuousClock.now < closing {
        await window.settle(.milliseconds(20))
      }
      #expect(window.controller.presentedViewController == nil)
      #expect(reads == ["old.png", "new.png"])
    }

    @Test func readerChangeRetiresPixelsAndKeepsFileFallback() async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      let good = reader { _ in bytes }
      var opened: [WorkspaceFileTarget] = []
      let bad = reader(read: { _ in Data("invalid image".utf8) }, open: { opened.append($0) })
      let style = textRowStyle {
        $0.workspaceImageLinks = good
        $0.workspaceFileLinks = good
      }
      let cell = TranscriptCollectionImageCell(style: style)
      let row = textRow(TranscriptFixture.answer("image", "![Chart](chart.png)"))
      cell.show(row, version: 0, width: 350)
      let window = try InProcessWindow(view: UIView(), width: 350, height: 700)
      defer { window.close() }
      window.controller.view.addSubview(cell)
      cell.frame = window.controller.view.bounds
      let loaded = try await loaded(window, title: "Chart")
      var values = try #require(style.environment.unobservedValues)
      values.workspaceImageLinks = bad
      values.workspaceFileLinks = bad
      style.environment.values = values
      #expect(style.refresh())
      cell.show(row, version: 0, width: 350)
      #expect(!loaded.preview.accessibilityActivate())
      for _ in 0..<60 where !window.shows("chat-image-open-file") {
        await window.settle(.milliseconds(15))
      }
      try await window.activate("chat-image-open-file")
      #expect(opened == [WorkspaceFileTarget(path: "chart.png")])
    }
  }
#endif
