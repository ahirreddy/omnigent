#if os(iOS)
  import OmnigentPlatform
  import UIKit

  protocol TranscriptCollectionAttachmentCard: UIView {
    var file: Attachment? { get }
    func show(
      _ file: Attachment, metrics: TranscriptCollectionFileMetrics,
      style: TranscriptCollectionTextStyle, environment: NativeViewContext)
    func retire()
  }

  /// Attachment bytes belong to the session reader. Each card keeps its own preview controls.
  final class TranscriptCollectionAttachmentImage: UIView, TranscriptCollectionAttachmentCard {
    private(set) var file: Attachment?
    var sizeChanged: (() -> Void)?
    private weak var style: TranscriptCollectionTextStyle?
    private weak var reader: AttachmentPreviews?
    private let photo = TranscriptCollectionPhoto()
    private var preview: MobileMarkdownImagePreview.Row?
    private var fallback: TranscriptCollectionFileCard?

    func show(
      _ next: Attachment, metrics: TranscriptCollectionFileMetrics,
      style: TranscriptCollectionTextStyle, environment: NativeViewContext
    ) {
      if file != next || reader !== environment.attachmentPreviews { reset() }
      self.style = style
      reader = environment.attachmentPreviews
      file = next
      display()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        preview?.closePreview()
        photo.cancel()
      } else {
        display()
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      preview?.frame = bounds
      fallback?.frame = bounds
    }

    private func display() {
      guard window != nil, let style, let reader, let file, let reference = file.previewableImage,
        let values = style.environment.unobservedValues, values.attachmentPreviews === reader
      else { return }
      if let reason = photo.reason {
        showFallback(file, reason: reason, style: style, values: values)
        return
      }
      let view = preview ?? MobileMarkdownImagePreview.Row(frame: bounds)
      if preview == nil {
        preview = view
        addSubview(view)
      }
      photo.display(in: view, title: file.title, values: values)
      photo.start(
        name: file.title, scale: values.displayScale,
        read: { try await reader.data(for: reference) },
        current: { [weak self] in
          self?.file == file
            && self?.style?.environment.unobservedValues?.attachmentPreviews === reader
        },
        changed: { [weak self] in self?.changed(reference) })
    }

    private func changed(_ reference: String) {
      guard let style else { return }
      let hadGeometry = preview?.geometry != nil
      display()
      // The thumbnail replaces its placeholder at the size already reported by the original.
      guard !hadGeometry || photo.reason != nil else { return }
      style.images.recordAttachment(preview?.geometry, for: reference)
      sizeChanged?()
    }

    private func showFallback(
      _ file: Attachment, reason: String, style: TranscriptCollectionTextStyle,
      values: NativeViewContext
    ) {
      preview?.closePreview()
      preview?.removeFromSuperview()
      preview = nil
      let button = fallback ?? TranscriptCollectionFileCard()
      if fallback == nil {
        fallback = button
        button.frame = bounds
        addSubview(button)
      }
      button.show(file, metrics: .init(values), style: style, environment: values)
      button.showFailure(reason)
    }

    private func reset() {
      photo.reset()
      preview?.show(nil, image: nil, title: "", enabled: false)
      fallback?.retire()
      fallback?.removeFromSuperview()
      fallback = nil
    }

    func retire() {
      reset()
      sizeChanged = nil
      file = nil
      reader = nil
      style = nil
    }
  }
#endif
