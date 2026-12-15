#if os(macOS)
  import AppKit
  import PhotosUI
  import OmnigentPlatform
  import UniformTypeIdentifiers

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
