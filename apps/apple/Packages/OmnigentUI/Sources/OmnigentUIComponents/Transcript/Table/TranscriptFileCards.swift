import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TranscriptTableFileCards = TranscriptFileCards
  typealias TranscriptAttachmentButton = TranscriptAttachmentFileButton
  private typealias AttachmentImageCard = TranscriptAttachmentImage
#else
  import UIKit
  typealias TranscriptCollectionFileCards = TranscriptFileCards
  typealias TranscriptCollectionFileCard = TranscriptAttachmentFileButton
  private typealias AttachmentImageCard = TranscriptCollectionAttachmentImage
#endif

/// Shared font and sizing metrics for file attachment cards.
struct TranscriptFileCardMetrics {
  let name: NativeFont
  let detail: NativeFont
  let symbolSize: CGFloat
  let scale: CGFloat

  init(_ values: NativeViewContext) {
    scale = max(1, values.displayScale)
    name = values.font(.callout)
    detail = values.font(.caption2)
    symbolSize = values.font(.body).pointSize
  }

  var nameHeight: CGFloat { ceil(name.lineHeight * scale) / scale }
  var detailHeight: CGFloat { ceil(detail.lineHeight * scale) / scale }

  func iconSize(for file: Attachment) -> CGSize {
    NativeImage.symbol(file.cardSymbol, pointSize: symbolSize)?.size ?? .zero
  }

  func size(of file: Attachment, width: CGFloat) -> CGSize {
    let titleWidth = NSAttributedString(string: file.title, attributes: [.font: name]).size().width
    let subtitleWidth =
      NSAttributedString(string: file.cardSubtitle, attributes: [.font: detail]).size().width
    let innerWidth =
      ceil(max(titleWidth, subtitleWidth)) + iconSize(for: file).width + Theme.Spacing.small
    return CGSize(
      width: min(max(0, width), innerWidth + 2 * Theme.Spacing.medium),
      height: nameHeight + detailHeight + 2 * Theme.Spacing.small)
  }
}

@MainActor
protocol TranscriptAttachmentCard: NativeView {
  var file: Attachment? { get }
  func show(
    _ file: Attachment, metrics: TranscriptFileCardMetrics, style: TranscriptNativeTextStyle,
    environment: NativeViewContext)
  func cardSize(width: CGFloat, metrics: TranscriptFileCardMetrics) -> CGSize
  func retire()
}

// MARK: - TranscriptFileCards

/// Wrapping strip of message attachment cards and inline image previews.
final class TranscriptFileCards: TranscriptFlippedView {
  fileprivate weak var style: TranscriptNativeTextStyle?
  fileprivate var cards: [any TranscriptAttachmentCard] = []
  fileprivate var files: [Attachment] = []
  fileprivate var rowID: String?
  fileprivate var shownWidth: CGFloat = -1
  fileprivate var styleSerial = -1
  fileprivate(set) var accessory: TranscriptTableAccessory?
  fileprivate(set) var idealSize = CGSize.zero
  var onToggle: (@MainActor () -> Void)?
  var sizeChanged: (() -> Void)?

  #if os(iOS)
    fileprivate var layout: TranscriptCollectionStripLayout?
    fileprivate var measuredWidth: CGFloat?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(isElement: false)
    configurePlatformContainer()
  }

  convenience init(style: TranscriptNativeTextStyle) {
    self.init(frame: .zero)
    self.style = style
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func retire() {
    for card in cards { card.retire() }
  }

  fileprivate func syncCards(
    _ files: [Attachment], style: TranscriptNativeTextStyle, values: NativeViewContext,
    sameRow: Bool
  ) {
    let metrics = TranscriptFileCardMetrics(values)
    var remaining = Dictionary(grouping: cards.reversed()) { $0.file?.id }
    cards = files.map { file in
      let showsImage = values.attachmentPreviews != nil && file.previewableImage != nil
      let kept = sameRow ? remaining[file.id]?.popLast() : nil
      let view: any TranscriptAttachmentCard
      if let kept, (kept is AttachmentImageCard) == showsImage {
        view = kept
      } else {
        kept?.retire()
        kept?.removeFromSuperview()
        if showsImage {
          let image = AttachmentImageCard()
          image.sizeChanged = { [weak self] in self?.cardDidResize() }
          view = image
        } else {
          view = TranscriptAttachmentFileButton(frame: .zero)
        }
        addSubview(view)
      }
      view.show(file, metrics: metrics, style: style, environment: values)
      return view
    }
    for retired in remaining.values.joined() {
      retired.retire()
      retired.removeFromSuperview()
    }
    setTranscriptAccessibilityChildren(cards)
  }
}

