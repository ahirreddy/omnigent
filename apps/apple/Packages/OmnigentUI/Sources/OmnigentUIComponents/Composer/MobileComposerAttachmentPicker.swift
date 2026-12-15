#if os(iOS)
  import PhotosUI
  import OmnigentPlatform
  import UIKit
  import UniformTypeIdentifiers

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
