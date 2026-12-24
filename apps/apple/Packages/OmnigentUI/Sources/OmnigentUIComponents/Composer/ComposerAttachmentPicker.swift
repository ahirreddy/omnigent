import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import PhotosUI
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A request attaches to the window that owns its composer, including when several chats are open.
struct ComposerAttachmentPickerPresenter {
  enum Kind { case files, photos }

  let kind: Kind
  let files: (Result<[URL], any Error>) -> Void
  let photos: ([any PickedPhoto]) -> Void
  let dismiss: () -> Void

  static func makePhotoPicker() -> PHPickerViewController {
    var configuration = PHPickerConfiguration()
    configuration.selectionLimit = 0
    configuration.filter = .any(of: [.images, .videos])
    return PHPickerViewController(configuration: configuration)
  }

  func pickedMedia(_ providers: [NSItemProvider]) {
    if !providers.isEmpty { photos(providers.map(PickedMediaProvider.init)) }
  }
}

private struct PickedMediaProvider: PickedPhoto {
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

#if os(macOS)
  extension ComposerAttachmentPickerPresenter: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = Anchor
    func makeControl(context: Context) -> Anchor {
      let view = Anchor()
      view.setAccessibilityElement(false)
      return view
    }

    func refresh(_ view: Anchor, context: Context) {
      view.request = self
      view.schedule()
    }

    static func releaseControl(_ view: Anchor, coordinator: ()) { view.stop() }

    final class Anchor: NSView, PHPickerViewControllerDelegate {
      fileprivate var request: ComposerAttachmentPickerPresenter?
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
          let picker = ComposerAttachmentPickerPresenter.makePhotoPicker()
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
        request?.pickedMedia(providers)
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
#endif

#if os(iOS)
  extension ComposerAttachmentPickerPresenter: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = Anchor
    func makeControl(context: Context) -> Anchor {
      let view = Anchor()
      view.isUserInteractionEnabled = false
      view.accessibilityElementsHidden = true
      return view
    }

    func refresh(_ view: Anchor, context: Context) {
      view.update(self)
    }

    static func releaseControl(_ view: Anchor, coordinator: ()) { view.stop() }

    final class Anchor: UIView, UIDocumentPickerDelegate, PHPickerViewControllerDelegate,
      UIAdaptivePresentationControllerDelegate
    {
      private var request: ComposerAttachmentPickerPresenter?
      private var picker: UIViewController?
      private var scheduled = false
      private var finishing = false

      fileprivate func update(_ request: ComposerAttachmentPickerPresenter) {
        guard picker == nil else { return }
        self.request = request
        schedule()
      }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        schedule()
      }

      private func schedule() {
        guard !scheduled, picker == nil, request != nil, window != nil else { return }
        scheduled = true
        MainRunLoop.perform { [weak self] in
          MainActor.assumeIsolated { self?.present() }
        }
      }

      private func present() {
        scheduled = false
        guard let request, picker == nil, window?.rootViewController != nil else { return }
        let controller: UIViewController
        switch request.kind {
        case .files:
          let documents = UIDocumentPickerViewController(
            forOpeningContentTypes: [.item], asCopy: false)
          documents.allowsMultipleSelection = true
          documents.delegate = self
          controller = documents
        case .photos:
          let photos = ComposerAttachmentPickerPresenter.makePhotoPicker()
          photos.delegate = self
          controller = photos
        }
        picker = controller
        presentFromFront(controller)
        controller.presentationController?.delegate = self
      }

      func documentPicker(
        _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
      ) {
        guard controller === picker, !finishing else { return }
        if !urls.isEmpty { request?.files(.success(urls)) }
        finish(controller)
      }

      func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(controller)
      }

      func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        finishPhotos(picker, providers: results.map(\.itemProvider))
      }

      func finishPhotos(_ controller: PHPickerViewController, providers: [NSItemProvider]) {
        guard controller === picker, !finishing else { return }
        request?.pickedMedia(providers)
        finish(controller)
      }

      func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finish(presentationController.presentedViewController)
      }

      private func finish(_ controller: UIViewController) {
        guard !finishing, controller === picker, let request else { return }
        finishing = true
        let dismissed = { [weak self] in
          guard let self, self.picker === controller else { return }
          self.picker = nil
          self.request = nil
          self.finishing = false
          request.dismiss()
        }
        if controller.presentingViewController != nil && !controller.isBeingDismissed {
          controller.dismiss(animated: true, completion: dismissed)
        } else {
          dismissed()
        }
      }

      fileprivate func stop() {
        request = nil
        if let picker, picker.presentingViewController != nil, !picker.isBeingDismissed {
          picker.dismiss(animated: false)
        }
        picker = nil
      }
    }
  }
#endif