// MARK: - TranscriptAttachmentFileButton

/// Clickable file attachment chip with SF Symbol, title, subtitle, and Copy Reference action.
final class TranscriptAttachmentFileButton: ContentButton, TranscriptAttachmentCard {
  private(set) var file: Attachment?
  private weak var style: TranscriptNativeTextStyle?
  private let icon = NativeIcon()
  private let name = NativeLabel("", lines: 1)
  private let detail = NativeLabel("", secondary: true, lines: 1)
  private var mirrored = false
  private var nameHeight: CGFloat = 0
  private var detailHeight: CGFloat = 0
  private var iconSize = CGSize.zero

  #if os(macOS)
    private static var cachedSizes = BoundedCache<Attachment, CGSize>(limit: 256)
    override var isFlipped: Bool { true }

    static func size(_ file: Attachment, width: CGFloat) -> CGSize {
      let natural = cachedSizes.value(for: file) {
        let metrics = TranscriptFileCardMetrics(NativeViewContext())
        return metrics.size(of: file, width: .greatestFiniteMagnitude)
      }
      return CGSize(width: min(max(0, width), natural.width), height: natural.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      frame.contains(point) ? self : nil
    }

    override func highlight(_ flag: Bool) {
      super.highlight(flag)
      setOpacity(isEnabled ? (flag ? 0.8 : 1) : 0.5)
    }

    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
        .fill()
    }

    override func layout() {
      super.layout()
      layoutContent()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      layoutContent()
    }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(role: .button, isElement: true)
    for child in [icon, name, detail] as [NativeView] {
      child.configureAccessibility(isElement: false)
      addSubview(child)
    }
    configureButtonChrome()
    setPrimaryAction(target: self, action: #selector(open))
  }

