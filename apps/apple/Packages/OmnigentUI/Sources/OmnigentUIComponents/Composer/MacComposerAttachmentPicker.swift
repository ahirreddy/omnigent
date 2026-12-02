#if os(macOS)
  import AppKit
  import PhotosUI
  import SwiftUI
  import UniformTypeIdentifiers

  /// A request attaches to the window that owns its composer, including when several chats are open.
  struct MacComposerAttachmentPicker: NSViewRepresentable {
    enum Kind { case files, photos }

    let kind: Kind
    let files: (Result<[URL], any Error>) -> Void
    let photos: ([any PickedPhoto]) -> Void
    let dismiss: () -> Void

    func makeNSView(context: Context) -> Anchor {
      let view = Anchor()
      view.setAccessibilityElement(false)
      return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
      view.request = self
      view.schedule()
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.stop() }

    final class Anchor: NSView, PHPickerViewControllerDelegate {
      fileprivate var request: MacComposerAttachmentPicker?
      private var started = false
      private var scheduled = false
      private var filePanel: NSOpenPanel?
      private var photoSheet: NSWindow?

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        schedule()
      }

      fileprivate func schedule() {
        guard !started, !scheduled, request != nil, unsafe window != nil else { return }
        scheduled = true
        MainRunLoop.perform { [weak self] in MainActor.assumeIsolated { self?.present() } }
      }

      private func present() {
        scheduled = false
        guard !started, let request, let owner = unsafe window else { return }
        started = true
        switch request.kind {
        case .files:
          let panel = NSOpenPanel()
          panel.canChooseFiles = true
          panel.canChooseDirectories = false
          panel.allowsMultipleSelection = true
          panel.allowedContentTypes = [.item]
          filePanel = panel
          panel.beginSheetModal(for: owner) { [weak self] response in
            guard let self, let request = self.request, let panel = self.filePanel else { return }
            self.filePanel = nil
            switch response {
            case .OK: request.files(.success(panel.urls))
            case .cancel: break
            default: request.files(.failure(CocoaError(.fileReadUnknown)))
            }
            request.dismiss()
          }
        case .photos:
          var configuration = PHPickerConfiguration()
          configuration.selectionLimit = 0
          configuration.filter = .any(of: [.images, .videos])
          let picker = PHPickerViewController(configuration: configuration)
          picker.delegate = self
          let sheet = NSWindow(contentViewController: picker)
          sheet.title = String(localized: "Photos")
          photoSheet = sheet
          owner.beginSheet(sheet) { [weak self] _ in
            guard let self, self.photoSheet === sheet else { return }
            self.photoSheet = nil
            self.request?.dismiss()
          }
        }
      }

      func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        finishPhotos(picker, providers: results.map(\.itemProvider))
      }

      func finishPhotos(_ picker: PHPickerViewController, providers: [NSItemProvider]) {
        guard let sheet = photoSheet, sheet.contentViewController === picker,
          let owner = sheet.sheetParent
        else { return }
        picker.delegate = nil
        if !providers.isEmpty { request?.photos(providers.map(MacPickedPhoto.init)) }
        owner.endSheet(sheet)
      }

      fileprivate func stop() {
        request = nil
        filePanel?.cancel(nil)
        filePanel = nil
        if let sheet = photoSheet {
          (sheet.contentViewController as? PHPickerViewController)?.delegate = nil
          sheet.sheetParent?.endSheet(sheet)
          photoSheet = nil
        }
      }
    }
  }

  private struct MacPickedPhoto: PickedPhoto {
    let provider: NSItemProvider
    var supportedContentTypes: [UTType] {
      provider.registeredContentTypes.filter {
        $0.conforms(to: .image) || $0.conforms(to: .movie) || $0.conforms(to: .video)
      }
    }

    func loadData() async throws -> Data? {
      guard let type = supportedContentTypes.first else { return nil }
      return try await ItemProviderLoader.optionalData(from: provider, type: type)
    }
  }
#endif
