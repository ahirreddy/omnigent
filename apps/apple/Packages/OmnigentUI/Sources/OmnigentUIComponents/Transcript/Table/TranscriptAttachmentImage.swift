#if os(macOS)
  import AppKit

  /// A visible transcript image. The session owns its bytes and the row owns its controls.
  final class TranscriptAttachmentImage: NSView, TranscriptAttachmentCard {
    struct Geometry {
      let natural: CGSize
      let canSave: Bool
    }

    private static let saveWidth: CGFloat = 28
    private static let gap = Theme.Spacing.extraSmall
    private(set) var file: Attachment?
    var sizeChanged: (() -> Void)?
    private weak var style: TranscriptTableTextStyle?
    private weak var reader: AttachmentPreviews?
    private var request: Task<Void, Never>?
    private var pendingIndicator: Task<Void, Never>?
    private var failure: String?
    private var original: Data?
    private var document: ChatImageExport?
    private weak var sheet: NSWindow?
    private let preview = MacPressButton()
    private let save = MacPressButton()
    private let progress: NSProgressIndicator
    private var fallback: TranscriptAttachmentButton?
    private var fill = NSColor.controlBackgroundColor
    override var isFlipped: Bool { true }

    init(progress: NSProgressIndicator = NSProgressIndicator()) {
      self.progress = progress
      super.init(frame: .zero)
      setAccessibilityElement(false)
      preview.isBordered = false
      preview.imagePosition = .imageOnly
      preview.imageScaling = .scaleProportionallyDown
      preview.wantsLayer = true
      preview.layer?.cornerRadius = Theme.Radius.small
      preview.layer?.masksToBounds = true
      preview.target = self
      preview.action = #selector(enlarge)
      preview.toolTip = "Click to enlarge"
      preview.setAccessibilityHelp("Opens the image larger")
      preview.setAccessibilityIdentifier("chat-image-preview")
      save.bezelStyle = .accessoryBarAction
      save.imagePosition = .imageOnly
      save.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
      save.target = self
      save.action = #selector(saveOriginal)
      save.toolTip = "Save the original image"
      save.setAccessibilityLabel("Save Image…")
      save.setAccessibilityIdentifier("chat-image-save")
      progress.style = .spinning
      progress.controlSize = .small
      progress.sizeToFit()
      for view in [preview, save, progress] as [NSView] { addSubview(view) }
      preview.isHidden = true
      save.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func size(_ geometry: Geometry?, width: CGFloat) -> CGSize {
      let width = max(width, 0)
      guard let geometry else { return CGSize(width: min(160, width), height: 120) }
      let reserved = geometry.canSave ? min(width, saveWidth + gap) : 0
      let imageWidth = min(max(width - reserved, 0), 560)
      let ratio = min(imageWidth / geometry.natural.width, 256 / geometry.natural.height, 1)
      return CGSize(
        width: min(width, max(28, ceil(geometry.natural.width * ratio)) + reserved),
        height: max(28, ceil(geometry.natural.height * ratio)))
    }

    func size(width: CGFloat) -> CGSize {
      if let fallback { return fallback.size(width: width) }
      let known =
        preview.image.map { Geometry(natural: $0.size, canSave: document != nil) }
        ?? file?.reference.flatMap { reader?.geometry.cached($0) }
      return Self.size(known, width: width)
    }

    func show(_ next: Attachment, style: TranscriptTableTextStyle, fill: NSColor) {
      let reader = style.environment.values?.attachmentPreviews
      if self.reader !== reader || file?.reference != next.reference {
        resetPreview()
      } else if file?.title != next.title, let data = document?.data {
        document = ChatImageExport(data: data, suggestedName: next.title)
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
        preview.image == nil, failure == nil, request == nil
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
          let thumbnail = await ChatImageThumbnail.decode(data)
          try Task.checkCancellation()
          guard let self else { return }
          let image = thumbnail?.imageViewSource() ?? NSImage(data: data)
          guard let image, image.size.width > 0, image.size.height > 0 else {
            throw WorkspaceImageError.notAnImage
          }
          original = data
          document = ChatImageExport(data: data, suggestedName: file?.title)
          preview.image = image
          reader.geometry.store(
            Geometry(natural: image.size, canSave: document != nil), for: reference)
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
      let loading = preview.image == nil && failure == nil
      progress.isHidden = !loading
      if !loading { stopLoadingIndicator() }
      progress.setAccessibilityLabel("Loading image \(file.title)")
      preview.isHidden = preview.image == nil
      preview.setAccessibilityLabel(file.title.isEmpty ? "Image" : file.title)
      let enabled = style.controlsEnabled
      preview.isEnabled = enabled && preview.image != nil
      save.isEnabled = enabled && document != nil
      save.isHidden = document == nil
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
      let reserved = document == nil ? 0 : min(bounds.width, Self.saveWidth + Self.gap)
      preview.frame = CGRect(x: 0, y: 0, width: bounds.width - reserved, height: bounds.height)
      let saveWidth = min(bounds.width, Self.saveWidth)
      save.frame = CGRect(x: bounds.width - saveWidth, y: 0, width: saveWidth, height: 28)
    }

    @objc private func enlarge() {
      guard let original, let image = NSImage(data: original), let natural = preview.image?.size,
        let parent = unsafe window, parent.attachedSheet == nil
      else { return }
      let sheet = MacChatImagePanel(
        image: image, natural: natural, title: file?.title ?? "", document: document, owner: parent)
      self.sheet = sheet
      parent.beginSheet(sheet)
    }

    @objc private func saveOriginal() {
      guard let document else { return }
      MessageTextExport.save(
        document.data, name: document.filename, type: document.type, from: self)
    }

    private func resetPreview() {
      stopLoadingIndicator()
      request?.cancel()
      request = nil
      preview.cancelPress()
      save.cancelPress()
      if let sheet { sheet.sheetParent?.endSheet(sheet) }
      self.sheet = nil
      fallback?.retire()
      fallback = nil
      failure = nil
      preview.image = nil
      original = nil
      document = nil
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