  convenience init() { self.init(frame: .zero) }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    _ attachment: Attachment, metrics: TranscriptFileCardMetrics, style: TranscriptNativeTextStyle,
    environment: NativeViewContext
  ) {
    self.style = style
    if file != attachment {
      prepareForAttachmentChange(attachment, environment: environment)
      file = attachment
      name.value = attachment.title
      detail.value = attachment.cardSubtitle
      configureAccessibility(id: "attachment-\(attachment.id)", label: attachment.cardLabel)
      setToolTip(attachment.reference ?? attachment.title)
    }
    nameHeight = metrics.nameHeight
    detailHeight = metrics.detailHeight
    name.font = metrics.name
    detail.font = metrics.detail
    let secondary = style.palette?.secondary ?? .secondaryLabel
    icon.show(symbol: attachment.cardSymbol, pointSize: metrics.symbolSize, tintColor: secondary)
    iconSize = metrics.iconSize(for: attachment)
    mirrored = style.layoutDirection == .rightToLeft
    let alignment: NSTextAlignment = mirrored ? .right : .left
    name.align(alignment)
    detail.align(alignment)
    name.textColor = style.palette?.text ?? .primaryLabel
    detail.textColor = secondary
    setSurface(
      background: ThemeColor.surface.resolve(in: environment),
      border: ThemeColor.border.resolve(in: environment),
      borderWidth: environment.colorSchemeContrast == .increased ? 1.5 : 0.5,
      cornerRadius: Theme.Radius.medium)
    isEnabled =
      environment.isEnabled && style.canOpenAttachments && attachment.copyableReference != nil
    setAccessibilityHelpOptional(
      isEnabled ? String(localized: "Opens a preview", locale: environment.locale) : nil)
    setOpacity(isEnabled ? 1 : 0.5)
    requestLayout()
  }

  func showFailure(_ reason: String) {
    setToolTip(reason)
    let hint = [reason, isEnabled ? String(localized: "Opens a preview") : ""]
      .filter { !$0.isEmpty }.joined(separator: ". ")
    setAccessibilityHelpOptional(hint)
  }

  func retire() {
    file = nil
    style = nil
    isEnabled = false
    clearButtonState()
  }

  @objc private func open() {
    guard isEnabled, let file, file.copyableReference != nil else { return }
    style?.environment.values?.conversationActions.openAttachment?(file)
  }

  private func layoutContent() {
    let inset = Theme.Spacing.medium
    let iconWidth = min(iconSize.width, max(0, bounds.width - 2 * inset))
    icon.frame = CGRect(
      x: mirrored ? bounds.width - inset - iconWidth : inset,
      y: (bounds.height - iconSize.height) / 2, width: iconWidth, height: iconSize.height)
    let leading = inset + iconWidth + Theme.Spacing.small
    let labelX = mirrored ? inset : leading
    let width = max(0, bounds.width - leading - inset)
    name.frame = CGRect(x: labelX, y: Theme.Spacing.small, width: width, height: nameHeight)
    detail.frame = CGRect(x: labelX, y: name.frame.maxY, width: width, height: detailHeight)
  }
}

// MARK: - Platform Attachment Previews & Layout

