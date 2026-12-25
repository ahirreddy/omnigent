import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias AttachmentImageCard = TranscriptAttachmentImage
#else
  import UIKit
  private typealias AttachmentImageCard = TranscriptCollectionAttachmentImage
#endif

private typealias TextStyle = TranscriptNativeTextStyle
private typealias CardMetrics = TranscriptFileCardMetrics
private typealias StripLayout = TranscriptCollectionStripLayout
private typealias FileBtn = TranscriptAttachmentFileButton

struct TranscriptFileCardMetrics {
  let (name, detail): (NativeFont, NativeFont)
  let (symbolSize, scale): (CGFloat, CGFloat)
  init(_ ctx: NativeViewContext) {
    (scale, name, detail, symbolSize) = (
      max(1, ctx.displayScale), ctx.font(.callout), ctx.font(.caption2), ctx.font(.body).pointSize
    )
  }
  var nameHeight: CGFloat { ceil(name.lineHeight * scale) / scale }
  var detailHeight: CGFloat { ceil(detail.lineHeight * scale) / scale }
  func iconSize(for file: Attachment) -> CGSize {
    NativeImage.symbol(file.cardSymbol, pointSize: symbolSize)?.size ?? .zero
  }
  func size(of file: Attachment, width: CGFloat) -> CGSize {
    let titleW = styledText(file.title, font: name).size().width
    let subW = styledText(file.cardSubtitle, font: detail).size().width
    let innerW = ceil(max(titleW, subW)) + iconSize(for: file).width + Theme.Spacing.small
    return CGSize(
      width: min(max(0, width), innerW + 2 * Theme.Spacing.medium),
      height: nameHeight + detailHeight + 2 * Theme.Spacing.small)
  }
}
@MainActor protocol TranscriptAttachmentCard: NativeView {
  var file: Attachment? { get }
  func show(
    _ file: Attachment, metrics: TranscriptFileCardMetrics, style: TranscriptNativeTextStyle,
    environment: NativeViewContext)
  func cardSize(width: CGFloat, metrics: TranscriptFileCardMetrics) -> CGSize
  func retire()
}
extension TranscriptAttachmentCard {
  fileprivate func showFallbackCard(
    _ slot: inout FileBtn?, file: Attachment, metrics: CardMetrics, style: TextStyle,
    ctx: NativeViewContext, reason: String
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
  func showAttachments(
    _ files: [Attachment], rowID: String, width: CGFloat, style: TranscriptNativeTextStyle)
    -> CGSize
  {
    #if os(macOS)
      show(.attachments(files), rowID: rowID, width: width)
      return idealSize
    #else
      show(files, width: width, style: style)
    #endif
  }
  private func syncCards(
    _ files: [Attachment], style: TextStyle, values: NativeViewContext, sameRow: Bool
  ) {
    let metrics = CardMetrics(values)
    var remaining = Dictionary(grouping: cards.reversed()) { $0.file?.id }
    cards = files.map { file in
      let showsImg = values.attachmentPreviews != nil && file.previewableImage != nil
      let kept = sameRow ? remaining[file.id]?.popLast() : nil
      let view: any TranscriptAttachmentCard
      if let kept, (kept is AttachmentImageCard) == showsImg {
        view = kept
      } else {
        kept?.retire()
        kept?.removeFromSuperview()
        if showsImg {
          let img = AttachmentImageCard()
          img.sizeChanged = { [weak self] in self?.cardDidResize() }
          view = img
        } else {
          view = FileBtn(frame: .zero)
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
    static func measure(_ files: [Attachment], width: CGFloat, previews: AttachmentPreviews? = nil)
      -> CGSize
    {
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.small)
      for file in files {
        let size =
          if let previews, let ref = file.previewableImage {
            TranscriptAttachmentImage.size(previews.geometry.cached(ref), width: width)
          } else { FileBtn.size(file, width: width) }
        _ = cursor.place(size)
      }
      return cursor.size
    }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard case .attachments(let files) = accessory, let style, let ctx = style.environment.values,
        self.rowID != rowID || self.accessory != accessory || shownWidth != width
          || styleSerial != style.serial
      else { return }
      if self.rowID != rowID || self.accessory != accessory || styleSerial != style.serial {
        syncCards(files, style: style, values: ctx, sameRow: self.rowID == rowID)
      }
      (self.files, self.rowID, self.accessory, shownWidth, styleSerial) = (
        files, rowID, accessory, width, style.serial
      )
      placeCards(notify: false)
    }
    private func placeCards(notify: Bool) {
      let metrics = CardMetrics(style?.environment.values ?? NativeViewContext())
      var cursor = FlowLayout.Cursor(width: shownWidth, spacing: Theme.Spacing.small)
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
    func show(_ files: [Attachment], width: CGFloat, style: TranscriptCollectionTextStyle) -> CGSize
    {
      if measuredWidth == width, self.files == files, styleSerial == style.serial, let layout {
        return layout.size
      }
      guard let ctx = style.environment.values else { return .zero }
      let layout = StripLayout(
        files: files, width: width, metrics: .init(ctx), images: style.images)
      show(files, layout: layout, style: style)
      measuredWidth = width
      return layout.size
    }
    func show(
      _ files: [Attachment], layout: TranscriptCollectionStripLayout,
      style: TranscriptCollectionTextStyle
    ) {
      guard self.files != files || self.layout != layout || styleSerial != style.serial,
        let ctx = style.environment.values
      else { return }
      (self.style, measuredWidth, self.files, self.layout, styleSerial) = (
        style, nil, files, layout, style.serial
      )
      syncCards(files, style: style, values: ctx, sameRow: true)
      let rtl = style.layoutDirection == .rightToLeft
      for (card, rect) in zip(cards, layout.frames) {
        var box = rect
        if rtl { box.origin.x = layout.size.width - box.maxX }
        card.place(in: box)
      }
    }
    func menu(at location: CGPoint) -> UIMenu? {
      guard let ref = cards.first(where: { $0.frame.contains(location) })?.file?.copyableReference
      else { return nil }
      let title = String(localized: "Copy Reference")
      return NativeMenu.makeUIMenu([
        NativeMenuItem(title: title, symbol: "doc.on.doc") { Pasteboard.copy(ref) }
      ])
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
    NativeIcon(), NativeLabel("", lines: 1), NativeLabel("", secondary: true, lines: 1)
  )
  private var (mirrored, nameH, detailH, iconSize) = (false, CGFloat(0), CGFloat(0), CGSize.zero)
  #if os(macOS)
    private static var cachedSizes = BoundedCache<Attachment, CGSize>(limit: 256)
    override var isFlipped: Bool { true }
    static func size(_ file: Attachment, width: CGFloat) -> CGSize {
      let nat = cachedSizes.value(for: file) {
        CardMetrics(NativeViewContext()).size(of: file, width: .greatestFiniteMagnitude)
      }
      return CGSize(width: min(max(0, width), nat.width), height: nat.height)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func highlight(_ flag: Bool) {
      super.highlight(flag)
      setOpacity(isEnabled ? (flag ? 0.8 : 1) : 0.5)
    }
    override func drawFocusRingMask() {
      let rad = Theme.Radius.medium
      NSBezierPath(roundedRect: bounds, xRadius: rad, yRadius: rad).fill()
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
  func show(
    _ attachment: Attachment, metrics: TranscriptFileCardMetrics, style: TranscriptNativeTextStyle,
    environment: NativeViewContext
  ) {
    self.style = style
    if file != attachment {
      #if os(macOS)
        cancelButtonTracking()
      #else
        let copyTitle = environment.localized("Copy Reference")
        let actions = attachment.copyableReference.map { [copyAccessibilityAction(copyTitle, $0)] }
        setCustomAccessibilityActions(actions ?? [])
      #endif
      (file, name.value, detail.value) = (attachment, attachment.title, attachment.cardSubtitle)
      configureAccessibility(id: "attachment-\(attachment.id)", label: attachment.cardLabel)
      setToolTip(attachment.reference ?? attachment.title)
    }
    (nameH, detailH, name.font, detail.font) = (
      metrics.nameHeight, metrics.detailHeight, metrics.name, metrics.detail
    )
    let secondary = style.palette?.secondary ?? .secondaryLabel
    icon.show(symbol: attachment.cardSymbol, pointSize: metrics.symbolSize, tintColor: secondary)
    (iconSize, mirrored) = (
      metrics.iconSize(for: attachment), style.layoutDirection == .rightToLeft
    )
    let align: NSTextAlignment = mirrored ? .right : .left
    name.align(align)
    detail.align(align)
    (name.textColor, detail.textColor) = (style.palette?.text ?? .primaryLabel, secondary)
    applyCardSurface(in: environment)
    isEnabled =
      environment.isEnabled && style.canOpenAttachments && attachment.copyableReference != nil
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
    let help = [reason, isEnabled ? String(localized: "Opens a preview") : ""]
      .filter { !$0.isEmpty }.joined(separator: ". ")
    setAccessibilityHelpOptional(help)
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
    let (pad, bnd) = (Theme.Spacing.medium, bounds)
    let iconW = min(iconSize.width, max(0, bnd.width - 2 * pad))
    icon.placeRTL(
      pad, (bnd.height - iconSize.height) / 2, iconW, iconSize.height, in: bnd.width, mirrored)
    let lead = pad + iconW + Theme.Spacing.small
    let (labelX, span) = (mirrored ? pad : lead, max(0, bnd.width - lead - pad))
    let detailY = name.stackFrame(labelX, Theme.Spacing.small, span, nameH)
    detail.frame = CGRect(x: labelX, y: detailY, width: span, height: detailH)
  }
}
#if os(macOS)
  final class TranscriptAttachmentImage: MacChatImageView, TranscriptAttachmentCard {
    private(set) var file: Attachment?
    var sizeChanged: (() -> Void)?
    private weak var style: TranscriptTableTextStyle?
    private weak var reader: AttachmentPreviews?
    private let loader = MacPhotoLoader()
    private var (failure, fallback) = (nil as String?, nil as FileBtn?)
    private var lastMetrics = CardMetrics(NativeViewContext())
    init() {
      super.init(frame: .zero)
      addSubview(loader.progress)
    }
    required init?(coder: NSCoder) { nil }
    func cardSize(width: CGFloat, metrics: TranscriptFileCardMetrics) -> CGSize {
      if let fallback { return fallback.cardSize(width: width, metrics: metrics) }
      let known =
        photo.map(Geometry.init) ?? file?.reference.flatMap { reader?.geometry.cached($0) }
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
      (file, self.reader, self.style) = (next, reader, style)
      updateControls()
      loadIfVisible()
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if isAttachedToWindow { loadIfVisible() } else { loader.cancel() }
    }
    private func loadIfVisible() {
      guard isAttachedToWindow, let reader, let ref = file?.previewableImage, photo == nil,
        failure == nil, !loader.isActive
      else { return }
      loader.start(
        delay: .milliseconds(120), suggestedName: file?.title,
        read: { try await reader.data(for: ref) },
        onFinish: { [weak self] result in
          guard let self, let file else { return }
          switch result {
          case .success(let loaded):
            show(loaded, title: file.title, enabled: style?.controlsEnabled ?? false)
            reader.geometry.store(.init(loaded), for: ref)
          case .failure(let error): failure = error.localizedDescription
          }
          updateControls()
          sizeChanged?()
        })
    }
    private func updateControls() {
      guard let style, let file else { return }
      let loading = photo == nil && failure == nil
      loader.progress.isHidden = !loading
      if !loading { loader.stopSpinner() }
      loader.progress.configureAccessibility(label: "Loading image \(file.title)")
      show(photo, title: file.title, enabled: style.controlsEnabled)
      if let failure, let ctx = style.environment.values {
        showFallbackCard(
          &fallback, file: file, metrics: lastMetrics, style: style, ctx: ctx, reason: failure)
      }
      let elems: [NativeView?] = [loader.progress, preview, save, fallback]
      setAccessibleElements(elems.compactMap { $0 }.filter { !$0.isHidden })
      setNeedsRedraw()
      requestLayout()
    }
    override func draw(_ dirtyRect: NSRect) {
      if !loader.progress.isHidden {
        let color = style?.palette?.hover ?? .controlBackgroundColor
        bounds.fillRounded(radius: Theme.Radius.small, color: color)
      }
    }
    override func layout() {
      super.layout()
      fallback?.frame = bounds
      loader.center(in: bounds)
    }
    private func resetPreview() {
      loader.cancel()
      failure = nil
      show(nil, title: "", enabled: false)
      clearFallbackCard(&fallback)
    }
    func retire() {
      sizeChanged = nil
      resetPreview()
      (reader, file) = (nil, nil)
    }
  }
#else
  extension TranscriptCollectionStripLayout {
    func below(_ col: CGRect, mirrored: Bool) -> CGRect {
      let originX = mirrored ? col.maxX - size.width : col.minX
      return CGRect(origin: CGPoint(x: originX, y: col.maxY + Theme.Spacing.small), size: size)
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
    func stripLayout(for message: TranscriptTableTextMessage, width: CGFloat)
      -> TranscriptCollectionStripLayout?
    {
      message.messageAccessory.flatMap {
        stripLayout($0, available: textWidth(of: message, width: width))
      }
    }
    func stripLayout(_ accessory: TranscriptTableAccessory, available: CGFloat)
      -> TranscriptCollectionStripLayout?
    {
      switch accessory {
      case .mentions(let paths):
        StripLayout(paths, width: available, font: captionFont, scale: scale)
      case .attachments(let files):
        environment.values.map {
          StripLayout(files: files, width: available, metrics: .init($0), images: images)
        }
      default: nil
      }
    }
  }
  extension TranscriptCollectionTextView {
    func placeMessageStrip(
      _ message: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames
    ) {
      guard case .attachments(let files) = message.messageAccessory, let rect = frames.strip,
        let layout = frames.stripLayout
      else {
        clearFileCards()
        placeMentions(message, frames: frames)
        return
      }
      clearMentions()
      placeFileCards(files, in: self, frame: rect, layout: layout)
    }
    func placeProseFiles(_ message: TranscriptTableTextMessage, in parent: UIView, column: CGRect)
      -> CGRect
    {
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
    private func placeFileCards(
      _ files: [Attachment], in parent: UIView, frame: CGRect,
      layout: TranscriptCollectionStripLayout
    ) {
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
  final class TranscriptCollectionAttachmentImage: NativeLayoutView, TranscriptAttachmentCard {
    private(set) var file: Attachment?
    var sizeChanged: (() -> Void)?
    private weak var style: TranscriptCollectionTextStyle?
    private weak var reader: AttachmentPreviews?
    private let photo = TranscriptCollectionPhoto()
    private var (preview, fallback) = (nil as MobileMarkdownImagePreview.Row?, nil as FileBtn?)
    override init(frame: CGRect) {
      super.init(frame: frame)
      attachmentDidChange = { [weak self] attached in
        guard let self else { return }
        if attached {
          display()
        } else {
          preview?.closePreview()
          photo.cancel()
        }
      }
    }
    func show(
      _ next: Attachment, metrics _: TranscriptFileCardMetrics,
      style: TranscriptCollectionTextStyle,
      environment: NativeViewContext
    ) {
      if file != next || reader !== environment.attachmentPreviews { reset() }
      (self.style, reader, file) = (style, environment.attachmentPreviews, next)
      display()
    }
    func cardSize(width _: CGFloat, metrics _: TranscriptFileCardMetrics) -> CGSize { .zero }
    override func arrange(in rect: CGRect) {
      preview?.frame = rect
      fallback?.frame = rect
    }
    private func display() {
      guard isAttachedToWindow, let style, let reader, let file, let ref = file.previewableImage,
        let ctx = style.environment.unobservedValues, ctx.attachmentPreviews === reader
      else { return }
      if let reason = photo.reason {
        preview?.closePreview()
        detachView(&preview)
        showFallbackCard(
          &fallback, file: file, metrics: .init(ctx), style: style, ctx: ctx, reason: reason)
        return
      }
      let view = mount(&preview) { MobileMarkdownImagePreview.Row(frame: bounds) }
      photo.display(in: view, title: file.title, values: ctx)
      photo.start(
        name: file.title, scale: ctx.displayScale, read: { try await reader.data(for: ref) },
        current: { [weak self] in
          self?.file == file
            && self?.style?.environment.unobservedValues?.attachmentPreviews === reader
        }, changed: { [weak self] in self?.changed(ref) })
    }
    private func changed(_ ref: String) {
      guard let style else { return }
      let hadGeom = preview?.geometry != nil
      display()
      guard !hadGeom || photo.reason != nil else { return }
      style.images.recordAttachment(preview?.geometry, for: ref)
      sizeChanged?()
    }
    private func reset() {
      photo.reset()
      preview?.show(nil, image: nil, title: "", enabled: false)
      clearFallbackCard(&fallback)
    }
    func retire() {
      reset()
      (sizeChanged, file, reader, style) = (nil, nil, nil, nil)
    }
  }
#endif
