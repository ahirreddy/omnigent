#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension TranscriptTableTextMessage {
    struct CollectionImage {
      let source: String
      let alt: String
    }

    var collectionImage: CollectionImage? {
      guard role == .answer, !row.isStreaming, entries.count == 1,
        case .piece(let piece) = entries[0],
        case .block(.image(let source, let alt)) = piece.content,
        PullRequestMarkdownAttachment(source) == nil, MarkdownImageSource(source) != nil
      else { return nil }
      return CollectionImage(source: source, alt: alt)
    }
  }

  /// Cell measurements keep the original dimensions without starting offscreen image reads.
  final class TranscriptCollectionImageSizes {
    typealias Geometry = MobileMarkdownImagePreview.Geometry
    enum AttachmentSize {
      case loaded(Geometry)
      case unavailable
    }
    struct Key: Hashable {
      let id: String
      let version: Int
    }

    private var typeSize: InterfaceTextSize?
    private var enabled = true
    private var reader: WorkspaceFileLinks?
    private var viewer: WorkspaceFileLinks?
    private var scope: WorkspaceFileLinks.Scope?
    private(set) var generation = 0
    private(set) var previews: AttachmentPreviews?
    var attachments = BoundedCache<String, AttachmentSize>(limit: 256)
    var sizes = BoundedCache<Key, Geometry>(limit: 64)

    func recordAttachment(_ geometry: Geometry?, for reference: String) {
      if let previous = attachments.cached(reference) {
        switch (previous, geometry) {
        case (.loaded, .some), (.unavailable, .none): return
        default: attachments.removeAll { key, _ in key == reference }
        }
      }
      attachments.store(geometry.map(AttachmentSize.loaded) ?? .unavailable, for: reference)
    }

    func refresh(_ values: NativeViewContext) -> Bool {
      let next = values.workspaceImageLinks
      let nextScope = next?.scope
      let readerChanged =
        reader !== next || viewer !== values.workspaceFileLinks || scope != nextScope
      let geometryChanged = typeSize != values.dynamicTypeSize
      let uploadsChanged = previews !== values.attachmentPreviews
      guard readerChanged || geometryChanged || uploadsChanged || enabled != values.isEnabled
      else { return false }
      typeSize = values.dynamicTypeSize
      enabled = values.isEnabled
      previews = values.attachmentPreviews
      if uploadsChanged {
        attachments = BoundedCache(limit: attachments.capacity)
      }
      if readerChanged || geometryChanged { sizes = BoundedCache(limit: sizes.capacity) }
      if readerChanged {
        (reader, viewer, scope) = (next, values.workspaceFileLinks, nextScope)
        generation += 1
      }
      return true
    }
  }

  /// Markdown images and attachment previews both decode thumbnails only while mounted.
  final class TranscriptCollectionPhoto {
    private var task: Task<Void, Never>?
    private var photo: MobileChatPhoto?
    private(set) var reason: String?
    var needsRead: Bool { task == nil && reason == nil && photo?.preview == nil }

    func cancel() {
      task?.cancel()
      task = nil
    }

    func reset() {
      cancel()
      photo = nil
      reason = nil
    }

    func display(
      in view: MobileMarkdownImagePreview.Row, title: String, values: NativeViewContext
    ) {
      view.semanticContentAttribute =
        values.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      view.overrideUserInterfaceStyle = values.colorScheme == .dark ? .dark : .light
      view.backgroundColor = photo == nil ? ThemeColor.hover.resolve(in: values) : .clear
      view.show(photo, image: photo?.preview, title: title, enabled: values.isEnabled)
    }

    func start(
      name: String?, scale: CGFloat, read: @escaping @MainActor () async throws -> Data,
      current: @escaping @MainActor () -> Bool, changed: @escaping @MainActor () -> Void
    ) {
      guard needsRead else { return }
      let previous = photo
      task = Task { [weak self] in
        defer { if !Task.isCancelled { self?.task = nil } }
        guard !Task.isCancelled, current() else { return }
        do {
          let loaded: MobileChatPhoto
          if let previous {
            loaded = previous
          } else {
            let bytes = try await read()
            guard !Task.isCancelled, current() else { return }
            loaded = try MobileChatPhoto(data: bytes, suggestedName: name, scale: scale)
            self?.photo = loaded
            changed()
          }
          try await loaded.preparePreview()
          guard !Task.isCancelled, current() else { return }
        } catch {
          guard !(error is CancellationError), !Task.isCancelled, current() else { return }
          self?.reason = error.localizedDescription
          self?.photo = nil
        }
        changed()
      }
    }
  }

  final class TranscriptCollectionImageCell: UIView, TranscriptCollectionFlashRow,
    TranscriptCollectionMessageActions, UIContextMenuInteractionDelegate
  {
    let style: TranscriptCollectionTextStyle
    var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    private(set) var shown: TranscriptTableShown?
    var rowView: UIView { self }
    var kind: TranscriptTableCellKind? { .native(.answer) }
    var actionRow: Row? { message?.row }
    var selectionDocument: NSAttributedString? { nil }
    func endMessageSelection() {}

    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect = .zero
    private var height: CGFloat = 0
    private var generation = -1
    private var styleSerial = -1
    private let photo = TranscriptCollectionPhoto()
    private var message: TranscriptTableTextMessage?
    private var image: TranscriptTableTextMessage.CollectionImage?
    private var preview: MobileMarkdownImagePreview.Row?
    private var actions: TranscriptCollectionAnswerFooter?
    private var failure: UIButton?
    private var key: TranscriptCollectionImageSizes.Key? {
      shown.map { .init(id: $0.id, version: $0.version) }
    }

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      accessibilityContainerType = .semanticGroup
      addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { nil }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != styleSerial || style.images.generation != generation
      else { return }
      guard let message = style.message(for: row, version: version),
        let image = message.collectionImage
      else { return }
      if shown?.id != row.id || shown?.version != version || style.images.generation != generation {
        photo.reset()
        failure?.removeFromSuperview()
        failure = nil
        preview?.show(nil, image: nil, title: "", enabled: false)
      }
      self.message = message
      self.image = image
      generation = style.images.generation
      styleSerial = style.serial
      shown = next
      accessibilityIdentifier = "message-\(message.row.id)"
      display()
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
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

    func didLeaveScreen() { endFlash() }
    func idealHeight(at width: CGFloat) -> CGFloat { height }

    private func display() {
      guard let image, let values = style.environment.unobservedValues else { return }
      if window != nil {
        let view = preview ?? MobileMarkdownImagePreview.Row(frame: .zero)
        if preview == nil {
          preview = view
          addSubview(view)
        }
        photo.display(in: view, title: image.alt, values: values)
        view.preview.accessibilityCustomActions = messageAccessibilityActions()
        view.isHidden = photo.reason != nil
        if let geometry = view.geometry, let key { style.images.sizes.store(geometry, for: key) }
      }
      place()
      startRead()
    }

    private func startRead() {
      guard window != nil, photo.needsRead, let image, let key,
        let values = style.environment.unobservedValues
      else { return }
      let reader = values.workspaceImageLinks
      let scope = reader?.scope
      let generation = self.generation
      photo.start(
        name: MarkdownImageSource(image.source)?.suggestedName, scale: values.displayScale,
        read: { try await MarkdownImageSource.read(image.source, using: reader) },
        current: { [weak self] in
          self?.key == key && self?.style.images.generation == generation
            && self?.style.environment.unobservedValues?.workspaceImageLinks === reader
            && reader?.scope == scope
        },
        changed: { [weak self] in self?.changed() })
    }

    private func changed() {
      let old = height
      display()
      if height != old { sizeChanged?(self) }
    }

    private func place() {
      guard let shown, let key, let message, let image else { return }
      let metrics = style.metrics(width: shown.width)
      let width = metrics.columnWidth
      let geometry = preview?.geometry ?? style.images.sizes.cached(key)
      let size = MobileMarkdownImagePreview.Geometry.size(
        geometry, in: .init(width: width, height: nil))
      let rtl = style.layoutDirection == .rightToLeft
      preview?.frame = CGRect(
        x: metrics.columnX + (rtl ? width - size.width : 0), y: 0, width: size.width,
        height: size.height)
      var bottom = size.height
      if let reason = photo.reason, let values = style.environment.unobservedValues {
        let button = showFailure(image, reason: reason, values: values)
        let natural = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let fitted = CGSize(width: min(natural.width, width), height: ceil(natural.height))
        button.frame = CGRect(
          x: metrics.columnX + (rtl ? width - fitted.width : 0), y: 0, width: fitted.width,
          height: fitted.height)
        bottom = fitted.height
      }
      if message.decoration.showsActions || message.decoration.workedFor != nil {
        let footer = actions ?? TranscriptCollectionAnswerFooter(style: style)
        if actions == nil {
          actions = footer
          addSubview(footer)
          footer.sizeChanged = { [weak self] in self?.changed() }
        }
        let footerHeight = footer.show(message.row, decoration: message.decoration, width: width)
        let footerY = bottom + (footerHeight > 0 ? Theme.Spacing.small : 0)
        footer.frame = CGRect(x: metrics.columnX, y: footerY, width: width, height: footerHeight)
        bottom = footer.frame.maxY
      } else {
        actions?.removeFromSuperview()
        actions = nil
      }
      flashFrame = CGRect(x: metrics.columnX, y: 0, width: width, height: bottom).insetBy(
        dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
      height = ceil(bottom + Theme.Spacing.row)
    }

    private func showFailure(
      _ image: TranscriptTableTextMessage.CollectionImage, reason: String, values: NativeViewContext
    ) -> UIButton {
      let button = failure ?? TouchPrimaryActionButton(type: .system)
      if failure == nil {
        failure = button
        button.addTarget(self, action: #selector(openFailedFile(_:)), for: .primaryActionTriggered)
        addSubview(button)
      }
      let target = MarkdownImageSource.failureTarget(
        image.source, viewer: values.workspaceFileLinks, reader: values.workspaceImageLinks)
      let alt = image.alt.isEmpty ? "Image" : image.alt
      let title = target.map { URL(filePath: $0.path).lastPathComponent } ?? alt
      var configuration = UIButton.Configuration.plain()
      configuration.attributedTitle = AttributedString(
        title, attributes: AttributeContainer().font(.preferredFont(forTextStyle: .callout)))
      configuration.image = UIImage(systemName: "photo")
      configuration.imagePadding = Theme.Spacing.small
      configuration.contentInsets = NSDirectionalEdgeInsets(
        top: Theme.Spacing.small, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
        trailing: Theme.Spacing.medium)
      configuration.background.backgroundColor = ThemeColor.hover.resolve(in: values)
      configuration.background.cornerRadius = Theme.Radius.small
      configuration.baseForegroundColor = .secondaryLabel
      button.configuration = configuration
      button.semanticContentAttribute =
        values.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      button.accessibilityLabel = target.map { "Open \($0.path)" } ?? "\(alt), not shown: \(reason)"
      button.accessibilityTraits = target == nil ? .staticText : .button
      button.accessibilityHint = reason
      button.accessibilityIdentifier = target == nil ? nil : "chat-image-open-file"
      button.isEnabled = values.isEnabled
      button.isUserInteractionEnabled = target != nil && values.isEnabled
      return button
    }

    @objc private func openFailedFile(_ sender: UIButton) {
      guard sender === failure, photo.reason != nil, let image,
        let values = style.environment.unobservedValues,
        let viewer = values.workspaceFileLinks,
        let target = MarkdownImageSource.failureTarget(
          image.source, viewer: viewer, reader: values.workspaceImageLinks)
      else { return }
      viewer.open(target)
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        self.map { UIMenu(children: $0.messageMenu()) }
      }
    }
  }
#endif
