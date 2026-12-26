import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

private typealias TextStyle = TranscriptNativeTextStyle
private typealias CardMetrics = TranscriptFileCardMetrics
private typealias StripLayout = TranscriptCollectionStripLayout
private typealias FileBtn = TranscriptAttachmentFileButton

struct TranscriptFileCardMetrics {
  let (name, detail): (NativeFont, NativeFont)
  let (symbolSize, scale): (CGFloat, CGFloat)
  init(_ ctx: TabCtx) {
    (scale, name, detail, symbolSize) = (
      max(1, ctx.displayScale), ctx.font(.callout), ctx.font(.caption2), ctx.font(.body).pointSize)
  }
  var nameHeight: CGFloat { ceil(name.lineHeight * scale) / scale }
  var detailHeight: CGFloat { ceil(detail.lineHeight * scale) / scale }
  func iconSize(for file: Attachment) -> CGSize {
    NativeImage.symbol(file.cardSymbol, pointSize: symbolSize)?.size ?? .zero
  }
  func size(of file: Attachment, width: CGFloat) -> CGSize {
    let innerW = ceil(max(AttrStr.styled(file.title, font: name).size().width, AttrStr.styled(file.cardSubtitle, font: detail).size().width))
      + iconSize(for: file).width + Gap.small
    return cgSize(min(max(0, width), innerW + 2 * Gap.medium), nameHeight + detailHeight + 2 * Gap.small)
  }
}
@MainActor protocol TranscriptAttachmentCard: NativeView {
  var file: Attachment? { get }
  func show(_ file: Attachment, metrics: TranscriptFileCardMetrics, style: TranscriptNativeTextStyle, environment: TabCtx)
  func cardSize(width: CGFloat, metrics: TranscriptFileCardMetrics) -> CGSize
  func retire()
}
extension TranscriptAttachmentCard {
  fileprivate func showFallbackCard(
    _ slot: inout FileBtn?, file: Attachment, metrics: CardMetrics, style: TextStyle, ctx: TabCtx, reason: String
  ) {
    let btn = mount(&slot) { FileBtn(frame: bounds) }
    btn.show(file, metrics: metrics, style: style, environment: ctx)
    btn.showFailure(reason)
  }
  fileprivate func clearFallbackCard(_ slot: inout FileBtn?) {
    slot?.retire()
    detachView(&slot)
  }
}
final class TranscriptFileCards: TranscriptFlippedView {
  private weak var style: TextStyle?
  private var (cards, files) = ([] as [any TranscriptAttachmentCard], [] as [Attachment])
  private var (rowID, shownWidth, styleSerial) = (nil as String?, CGFloat(-1), -1)
  private(set) var accessory: TranscriptTableAccessory?
  private(set) var idealSize = CGSize.zero
  var (onToggle, sizeChanged) = (nil as (@MainActor () -> Void)?, nil as (() -> Void)?)
  #if os(iOS)
    private var (layout, measuredWidth) = (nil as StripLayout?, nil as CGFloat?)
  #endif
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(isElement: false)
    #if os(iOS)
      configureSemanticGroup()
    #endif
  }
  convenience init(style: TranscriptNativeTextStyle) {
    self.init(frame: .zero)
    self.style = style
  }
  required init?(coder: NSCoder) { nil }
  func retire() { for card in cards { card.retire() } }
  func showAttachments(_ files: [Attachment], rowID: String, width: CGFloat, style: TranscriptNativeTextStyle) -> CGSize {
    #if os(macOS)
      show(.attachments(files), rowID: rowID, width: width)
      return idealSize
    #else
      show(files, width: width, style: style)
    #endif
  }
  private func syncCards(_ files: [Attachment], style: TextStyle, values: TabCtx, sameRow: Bool) {
    let metrics = CardMetrics(values)
    var remaining = Dictionary(grouping: cards.reversed()) { $0.file?.id }
    cards = files.map { file in
      let showsImg = values.attachmentPreviews != nil && file.previewableImage != nil
      let kept = sameRow ? remaining[file.id]?.popLast() : nil
      let view: any TranscriptAttachmentCard
      if let kept, (kept is TranscriptAttachmentImageCard) == showsImg {
        view = kept
      } else {
        kept?.retire()
        kept?.removeFromSuperview()
        if showsImg {
          let img = TranscriptAttachmentImageCard()
          img.sizeChanged = { [weak self] in self?.cardDidResize() }
          view = img
        } else { view = FileBtn(frame: .zero) }
        addSubview(view)
      }
      view.show(file, metrics: metrics, style: style, environment: values)
      return view
    }
    for retired in remaining.values.joined() {
      retired.retire()
      retired.removeFromSuperview()
    }
    setAccessibleElements(cards.map { $0 as NativeView })
  }
  private func cardDidResize() {
    #if os(macOS)
      placeCards(notify: true)
    #else
      measuredWidth = nil
      sizeChanged?()
    #endif
  }
  #if os(macOS)
    static func measure(_ files: [Attachment], width: CGFloat, previews: AttachmentPreviews? = nil) -> CGSize {
      var cursor = FlowLayout.Cursor(width: width, spacing: Gap.small)
      for file in files {
        let size =
          if let previews, let ref = file.previewableImage {
            MacChatImageView.size(previews.geometry.cached(ref), width: width)
          } else { FileBtn.size(file, width: width) }
        _ = cursor.place(size)
      }
      return cursor.size
    }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard case .attachments(let files) = accessory, let style, let ctx = style.environment.values,
        self.rowID != rowID || self.accessory != accessory || shownWidth != width || styleSerial != style.serial
      else { return }
      if self.rowID != rowID || self.accessory != accessory || styleSerial != style.serial {
        syncCards(files, style: style, values: ctx, sameRow: self.rowID == rowID)
      }
      (self.files, self.rowID, self.accessory, shownWidth, styleSerial) = (files, rowID, accessory, width, style.serial)
      placeCards(notify: false)
    }
    private func placeCards(notify: Bool) {
      let metrics = CardMetrics(style?.environment.values ?? TabCtx())
      var cursor = FlowLayout.Cursor(width: shownWidth, spacing: Gap.small)
      for card in cards {
        let size = card.cardSize(width: shownWidth, metrics: metrics)
        card.place(in: CGRect(origin: cursor.place(size), size: size))
      }
      if idealSize != cursor.size {
        idealSize = cursor.size
        if notify { sizeChanged?() }
      }
    }
  #else
    func show(_ files: [Attachment], width: CGFloat, style: TranscriptCollectionTextStyle) -> CGSize {
      if measuredWidth == width, self.files == files, styleSerial == style.serial, let layout { return layout.size }
      guard let ctx = style.environment.values else { return .zero }
      let layout = StripLayout(files: files, width: width, metrics: .init(ctx), images: style.images)
      show(files, layout: layout, style: style)
      measuredWidth = width
      return layout.size
    }
    func show(_ files: [Attachment], layout: TranscriptCollectionStripLayout, style: TranscriptCollectionTextStyle) {
      guard self.files != files || self.layout != layout || styleSerial != style.serial,
        let ctx = style.environment.values
      else { return }
      (self.style, measuredWidth, self.files, self.layout, styleSerial) = (style, nil, files, layout, style.serial)
      syncCards(files, style: style, values: ctx, sameRow: true)
      let rtl = style.layoutDirection == .rightToLeft
      for (card, rect) in zip(cards, layout.frames) {
        var box = rect
        if rtl { box.origin.x = layout.size.width - box.maxX }
        card.place(in: box)
      }
    }
    func menu(at location: CGPoint) -> UIMenu? {
      cards.first(where: { $0.frame.contains(location) })?.file?.copyableReference.map { ref in
        NativeMenu.makeUIMenu([NativeMenuItem(title: sloc("Copy Reference"), symbol: "doc.on.doc") { Pasteboard.copy(ref) }])
      }
    }
  #endif
}
#if os(macOS)
  extension TranscriptFileCards: TranscriptTableAccessorySurface {}
