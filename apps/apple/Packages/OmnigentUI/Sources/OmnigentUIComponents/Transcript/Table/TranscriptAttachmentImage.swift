#if os(macOS)
  import AppKit

  /// A visible transcript image. The session owns its bytes and the row owns its controls.
  final class TranscriptAttachmentImage: MacChatImageView, TranscriptAttachmentCard {
    private(set) var file: Attachment?
    var sizeChanged: (() -> Void)?
    private weak var style: TranscriptTableTextStyle?
    private weak var reader: AttachmentPreviews?
    private var request: Task<Void, Never>?
    private var pendingIndicator: Task<Void, Never>?
    private var failure: String?
    private let progress: NSProgressIndicator
    private var fallback: TranscriptAttachmentButton?
    private var fill = NSColor.controlBackgroundColor

    init(progress: NSProgressIndicator = NSProgressIndicator()) {
      self.progress = progress
      super.init(frame: .zero)
      progress.style = .spinning
      progress.controlSize = .small
      progress.sizeToFit()
      addSubview(progress)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func size(width: CGFloat) -> CGSize {
      if let fallback { return fallback.size(width: width) }
      let known =
        photo.map { Geometry(natural: $0.image.size, canSave: $0.document != nil) }
        ?? file?.reference.flatMap { reader?.geometry.cached($0) }
      return Self.size(known, width: width)
    }

    func show(_ next: Attachment, style: TranscriptTableTextStyle, fill: NSColor) {
      let reader = style.environment.values?.attachmentPreviews
      if self.reader !== reader || file?.reference != next.reference {
        resetPreview()
      } else if file?.title != next.title, var photo {
        photo.document = ChatImageExport(data: photo.original, suggestedName: next.title)
        show(photo, title: next.title, enabled: style.controlsEnabled)
      }
      file = next
      self.reader = reader
      self.style = style
      self.fill = fill
      updateControls()
      loadIfVisible()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil {
        request?.cancel()
        request = nil
        stopLoadingIndicator()
      } else {
        loadIfVisible()
      }
    }

    private func loadIfVisible() {
      guard unsafe window != nil, let reader, let reference = file?.previewableImage,
        photo == nil, failure == nil, request == nil
      else { return }
      // Cached previews usually finish before an animated indicator needs to appear.
      pendingIndicator = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, let self, unsafe window != nil, request != nil else { return }
        progress.startAnimation(nil)
      }
      request = Task { [weak self] in
        do {
          let data = try await reader.data(for: reference)
          try Task.checkCancellation()
          let image = try await MacChatPhoto.preview(from: data)
          guard !Task.isCancelled, let self, let file else { return }
          let loaded = MacChatPhoto(data: data, image: image, suggestedName: file.title)
          show(loaded, title: file.title, enabled: style?.controlsEnabled ?? false)
          reader.geometry.store(
            Geometry(natural: loaded.image.size, canSave: loaded.document != nil), for: reference)
        } catch {
          guard !Task.isCancelled else { return }
          if error is CancellationError {
            self?.request = nil
            self?.stopLoadingIndicator()
            return
          }
          self?.failure = error.localizedDescription
        }
        self?.request = nil
        self?.updateControls()
        self?.sizeChanged?()
      }
    }

    private func stopLoadingIndicator() {
      pendingIndicator?.cancel()
      pendingIndicator = nil
      progress.stopAnimation(nil)
    }

    private func updateControls() {
      guard let style, let file else { return }
      let loading = photo == nil && failure == nil
      progress.isHidden = !loading
      if !loading { stopLoadingIndicator() }
      progress.setAccessibilityLabel("Loading image \(file.title)")
      show(photo, title: file.title, enabled: style.controlsEnabled)
      if let failure {
        let button = fallback ?? TranscriptAttachmentButton(frame: .zero)
        if fallback == nil { addSubview(button) }
        fallback = button
        button.show(file, style: style, fill: fill)
        button.toolTip = failure
        button.setAccessibilityHelp(
          [failure, button.isEnabled ? "Opens a preview" : ""]
            .filter { !$0.isEmpty }.joined(separator: ". "))
      }
      setAccessibilityChildren(
        [progress, preview, save, fallback].compactMap { $0 }.filter { !$0.isHidden })
      needsDisplay = true
      needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
      if !progress.isHidden {
        (style?.palette?.hover ?? .controlBackgroundColor).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
          .fill()
      }
    }

    override func layout() {
      super.layout()
      fallback?.frame = bounds
      progress.setFrameOrigin(
        CGPoint(
          x: (bounds.width - progress.frame.width) / 2,
          y: (bounds.height - progress.frame.height) / 2))
    }

    private func resetPreview() {
      stopLoadingIndicator()
      request?.cancel()
      request = nil
      show(nil, title: "", enabled: false)
      fallback?.retire()
      fallback = nil
      failure = nil
    }

    func retire() {
      sizeChanged = nil
      resetPreview()
      reader = nil
      file = nil
      removeFromSuperview()
    }
  }
#endif