#if os(macOS)
  extension TranscriptFileCards: TranscriptTableAccessorySurface {
    fileprivate func configurePlatformContainer() {}
    fileprivate func cardDidResize() { placeCards(notify: true) }

    static func measure(
      _ files: [Attachment], width: CGFloat, previews: AttachmentPreviews? = nil
    ) -> CGSize {
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.small)
      for file in files {
        if let previews, let reference = file.previewableImage {
          _ = cursor.place(
            TranscriptAttachmentImage.size(previews.geometry.cached(reference), width: width))
        } else {
          _ = cursor.place(TranscriptAttachmentFileButton.size(file, width: width))
        }
      }
      return cursor.size
    }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard case .attachments(let files) = accessory, let style,
        let values = style.environment.values
      else { return }
      guard
        self.rowID != rowID || self.accessory != accessory || shownWidth != width
          || styleSerial != style.serial
      else { return }
      if self.rowID != rowID || self.accessory != accessory || styleSerial != style.serial {
        syncCards(files, style: style, values: values, sameRow: self.rowID == rowID)
      }
      self.files = files
      self.rowID = rowID
      self.accessory = accessory
      shownWidth = width
      styleSerial = style.serial
      placeCards(notify: false)
    }

    private func placeCards(notify: Bool) {
      let metrics = TranscriptFileCardMetrics(style?.environment.values ?? NativeViewContext())
      var cursor = FlowLayout.Cursor(width: shownWidth, spacing: Theme.Spacing.small)
      for card in cards {
        let size = card.cardSize(width: shownWidth, metrics: metrics)
        let frame = CGRect(origin: cursor.place(size), size: size)
        if card.frame != frame { card.frame = frame }
      }
      if idealSize != cursor.size {
        idealSize = cursor.size
        if notify { sizeChanged?() }
      }
    }
  }

  extension TranscriptAttachmentFileButton {
    fileprivate func configureButtonChrome() {
      isBordered = false
      title = ""
      focusRingType = .exterior
      cell?.setAccessibilityElement(false)
      attachContextMenu { [weak self] in
        guard let reference = self?.file?.copyableReference else { return [] }
        return [
          NativeMenuItem(title: "Copy Reference", symbol: "doc.on.doc") {
            Pasteboard.copy(reference)
          }
        ]
      }
    }

    fileprivate func prepareForAttachmentChange(
      _ attachment: Attachment, environment _: NativeViewContext
    ) {
      cancelPress()
    }

    func cardSize(width: CGFloat, metrics _: TranscriptFileCardMetrics) -> CGSize {
      guard let file else { return .zero }
      return Self.size(file, width: width)
    }

    fileprivate func clearButtonState() {}
  }

  /// Visible macOS transcript image preview with lazy byte loading and file-card fallback.
  final class TranscriptAttachmentImage: MacChatImageView, TranscriptAttachmentCard {
    private(set) var file: Attachment?
    var sizeChanged: (() -> Void)?
    private weak var style: TranscriptTableTextStyle?
    private weak var reader: AttachmentPreviews?
    private var request: Task<Void, Never>?
    private var pendingIndicator: Task<Void, Never>?
    private var failure: String?
    private let progress = NativeSpinner(size: .small, spinning: false)
    private var fallback: TranscriptAttachmentFileButton?
    private var lastMetrics = TranscriptFileCardMetrics(NativeViewContext())

    init() {
      super.init(frame: .zero)
      addSubview(progress)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func cardSize(width: CGFloat, metrics: TranscriptFileCardMetrics) -> CGSize {
      if let fallback { return fallback.cardSize(width: width, metrics: metrics) }
      let known =
        photo.map { Geometry(natural: $0.image.size, canSave: $0.document != nil) }
        ?? file?.reference.flatMap { reader?.geometry.cached($0) }
      return Self.size(known, width: width)
    }

    func show(
      _ next: Attachment, metrics: TranscriptFileCardMetrics, style: TranscriptTableTextStyle,
      environment: NativeViewContext
    ) {
      lastMetrics = metrics
      let reader = environment.attachmentPreviews
      if self.reader !== reader || file?.reference != next.reference {
        resetPreview()
      } else if file?.title != next.title, var photo {
        photo.document = ChatImageExport(data: photo.original, suggestedName: next.title)
        show(photo, title: next.title, enabled: style.controlsEnabled)
      }
      file = next
      self.reader = reader
      self.style = style
      updateControls()
      loadIfVisible()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if !isAttachedToWindow {
        request?.cancel()
        request = nil
        stopLoadingIndicator()
      } else {
        loadIfVisible()
      }
    }

    private func loadIfVisible() {
      guard isAttachedToWindow, let reader, let reference = file?.previewableImage,
        photo == nil, failure == nil, request == nil
      else { return }
      pendingIndicator = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, let self, isAttachedToWindow, request != nil else { return }
        progress.isSpinning = true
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
      progress.isSpinning = false
    }

    private func updateControls() {
      guard let style, let file else { return }
      let loading = photo == nil && failure == nil
      progress.isHidden = !loading
      if !loading { stopLoadingIndicator() }
      progress.configureAccessibility(label: "Loading image \(file.title)")
      show(photo, title: file.title, enabled: style.controlsEnabled)
      if let failure, let values = style.environment.values {
        let button = fallback ?? TranscriptAttachmentFileButton(frame: .zero)
        if fallback == nil { addSubview(button) }
        fallback = button
        button.show(file, metrics: lastMetrics, style: style, environment: values)
        button.showFailure(failure)
      }
      setAccessibilityChildren(
        [progress, preview, save, fallback].compactMap { $0 }.filter { !$0.isHidden })
      setNeedsRedraw()
      requestLayout()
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
      let size = progress.intrinsicContentSize
      progress.frame = CGRect(
        x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
        width: size.width, height: size.height)
    }

    private func resetPreview() {
      stopLoadingIndicator()
      request?.cancel()
      request = nil
      show(nil, title: "", enabled: false)
      fallback?.retire()
      fallback?.removeFromSuperview()
      fallback = nil
      failure = nil
    }

    func retire() {
      sizeChanged = nil
      resetPreview()
      reader = nil
      file = nil
    }
  }
#else
  extension TranscriptFileCards {
    fileprivate func configurePlatformContainer() {
      accessibilityContainerType = .semanticGroup
    }

    fileprivate func cardDidResize() {
      measuredWidth = nil
      sizeChanged?()
    }

    func show(_ files: [Attachment], width: CGFloat, style: TranscriptCollectionTextStyle) -> CGSize
    {
      if measuredWidth == width, self.files == files, styleSerial == style.serial, let layout {
        return layout.size
      }
      guard let values = style.environment.values else { return .zero }
      let layout = TranscriptCollectionStripLayout(
        files: files, width: width, metrics: .init(values), images: style.images)
      show(files, layout: layout, style: style)
      measuredWidth = width
      return layout.size
    }

    func show(
      _ files: [Attachment], layout: TranscriptCollectionStripLayout,
      style: TranscriptCollectionTextStyle
    ) {
      guard self.files != files || self.layout != layout || styleSerial != style.serial,
        let values = style.environment.values
      else { return }
      self.style = style
      measuredWidth = nil
      self.files = files
      self.layout = layout
      styleSerial = style.serial
      syncCards(files, style: style, values: values, sameRow: true)
      let mirrored = style.layoutDirection == .rightToLeft
      for (card, bounds) in zip(cards, layout.frames) {
        var frame = bounds
        if mirrored { frame.origin.x = layout.size.width - frame.maxX }
        if card.frame != frame { card.frame = frame }
      }
    }

    func menu(at location: CGPoint) -> UIMenu? {
      guard let file = cards.first(where: { $0.frame.contains(location) })?.file,
        let reference = file.copyableReference
      else { return nil }
      return NativeMenu.makeUIMenu([
        NativeMenuItem(title: String(localized: "Copy Reference"), symbol: "doc.on.doc") {
          Pasteboard.copy(reference)
        }
      ])
    }
  }

  extension TranscriptAttachmentFileButton {
    fileprivate func configureButtonChrome() { clipsToBounds = true }

    fileprivate func prepareForAttachmentChange(
      _ attachment: Attachment, environment: NativeViewContext
    ) {
      accessibilityCustomActions = attachment.copyableReference.map { reference in
        [
          UIAccessibilityCustomAction(
            name: String(localized: "Copy Reference", locale: environment.locale)
          ) { _ in
            Pasteboard.copy(reference)
            return true
          }
        ]
      }
    }

    func cardSize(width: CGFloat, metrics: TranscriptFileCardMetrics) -> CGSize {
      guard let file else { return .zero }
      return metrics.size(of: file, width: width)
    }

    fileprivate func clearButtonState() { accessibilityCustomActions = nil }
  }

  extension TranscriptCollectionStripLayout {
    func below(_ column: CGRect, mirrored: Bool) -> CGRect {
      let leading = mirrored ? column.maxX - size.width : column.minX
      return CGRect(
        origin: CGPoint(x: leading, y: column.maxY + Theme.Spacing.small), size: size)
    }

    init(
      files: [Attachment], width: CGFloat, metrics: TranscriptFileCardMetrics,
      images: TranscriptCollectionImageSizes
    ) {
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.small)
      frames = files.map { file in
        let size = images.size(of: file, width: width) ?? metrics.size(of: file, width: width)
        return CGRect(origin: cursor.place(size), size: size)
      }
      size = cursor.size
    }
  }

  extension TranscriptCollectionImageSizes {
    func size(of file: Attachment, width: CGFloat) -> CGSize? {
      guard previews != nil, let reference = file.previewableImage else { return nil }
      let proposal = ControlSizeLimit(width: width, height: nil)
      switch attachments.cached(reference) {
      case .loaded(let geometry): return Geometry.size(geometry, in: proposal)
      case .unavailable: return nil
      case nil: return Geometry.size(nil, in: proposal)
      }
    }
  }

  extension TranscriptCollectionTextStyle {
    func stripLayout(for message: TranscriptTableTextMessage, width: CGFloat)
      -> TranscriptCollectionStripLayout?
    {
      guard let accessory = message.messageAccessory else { return nil }
      return stripLayout(accessory, available: textWidth(of: message, width: width))
    }

    func stripLayout(_ accessory: TranscriptTableAccessory, available: CGFloat)
      -> TranscriptCollectionStripLayout?
    {
      switch accessory {
      case .mentions(let paths):
        return TranscriptCollectionStripLayout(
          paths, width: available, font: captionFont, scale: scale)
      case .attachments(let files):
        guard let values = environment.values else { return nil }
        return TranscriptCollectionStripLayout(
          files: files, width: available, metrics: .init(values), images: images)
      default:
        return nil
      }
    }
  }

  extension TranscriptCollectionTextView {
    func placeMessageStrip(
      _ message: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames
    ) {
      guard case .attachments(let files) = message.messageAccessory, let frame = frames.strip,
        let layout = frames.stripLayout
      else {
        clearFileCards()
        placeMentions(message, frames: frames)
        return
      }
      clearMentions()
      placeFileCards(files, in: self, frame: frame, layout: layout)
    }

    func placeProseFiles(
      _ message: TranscriptTableTextMessage, in parent: UIView, column: CGRect
    ) -> CGRect {
      guard let accessory = message.messageAccessory, case .attachments(let files) = accessory,
        let layout = style.stripLayout(accessory, available: column.width)
      else {
        clearFileCards()
        return column
      }
      let frame = layout.below(column, mirrored: style.layoutDirection == .rightToLeft)
      placeFileCards(files, in: parent, frame: frame, layout: layout)
      return column.union(frame)
    }

    private func placeFileCards(
      _ files: [Attachment], in parent: UIView, frame: CGRect,
      layout: TranscriptCollectionStripLayout
    ) {
      let view = fileCards ?? TranscriptCollectionFileCards(frame: frame)
      if view.superview !== parent {
        fileCards = view
        view.sizeChanged = { [weak self] in self?.showAgain() }
        accessibilityElements = nil
        parent.addSubview(view)
      }
      view.frame = frame
      view.show(files, layout: layout, style: style)
    }

    func clearMessageStrip() {
      clearFileCards()
      clearMentions()
    }

    private func clearFileCards() {
      guard let fileCards else { return }
      fileCards.retire()
      fileCards.removeFromSuperview()
      self.fileCards = nil
      accessibilityElements = nil
    }
  }

  /// Visible iOS transcript image preview with thumbnail decoding and file-card fallback.
  final class TranscriptCollectionAttachmentImage: UIView, TranscriptAttachmentCard {
    private(set) var file: Attachment?
    var sizeChanged: (() -> Void)?
    private weak var style: TranscriptCollectionTextStyle?
    private weak var reader: AttachmentPreviews?
    private let photo = TranscriptCollectionPhoto()
    private var preview: MobileMarkdownImagePreview.Row?
    private var fallback: TranscriptAttachmentFileButton?

    func show(
      _ next: Attachment, metrics _: TranscriptFileCardMetrics,
      style: TranscriptCollectionTextStyle, environment: NativeViewContext
    ) {
      if file != next || reader !== environment.attachmentPreviews { reset() }
      self.style = style
      reader = environment.attachmentPreviews
      file = next
      display()
    }

    func cardSize(width _: CGFloat, metrics _: TranscriptFileCardMetrics) -> CGSize { .zero }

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
      let button = fallback ?? TranscriptAttachmentFileButton()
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
