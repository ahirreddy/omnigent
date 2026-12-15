#if os(iOS)
  import OmnigentViewTesting
  import PhotosUI
  import Observation
  import OmnigentPlatform
  import Testing
  import UIKit
  import UniformTypeIdentifiers

  @testable import OmnigentUIComponents

  @Suite(.serialized)
  @MainActor
  struct MobileComposerAttachmentPickerTests {
    @Observable fileprivate final class Model {
      var files = false
      var photos = false
      var results: [AttachmentLoading.Result] = []
    }

    private func pickerView(_ model: Model) -> UIView {
      let state = NativeValue.constant(model)
      return ComposerAttachmentPickers(
        isImporting: state.files, isPickingPhotos: state.photos,
        loaded: { model.results.append($0) }
      ).makeView(in: .init())
    }

    private func wait(_ screen: InProcessWindow, until condition: () -> Bool) async -> Bool {
      let deadline = ContinuousClock.now + .seconds(4)
      while !condition(), ContinuousClock.now < deadline { await screen.settle(.milliseconds(30)) }
      return condition()
    }

    @Test(
      "Files attach to their own window, preserve URL order and allow cancellation",
      arguments: [393, 930])
    func files(width: Int) async throws {
      let model = Model()
      model.files = true
      let screen = try InProcessWindow(
        view: pickerView(model), width: CGFloat(width), height: 740,
        horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      func picker() async throws -> UIDocumentPickerViewController {
        try #require(
          await wait(screen) {
            screen.controller.presentedViewController is UIDocumentPickerViewController
          })
        return try #require(
          screen.controller.presentedViewController as? UIDocumentPickerViewController)
      }
      let first = try await picker()
      #expect(first.allowsMultipleSelection)
      let frame = screen.window.frame
      screen.window.frame.size = CGSize(width: frame.height, height: frame.width)
      await screen.settle()
      #expect(screen.controller.presentedViewController === first)
      first.delegate?.documentPickerWasCancelled?(first)
      #expect(
        await wait(screen) { !model.files && screen.controller.presentedViewController == nil })
      #expect(model.results.isEmpty)

      model.files = true
      let second = try await picker()
      let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let bytes = Data([1, 2, 3])
      try bytes.write(to: file)
      defer { try? FileManager.default.removeItem(at: file) }
      let urls = [file, URL.temporaryDirectory.appendingPathComponent("another.txt")]
      second.delegate?.documentPicker?(second, didPickDocumentsAt: urls)
      try #require(await wait(screen) { !model.files && model.results.count == 1 })
      #expect(model.results[0].inputs == urls.map { .file(url: $0) })
      #expect(try model.results[0].inputs.first?.contents().data == bytes)
    }

    @Test("Photos are requested on demand and a dismissed sheet can select the same media again")
    func photos() async throws {
      let model = Model()
      let screen = try InProcessWindow(
        view: pickerView(model), width: 930, height: 740, horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      #expect(screen.views(ComposerAttachmentPickerPresenter.Anchor.self).isEmpty)
      #expect(screen.controller.presentedViewController == nil)

      func open() async throws -> PHPickerViewController {
        model.photos = true
        try #require(
          await wait(screen) { screen.controller.presentedViewController is PHPickerViewController }
        )
        let picker = try #require(
          screen.controller.presentedViewController as? PHPickerViewController)
        #expect(picker.configuration.filter == .any(of: [.images, .videos]))
        #expect(picker.configuration.selectionLimit == 0)
        return picker
      }
      let cancelled = try await open()
      let presentation = try #require(cancelled.presentationController)
      let delegate = try #require(presentation.delegate)
      cancelled.dismiss(animated: false)
      delegate.presentationControllerDidDismiss?(presentation)
      #expect(
        await wait(screen) { !model.photos && screen.controller.presentedViewController == nil })
      #expect(model.results.isEmpty)

      let bytes = Data([2, 3, 5])
      let provider = NSItemProvider()
      provider.registerDataRepresentation(for: .mpeg4Movie, visibility: .all) { done in
        done(bytes, nil)
        return nil
      }
      for count in 1...2 {
        let picker = try await open()
        let owner = try #require(picker.delegate as? ComposerAttachmentPickerPresenter.Anchor)
        owner.finishPhotos(picker, providers: [provider])
        #expect(await wait(screen) { !model.photos && model.results.count == count })
      }
      #expect(
        model.results.allSatisfy {
          $0.inputs == [.data(bytes, suggestedName: "Photo 1.mp4", contentType: .mpeg4Movie)]
            && $0.failures.isEmpty
        })
    }
  }
#endif