#endif
final class TranscriptAttachmentFileButton: ContentButton, TranscriptAttachmentCard {
  private(set) var file: Attachment?
  private weak var style: TextStyle?
  private let (icon, name, detail) = (
    NativeIcon(), NativeLabel("", lines: 1), NativeLabel("", secondary: true, lines: 1))
  private var (mirrored, nameH, detailH, iconSize) = (false, CGFloat(0), CGFloat(0), CGSize.zero)
  #if os(macOS)
    private static var cachedSizes = BoundedCache<Attachment, CGSize>(limit: 256)
    override var isFlipped: Bool { true }
    static func size(_ file: Attachment, width: CGFloat) -> CGSize {
      let nat = cachedSizes.value(for: file) { CardMetrics(TabCtx()).size(of: file, width: .greatestFiniteMagnitude) }
      return cgSize(min(max(0, width), nat.width), nat.height)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func highlight(_ flag: Bool) {
      super.highlight(flag)
      setOpacity(isEnabled ? (flag ? 0.8 : 1) : 0.5)
    }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium).fill()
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
    addDecorative([icon, name, detail])
    #if os(macOS)
      (isBordered, title, focusRingType) = (false, "", .exterior)
      cell?.setAccessibilityElement(false)
      attachContextMenu { [weak self] in
        self?.file?.copyableReference.map { ref in
          [NativeMenuItem(title: "Copy Reference", symbol: "doc.on.doc") { Pasteboard.copy(ref) }]
        } ?? []
      }
    #else
      clipsToBounds = true
    #endif
    setPrimaryAction(target: self, action: #selector(open))
  }
  required init?(coder: NSCoder) { nil }
  func show(_ attachment: Attachment, metrics: TranscriptFileCardMetrics, style: TranscriptNativeTextStyle, environment: TabCtx) {
    self.style = style
    if file != attachment {
      #if os(macOS)
        cancelButtonTracking()
      #else
        let copyTitle = environment.localized("Copy Reference")
        setCustomAccessibilityActions(attachment.copyableReference.map { [copyAccessibilityAction(copyTitle, $0)] } ?? [])
      #endif
      (file, name.value, detail.value) = (attachment, attachment.title, attachment.cardSubtitle)
      configureAccessibility(id: "attachment-\(attachment.id)", label: attachment.cardLabel)
      setToolTip(attachment.reference ?? attachment.title)
    }
    (nameH, detailH, name.font, detail.font) = (metrics.nameHeight, metrics.detailHeight, metrics.name, metrics.detail)
    let secondary = style.palette?.secondary ?? .secondaryLabel
    icon.show(symbol: attachment.cardSymbol, pointSize: metrics.symbolSize, tintColor: secondary)
    (iconSize, mirrored) = (metrics.iconSize(for: attachment), style.layoutDirection == .rightToLeft)
    name.alignRTL(mirrored)
    detail.alignRTL(mirrored)
    (name.textColor, detail.textColor) = (style.palette?.text ?? .primaryLabel, secondary)
    applyCardSurface(in: environment)
    isEnabled = environment.isEnabled && style.canOpenAttachments && attachment.copyableReference != nil
    setAccessibilityHelpOptional(isEnabled ? environment.localized("Opens a preview") : nil)
    setOpacity(isEnabled ? 1 : 0.5)
    requestLayout()
  }
  func cardSize(width: CGFloat, metrics: TranscriptFileCardMetrics) -> CGSize {
    #if os(macOS)
      file.map { Self.size($0, width: width) } ?? .zero
    #else
      file.map { metrics.size(of: $0, width: width) } ?? .zero
    #endif
  }
  func showFailure(_ reason: String) {
    setToolTip(reason)
    setAccessibilityHelpOptional([reason, isEnabled ? sloc("Opens a preview") : ""].filter { !$0.isEmpty }.joined(separator: ". "))
  }
  func retire() {
    (file, style, isEnabled) = (nil, nil, false)
    #if os(iOS)
      accessibilityCustomActions = nil
    #endif
  }
  @objc private func open() {
    guard isEnabled, let file, file.copyableReference != nil else { return }
    style?.environment.values?.conversationActions.openAttachment?(file)
  }
  private func layoutContent() {
    let (pad, bnd) = (Gap.medium, bounds)
    let iconW = min(iconSize.width, max(0, bnd.width - 2 * pad))
    icon.placeRTL(pad, (bnd.height - iconSize.height) / 2, iconW, iconSize.height, in: bnd.width, mirrored)
    let lead = pad + iconW + Gap.small
    let (labelX, span) = (mirrored ? pad : lead, max(0, bnd.width - lead - pad))
    detail.frame = cgRect(labelX, name.stackFrame(labelX, Gap.small, span, nameH), span, detailH)
  }
}
final class TranscriptAttachmentImageCard: NativeLayoutView, TranscriptAttachmentCard {
  private(set) var file: Attachment?
  var sizeChanged: (() -> Void)?
  private weak var style: TextStyle?
  private weak var reader: AttachmentPreviews?
  private let loader = TranscriptPhotoLoader()
  private var fallback: FileBtn?
  #if os(macOS)
    private let preview = MacChatImageView(frame: .zero)
    private var lastMetrics = CardMetrics(TabCtx())
  #else
    private var preview: MobileMarkdownImagePreview.Row?
  #endif
  init() {
    super.init(frame: .zero)
    #if os(macOS)
      addSubviews([loader.progress, preview])
    #endif
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        render()
      } else {
        #if os(macOS)
          preview.closePreview()
        #else
          preview?.closePreview()
        #endif
        loader.cancel()
      }
    }
  }
  func show(_ next: Attachment, metrics: TranscriptFileCardMetrics, style: TranscriptNativeTextStyle, environment: TabCtx) {
    #if os(macOS)
      lastMetrics = metrics
      if reader !== environment.attachmentPreviews || file?.reference != next.reference {
        resetPreview()
      } else if file?.title != next.title {
        loader.updateDocument(suggestedName: next.title)
      }
    #else
      if file != next || reader !== environment.attachmentPreviews { resetPreview() }
    #endif
    (self.style, reader, file) = (style, environment.attachmentPreviews, next)
    render()
  }
  func cardSize(width: CGFloat, metrics: TranscriptFileCardMetrics) -> CGSize {
    #if os(macOS)
      if let fallback { return fallback.cardSize(width: width, metrics: metrics) }
      return MacChatImageView.size(
        loader.photo.map(MacChatImageView.Geometry.init) ?? file?.reference.flatMap { reader?.geometry.cached($0) },
        width: width)
    #else
      .zero
    #endif
  }
  override func arrange(in rect: CGRect) {
    #if os(macOS)
      preview.frame = rect
      fallback?.frame = rect
      loader.center(in: rect)
    #else
      preview?.frame = rect
      fallback?.frame = rect
    #endif
  }
  #if os(macOS)
    override func draw(_ dirtyRect: NSRect) {
      if !loader.progress.isHidden {
        bounds.fillRounded(radius: Theme.Radius.small, color: style?.palette?.hover ?? .controlBackgroundColor)
      }
    }
  #endif
  private func render() {
    guard let style, let file else { return }
    #if os(macOS)
      loader.progress.isHidden = !loader.isLoading
      if !loader.isLoading { loader.stopSpinner() }
      loader.progress.configureAccessibility(label: "Loading image \(file.title)")
      preview.rightToLeft = style.layoutDirection == .rightToLeft
      preview.isHidden = loader.photo == nil
      preview.show(loader.photo, title: file.title, enabled: style.controlsEnabled)
      if let reason = loader.reason, let ctx = style.environment.values {
        showFallbackCard(&fallback, file: file, metrics: lastMetrics, style: style, ctx: ctx, reason: reason)
      }
      setAccessibleElements(([loader.progress, preview, fallback] as [NativeView?]).compactMap(\.self).filter { !$0.isHidden })
      setNeedsRedraw()
      requestLayout()
      guard isAttachedToWindow, let reader, let ref = file.previewableImage, loader.needsRead else { return }
      loader.start(
        delay: .milliseconds(120), suggestedName: file.title, read: { try await reader.data(for: ref) },
        current: { [weak self] in self?.file?.reference == ref && self?.reader === reader },
        changed: { [weak self] in
          guard let self else { return }
          if let loaded = loader.photo { reader.geometry.store(.init(loaded), for: ref) }
          render()
          sizeChanged?()
        })
    #else
      guard isAttachedToWindow, let reader, let ref = file.previewableImage,
        let ctx = style.environment.unobservedValues, ctx.attachmentPreviews === reader
      else { return }
      if let reason = loader.reason {
        preview?.closePreview()
        detachView(&preview)
        showFallbackCard(&fallback, file: file, metrics: .init(ctx), style: style, ctx: ctx, reason: reason)
        return
      }
      let view = mount(&preview) { MobileMarkdownImagePreview.Row(frame: bounds) }
      loader.display(in: view, title: file.title, values: ctx)
      loader.start(
        suggestedName: file.title, scale: ctx.displayScale, read: { try await reader.data(for: ref) },
        current: { [weak self] in
          self?.file == file && self?.style?.environment.unobservedValues?.attachmentPreviews === reader
        },
        changed: { [weak self] in
          guard let self, let style = self.style else { return }
          let hadGeom = preview?.geometry != nil
          render()
          guard !hadGeom || loader.reason != nil else { return }
          style.images.recordAttachment(preview?.geometry, for: ref)
          sizeChanged?()
        })
    #endif
  }
  private func resetPreview() {
    loader.reset()
    #if os(macOS)
      preview.show(nil, title: "", enabled: false)
    #else
      preview?.show(nil, image: nil, title: "", enabled: false)
    #endif
    clearFallbackCard(&fallback)
  }
  func retire() {
    resetPreview()
    (sizeChanged, file, reader, style) = (nil, nil, nil, nil)
  }
}
#if os(iOS)
  extension TranscriptCollectionStripLayout {
    func below(_ col: CGRect, mirrored: Bool) -> CGRect {
      CGRect(origin: cgPoint(mirrored ? col.maxX - size.width : col.minX, col.maxY + Gap.small), size: size)
    }
    init(files: [Attachment], width: CGFloat, metrics: TranscriptFileCardMetrics, images: TranscriptImageSizes) {
      var cursor = FlowLayout.Cursor(width: width, spacing: Gap.small)
      frames = files.map { file in
        let size = images.size(of: file, width: width) ?? metrics.size(of: file, width: width)
        return CGRect(origin: cursor.place(size), size: size)
      }
      size = cursor.size
    }
  }
  extension TranscriptImageSizes {
    func size(of file: Attachment, width: CGFloat) -> CGSize? {
      guard previews != nil, let ref = file.previewableImage else { return nil }
      let prop = ControlSizeLimit(width: width, height: nil)
      return switch attachments.cached(ref) {
      case .loaded(let geom): Geometry.size(geom, in: prop)
      case .unavailable: nil
      case nil: Geometry.size(nil, in: prop)
      }
    }
  }
  extension TranscriptCollectionTextStyle {
    func stripLayout(for message: TranscriptTableTextMessage, width: CGFloat) -> TranscriptCollectionStripLayout? {
      message.messageAccessory.flatMap { stripLayout($0, available: textWidth(of: message, width: width)) }
    }
    func stripLayout(_ accessory: TranscriptTableAccessory, available: CGFloat) -> TranscriptCollectionStripLayout? {
      switch accessory {
      case .mentions(let paths): StripLayout(paths, width: available, font: captionFont, scale: scale)
      case .attachments(let files): environment.values.map { StripLayout(files: files, width: available, metrics: .init($0), images: images) }
      default: nil
      }
    }
  }
  extension TranscriptCollectionTextView {
    func placeMessageStrip(_ message: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames) {
      guard case .attachments(let files) = message.messageAccessory, let rect = frames.strip, let layout = frames.stripLayout else {
        clearFileCards()
        placeMentions(message, frames: frames)
        return
      }
      clearMentions()
      placeFileCards(files, in: self, frame: rect, layout: layout)
    }
    func placeProseFiles(_ message: TranscriptTableTextMessage, in parent: UIView, column: CGRect) -> CGRect {
      guard let acc = message.messageAccessory, case .attachments(let files) = acc,
        let layout = style.stripLayout(acc, available: column.width)
      else {
        clearFileCards()
        return column
      }
      let rect = layout.below(column, mirrored: style.layoutDirection == .rightToLeft)
      placeFileCards(files, in: parent, frame: rect, layout: layout)
      return column.union(rect)
    }
    private func placeFileCards(_ files: [Attachment], in parent: UIView, frame: CGRect, layout: TranscriptCollectionStripLayout) {
      let view = fileCards ?? TranscriptFileCards(frame: frame)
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
      fileCards?.retire()
      detach(&fileCards)
    }
  }
#endif
