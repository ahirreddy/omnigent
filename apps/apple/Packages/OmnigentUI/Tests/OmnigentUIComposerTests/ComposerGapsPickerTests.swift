#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Observation
  import PhotosUI
  import OmnigentPlatform
  import Testing
  import UniformTypeIdentifiers

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private struct ScriptedPhoto: PickedPhoto {
    enum Outcome {
      case data(Data)
      case nothing
      case failure(String)
    }

    var supportedContentTypes: [UTType] = [.png]
    let outcome: Outcome

    // swiftlint:disable:next async_without_await
    func loadData() async throws -> Data? {
      switch outcome {
      case .data(let data): return data
      case .nothing: return nil
      case .failure(let message):
        throw NSError(
          domain: "photo", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
      }
    }
  }

  @MainActor @Observable
  private final class PickerModel {
    var files = false
    var photos = false
    var results: [AttachmentLoading.Result] = []
  }

  @MainActor
  private func pickerHost(_ model: PickerModel) -> NSView {
    let state = NativeValue.constant(model)
    return ComposerAttachmentPickers(
      isImporting: state.files, isPickingPhotos: state.photos,
      loaded: { model.results.append($0) }
    ).makeView(in: .init())
  }

  @Suite("Composer: pickers", .serialized)
  @MainActor
  struct ComposerGapsPickerTests {
    private func pickers(
      _ loaded: @escaping @MainActor (AttachmentLoading.Result) -> Void
    ) -> ComposerAttachmentPickers {
      ComposerAttachmentPickers(
        isImporting: .constant(false), isPickingPhotos: .constant(false),
        loaded: loaded)
    }

    @Test("Each photo is read in turn: one with data attaches, the others say why not")
    func photoOutcomes() async {
      let bytes = Data([1, 2, 3])
      let result = await AttachmentLoading.photos([
        ScriptedPhoto(outcome: .data(bytes)),
        ScriptedPhoto(outcome: .nothing),
        ScriptedPhoto(outcome: .failure("iCloud is off")),
        ScriptedPhoto(supportedContentTypes: [], outcome: .data(bytes)),
      ])
      #expect(
        result.failures == [
          "Photo 2 has no data this app can read.", "Photo 3: iCloud is off",
        ])
      #expect(
        result.inputs == [
          .data(bytes, suggestedName: "Photo 1.png", contentType: .png),
          // A photo naming no type is read as an image, which has no file extension of its own.
          .data(bytes, suggestedName: "Photo 4.dat", contentType: .image),
        ])
    }

    @Test("No photos read to nothing")
    func noPhotos() async {
      let result = await AttachmentLoading.photos([])
      #expect(result.inputs.isEmpty)
      #expect(result.failures.isEmpty)
    }

    @Test("Picked files become attachments")
    func filesPicked() {
      var results: [AttachmentLoading.Result] = []
      let url = URL(fileURLWithPath: "/tmp/picked.txt")
      pickers { results.append($0) }.filesPicked(.success([url]))
      #expect(results.map(\.inputs) == [[.file(url: url)]])
      #expect(results.first?.failures.isEmpty == true)
    }

    @Test("A picker that fails says so")
    func filesFailed() {
      var results: [AttachmentLoading.Result] = []
      let failure = NSError(
        domain: "files", code: 1, userInfo: [NSLocalizedDescriptionKey: "No access"])
      pickers { results.append($0) }.filesPicked(.failure(failure))
      #expect(results.map(\.failures) == [["Could not open the files: No access"]])
      #expect(results.first?.inputs.isEmpty == true)
    }

    @Test("Both composers open without creating an attachment picker", arguments: [false, true])
    func idle(_ cli: Bool) {
      let actions = ComposerActions(send: {})
      let view =
        if cli {
          CLIComposer(draft: .constant(""), state: ComposerSamples.idle, actions: actions)
            .makeView()
        } else {
          ComposerView(draft: .constant(""), state: ComposerSamples.idle, actions: actions)
            .makeView()
        }
      let screen = OffscreenWindow(view, width: 700, height: 400)
      defer { screen.close() }
      #expect(!screen.allViews.contains { $0 is ComposerAttachmentPickerPresenter.Anchor })
      #expect(screen.window.attachedSheet == nil)
    }

    @Test("The file panel uses its composer's window and leaves a cancelled draft alone")
    func filePanel() async throws {
      let model = PickerModel()
      let screen = OffscreenWindow(pickerHost(model), width: 500, height: 400)
      defer {
        screen.close()
        SystemSideEffects.reset()
      }
      let chosen = URL(fileURLWithPath: "/example/picked.txt")
      SystemSideEffects.answer(panel: .cancel, panelURL: chosen)
      SystemSideEffects.answer(panel: .OK, for: screen.window)
      model.files = true
      #expect(try await screen.eventually { !model.files })
      #expect(model.results.map(\.inputs) == [[.file(url: chosen)]])
      SystemSideEffects.answer(panel: .cancel, for: screen.window)
      model.files = true
      #expect(try await screen.eventually { !model.files })
      #expect(model.results.count == 1)
    }

    @Test("A photo sheet accepts multiple images and movies, cancels cleanly and can reopen")
    func photoSelection() async throws {
      let model = PickerModel()
      let screen = OffscreenWindow(pickerHost(model), width: 700, height: 480)
      defer { screen.close() }
      func open() async throws -> PHPickerViewController {
        model.photos = true
        try #require(
          await screen.eventually {
            screen.window.attachedSheet?.contentViewController is PHPickerViewController
          })
        return try #require(
          screen.window.attachedSheet?.contentViewController as? PHPickerViewController)
      }
      let first = try await open()
      #expect(first.configuration.filter == .any(of: [.images, .videos]))
      #expect(first.configuration.selectionLimit == 0)
      first.delegate?.picker(first, didFinishPicking: [])
      #expect(try await screen.eventually { !model.photos })
      #expect(model.results.isEmpty)

      let picker = try await open()
      let owner = try #require(picker.delegate as? ComposerAttachmentPickerPresenter.Anchor)
      let bytes = Data([1, 2, 3])
      func provider(_ type: UTType) -> NSItemProvider {
        let item = NSItemProvider()
        item.registerDataRepresentation(for: type, visibility: .all) { done in
          done(bytes, nil)
          return nil
        }
        return item
      }
      owner.finishPhotos(picker, providers: [provider(.png), provider(.mpeg4Movie)])
      #expect(try await screen.eventually { model.results.count == 1 && !model.photos })
      #expect(
        model.results.first?.inputs == [
          .data(bytes, suggestedName: "Photo 1.png", contentType: .png),
          .data(bytes, suggestedName: "Photo 2.mp4", contentType: .mpeg4Movie),
        ])
    }
  }
#endif
