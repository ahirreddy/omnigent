import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// A standalone workspace or embedded Markdown image in a native transcript text cell.
  final class TranscriptTableImageView: NSView, TranscriptTableBlockSurface {
    struct Image: Equatable {
      let source: String
      let alt: String

      init?(_ block: MarkdownBlock) {
        guard case .image(let source, let alt) = block,
          PullRequestMarkdownAttachment(source) == nil
        else { return nil }
        self.source = source
        self.alt = alt
      }

      var block: MarkdownBlock { .image(source: source, alt: alt) }
    }

    private var key: TranscriptTableImageSizes.Key?
    var piece: Int { key?.piece ?? -1 }
    var markdownTable: MarkdownTable? { nil }
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

    private let preview = MacChatImageView(frame: .zero)
    private let placeholder = NSView()
    private let progress = NSProgressIndicator()
    private weak var style: TranscriptTableTextStyle?
    private var image: Image?
    private var width: CGFloat = 0
    private var generation = -1
    private var request: Task<Void, Never>?
    private var failure: TranscriptTableBlockView?
    private var reason: String?
    private var rightToLeft = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      placeholder.wantsLayer = true
      placeholder.layer?.cornerRadius = Theme.Radius.small
      progress.style = .spinning
      progress.controlSize = .small
      progress.sizeToFit()
      placeholder.addSubview(progress)
      addSubview(placeholder)
      addSubview(preview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ image: Image, key: TranscriptTableImageSizes.Key, width: CGFloat,
      style: TranscriptTableTextStyle
    ) {
      let changed =
        self.key != key || self.image != image || self.style !== style
        || generation != style.markdownImages.generation
      self.width = width
      self.style = style
      if changed {
        reset()
        self.key = key
        self.image = image
        generation = style.markdownImages.generation
      }
      rightToLeft = style.environment.values?.layoutDirection == .rightToLeft
      preview.rightToLeft = rightToLeft
      preview.show(preview.photo, title: image.alt, enabled: style.controlsEnabled)
      placeholder.layer?.backgroundColor = (style.palette?.hover ?? .controlBackgroundColor).cgColor
      progress.setAccessibilityLabel("Loading image \(image.alt)")
      if let failure { failure.show(image.block, piece: piece, width: width, imageFailure: reason) }
      startIfVisible()
      needsLayout = true
    }

    private var fittedSize: CGSize {
      let photo = preview.photo.map {
        MacChatImageView.Geometry(natural: $0.image.size, canSave: $0.document != nil)
      }
      let known = key.flatMap { style?.markdownImages.geometry(for: $0) }
      return MacChatImageView.size(photo ?? known, width: width)
    }

    var idealHeight: CGFloat { failure?.idealHeight ?? fittedSize.height }

    override func layout() {
      super.layout()
      let fitted = fittedSize
      preview.frame = CGRect(
        x: rightToLeft ? bounds.width - fitted.width : 0, y: 0, width: fitted.width,
        height: fitted.height)
      let loadingWidth = min(160, bounds.width)
      placeholder.frame = CGRect(
        x: rightToLeft ? bounds.width - loadingWidth : 0, y: 0, width: loadingWidth,
        height: min(120, bounds.height))
      progress.setFrameOrigin(
        CGPoint(
          x: (loadingWidth - progress.frame.width) / 2,
          y: (placeholder.frame.height - progress.frame.height) / 2))
      failure?.frame = bounds
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil {
        preview.closePreview()
        request?.cancel()
        request = nil
        progress.stopAnimation(nil)
      } else {
        startIfVisible()
      }
    }

    private func startIfVisible() {
      guard unsafe window != nil, request == nil, preview.photo == nil, failure == nil,
        let image, let style, let key
      else { return }
      let links = style.environment.values?.workspaceImageLinks
      let scope = links?.scope
      let generation = self.generation
      progress.startAnimation(nil)
      request = Task { [weak self, weak style] in
        let result: Result<MacChatPhoto, any Error>
        do {
          let data = try await MarkdownImageSource.read(image.source, using: links)
          try Task.checkCancellation()
          let photo = try await MacChatPhoto.preview(from: data)
          result = .success(
            MacChatPhoto(
              data: data, image: photo,
              suggestedName: MarkdownImageSource(image.source)?.suggestedName))
        } catch {
          result = .failure(error)
        }
        guard !Task.isCancelled, let self, let style, self.key == key,
          style.markdownImages.generation == generation,
          style.environment.values?.workspaceImageLinks === links, links?.scope == scope
        else { return }
        request = nil
        progress.stopAnimation(nil)
        switch result {
        case .success(let photo):
          preview.show(photo, title: image.alt, enabled: style.controlsEnabled)
          style.markdownImages.store(
            .loaded(.init(natural: photo.image.size, canSave: photo.document != nil)), for: key)
        case .failure(let error):
          guard !(error is CancellationError) else { return }
          let reason = error.localizedDescription
          self.reason = reason
          let host = TranscriptTableBlockView.make(environment: style.environment)
          host.show(image.block, piece: piece, width: width, imageFailure: reason)
          failure = host
          addSubview(host)
          style.markdownImages.store(.failed(reason), for: key)
        }
        placeholder.isHidden = true
        needsLayout = true
        sizeChanged?()
      }
    }

    private func reset() {
      request?.cancel()
      request = nil
      progress.stopAnimation(nil)
      preview.show(nil, title: "", enabled: false)
      failure?.removeFromSuperview()
      failure = nil
      reason = nil
      placeholder.isHidden = false
    }
  }
#endif
