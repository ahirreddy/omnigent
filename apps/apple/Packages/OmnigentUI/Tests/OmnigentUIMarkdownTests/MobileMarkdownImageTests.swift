#if os(iOS)
  import ImageIO
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor @Suite(.serialized)
  struct MobileMarkdownImageTests {
    private final class ExportHost: UIViewController {
      var picker: UIDocumentPickerViewController?
      override func present(
        _ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil
      ) {
        if let picker = controller as? UIDocumentPickerViewController {
          self.picker = picker
        } else {
          super.present(controller, animated: animated, completion: completion)
        }
      }
    }

    private func png(_ width: Int) -> Data {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let size = CGSize(width: width, height: width / 2)
      return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
        UIColor.systemBlue.setFill()
        context.fill(CGRect(origin: .zero, size: size))
      }
    }

    private func loaded(_ window: InProcessWindow) async throws -> MobileMarkdownImagePreview.Row {
      for _ in 0..<50 {
        if let row = window.views(MobileMarkdownImagePreview.Row.self).first, row.preview.isEnabled
        {
          return row
        }
        await window.settle(.milliseconds(20))
      }
      return try #require(window.views(MobileMarkdownImagePreview.Row.self).first)
    }

    @Test func previewExportsAndZoomsTheOriginal() async throws {
      let bytes = png(1800)
      let content = LoadedImageView(
        id: "one", alt: "Chart", suggestedName: "files/chart.PNG", load: { bytes },
        unavailable: { contentLabel($0, font: .systemFont(ofSize: 14)) })
      let host = ExportHost()
      let context = NativeViewContext().setting(\.colorScheme, .dark).setting(
        \.layoutDirection, .rightToLeft)
      host.view = NativeStack(views: [content.makeView(in: context)])
      let screen = try InProcessWindow(controller: host, width: 393, height: 852)
      defer { screen.close() }
      let row = try await loaded(screen)
      let fixed = row.size(in: ControlSizeLimit(width: 720, height: nil))
      #expect(fixed.width - row.save.bounds.width - Theme.Spacing.extraSmall == 560)
      #expect(fixed.height == 256)
      #expect(row.overrideUserInterfaceStyle == .dark)
      #expect(row.save.frame.maxX <= row.preview.frame.minX)
      #expect(row.preview.accessibilityLabel == "Chart")
      #expect(row.save.accessibilityActivate())
      let picker = try #require(host.picker)
      let file = try #require(picker.delegate as? MessageTextExportFile)
      #expect(file.url.lastPathComponent == "chart.PNG")
      #expect(try Data(contentsOf: file.url) == bytes)
      picker.delegate?.documentPickerWasCancelled?(picker)
      #expect(!FileManager.default.fileExists(atPath: file.url.path))
      #expect(row.preview.accessibilityActivate())
      await screen.settle()
      let navigation = try #require(host.presentedViewController as? UINavigationController)
      let viewer = try #require(navigation.topViewController as? MobileChatImageViewer)
      #expect(viewer.imageView.image?.cgImage?.width == 1800)
      #expect(navigation.overrideUserInterfaceStyle == .dark)
      #expect(viewer.imageView.accessibilityLabel == "Chart")
      #expect(
        Set((viewer.toolbarItems ?? []).compactMap(\.accessibilityIdentifier)) == [
          "chat-image-save", "chat-image-zoom-out", "chat-image-fit", "chat-image-zoom-in",
        ])
      let thumbnailView = try #require(row.preview.subviews.compactMap { $0 as? UIImageView }.first)
      for _ in 0..<50 where thumbnailView.image == nil { await screen.settle(.milliseconds(20)) }
      let thumbnail = try #require(thumbnailView.image?.cgImage)
      #expect(thumbnail.width < 1800 && thumbnail.width > 0)
      let zoom = try #require((viewer as UIViewController).keyCommands?.first { $0.input == "=" })
      let action = try #require(zoom.action)
      #expect(UIApplication.shared.sendAction(action, to: viewer, from: zoom, for: nil))
      #expect(viewer.scroll.zoomScale == 1.5)
      let fit = try #require((viewer as UIViewController).keyCommands?.first { $0.input == "0" })
      #expect(
        UIApplication.shared.sendAction(try #require(fit.action), to: viewer, from: fit, for: nil))
      #expect(viewer.scroll.zoomScale == 1)
    }

    @Test func loadingRowSurvivesCompletionAndRetiresAReplacedRead() async throws {
      let data = png(128)
      var release: CheckedContinuation<Data, Never>?
      defer { release?.resume(returning: data) }
      func content(_ id: String) -> LoadedImageView {
        LoadedImageView(id: id, alt: id) {
          if id == "first" { return await withCheckedContinuation { release = $0 } }
          return data
        } unavailable: {
          contentLabel($0, font: .systemFont(ofSize: 14))
        }
      }
      let host = ExportHost()
      let root = content("first").makeView(in: .init())
      host.view = NativeStack(views: [root])
      let window = try InProcessWindow(controller: host, width: 390, height: 820)
      defer { window.close() }
      for _ in 0..<30 where release == nil { await window.settle(.milliseconds(10)) }
      let row = try #require(window.views(MobileMarkdownImagePreview.Row.self).first)
      #expect(row.isAccessibilityElement && row.accessibilityLabel == "Loading image first")
      #expect(!row.preview.accessibilityActivate() && !row.save.accessibilityActivate())
      #expect(
        row.size(in: ControlSizeLimit(width: 320, height: nil)) == CGSize(width: 160, height: 120))
      #expect(content("second").makeView(in: .init(), reusing: root) === root)
      let current = try await loaded(window)
      #expect(current === row && row.preview.accessibilityLabel == "second")
      let resume = try #require(release)
      release = nil
      resume.resume(returning: Data())
      await window.settle()
      #expect(
        row.preview.isEnabled && row.save.isEnabled && row.preview.accessibilityLabel == "second")
    }

    @Test func actionsWorkBeforeThumbnailAndCancelledPreparationIsRetryable() async throws {
      let data = png(2400)
      let photo = try MobileChatPhoto(data: data, suggestedName: "source.png", scale: 2)
      #expect(photo.preview == nil)
      let row = MobileMarkdownImagePreview.Row(frame: .zero)
      let host = ExportHost()
      let window = try InProcessWindow(controller: host, width: 390, height: 820)
      defer { window.close() }
      host.view.addSubview(row)
      row.frame = host.view.bounds
      row.show(photo, image: photo.preview, title: "Chart", enabled: true)
      #expect(row.save.accessibilityActivate())
      let picker = try #require(host.picker)
      let file = try #require(picker.delegate as? MessageTextExportFile)
      #expect(try Data(contentsOf: file.url) == data)
      picker.delegate?.documentPickerWasCancelled?(picker)
      #expect(row.preview.accessibilityActivate())
      let navigation = try #require(host.presentedViewController as? UINavigationController)
      let viewer = try #require(navigation.topViewController as? MobileChatImageViewer)
      #expect(viewer.imageView.image?.cgImage?.width == 2400)
      let preparation = Task { try await photo.preparePreview() }
      preparation.cancel()
      await #expect(throws: CancellationError.self) { try await preparation.value }
      #expect(photo.preview == nil)
      try await photo.preparePreview()
      let preview = try #require(photo.preview)
      #expect(preview.cgImage?.width == 1024)
      row.show(photo, image: preview, title: "Chart", enabled: true)
      #expect(host.presentedViewController === navigation)
      #expect(throws: WorkspaceImageError.self) {
        _ = try MobileChatPhoto(
          data: Data("Invalid image".utf8), suggestedName: "bad.png", scale: 2)
      }
    }

    @Test func thumbnailAndOriginalKeepPortraitOrientation() async throws {
      let source = try #require(CGImageSourceCreateWithData(png(2400) as CFData, nil))
      let buffer = NSMutableData()
      let destination = try #require(
        CGImageDestinationCreateWithData(buffer, "public.jpeg" as CFString, 1, nil))
      CGImageDestinationAddImageFromSource(
        destination, source, 0, [kCGImagePropertyOrientation: 6] as CFDictionary)
      #expect(CGImageDestinationFinalize(destination))
      let bytes = buffer as Data
      let photo = try MobileChatPhoto(data: bytes, suggestedName: "portrait.jpg", scale: 2)
      #expect(photo.natural == CGSize(width: 1200, height: 2400))
      #expect(photo.document?.data == bytes && photo.preview == nil)
      try await photo.preparePreview()
      let thumbnail = try #require(photo.preview)
      #expect(thumbnail.size.height == 512 && thumbnail.size.width == 256)
    }

    @Test func attachmentReaderReplacementRetiresOldPixels() async throws {
      let first = png(80)
      let second = png(160)
      var reads: [String] = []
      let red = AttachmentPreviews { reference in
        reads.append("first/" + reference)
        return first
      }
      let blue = AttachmentPreviews { reference in
        reads.append("second/" + reference)
        return second
      }
      let file = Attachment(id: "same", kind: .image, title: "Image.png", reference: "same-file")
      func strip(_ reader: AttachmentPreviews) -> UIView {
        AttachmentStrip(attachments: [file]).makeView(
          in: .init().setting(\.attachmentPreviews, reader))
      }
      let host = ExportHost()
      let root = NativeSlot(content: strip(red))
      host.view = root
      let screen = try InProcessWindow(controller: host, width: 700, height: 700)
      defer { screen.close() }
      let old = try await loaded(screen)
      root.content = strip(blue)
      await screen.settle()
      let current = try await loaded(screen)
      #expect(reads == ["first/same-file", "second/same-file"])
      #expect(current !== old && !old.preview.accessibilityActivate())
      #expect(current.save.accessibilityActivate())
      let picker = try #require(host.picker)
      let document = try #require(picker.delegate as? MessageTextExportFile)
      #expect(try Data(contentsOf: document.url) == second)
      picker.delegate?.documentPickerWasCancelled?(picker)
    }
    @Test func privateImageRetriesThroughTheCurrentReader() async throws {
      let address =
        "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
      let original = png(170)
      let cache = ScopedImageCache()
      var calls: [String] = []
      let session = PullRequestImagePage(reader: nil, cache: cache)
      func page(user: String) -> UIView {
        let reader = PullRequestImageReader(
          server: "server", user: user, session: "session",
          pullRequest: "https://example.test/project/pull/1"
        ) { url in
          calls.append(user + "/" + url)
          guard calls.count > 1 else { throw WorkspaceImageError.notAnImage }
          return original
        }
        session.update(reader: reader)
        return MarkdownImageView(source: address, alt: "Private chart").makeView(
          in: session.context(.init()))
      }
      let host = ExportHost()
      let root = NativeSlot(content: page(user: "first"))
      host.view = root
      let screen = try InProcessWindow(controller: host, width: 390, height: 800)
      defer { screen.close() }
      for _ in 0..<50 {
        await screen.settle(.milliseconds(20))
        if screen.shows("Try Again") { break }
      }
      try await screen.activate("Try Again")
      let initial = try await loaded(screen)
      #expect(initial.preview.accessibilityLabel == "Private chart")
      root.content = page(user: "second")
      await screen.settle()
      let current = try await loaded(screen)
      #expect(calls == ["first/" + address, "first/" + address, "second/" + address])
      #expect(current !== initial && !initial.preview.accessibilityActivate())
    }

  }
#endif
