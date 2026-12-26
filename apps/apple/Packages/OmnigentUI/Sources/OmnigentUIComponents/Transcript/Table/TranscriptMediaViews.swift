import CoreGraphics
import CoreText
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TranscriptChatPhoto = MacChatPhoto
#else
  import UIKit
  typealias TranscriptChatPhoto = MobileChatPhoto
#endif

@MainActor final class TranscriptPhotoLoader {
  private var task: Task<Void, Never>?
  private(set) var photo: TranscriptChatPhoto?
  private(set) var reason: String?
  var isLoading: Bool { photo == nil && reason == nil }
  #if os(macOS)
    let progress = NativeSpinner(size: .small, spinning: false)
    private var pending: Task<Void, Never>?
    var needsRead: Bool { task == nil && reason == nil && photo == nil }
    func stopSpinner() {
      cancelTask(&pending)
      progress.isSpinning = false
    }
    func center(in rect: CGRect) {
      let size = progress.intrinsicContentSize
      progress.frame = cgRect(
        rect.minX + (rect.width - size.width) / 2, rect.minY + (rect.height - size.height) / 2,
        size.width, size.height)
    }
    func updateDocument(suggestedName: String) {
      if var loaded = photo {
        loaded.document = ChatImageExport(data: loaded.original, suggestedName: suggestedName)
        photo = loaded
      }
    }
  #else
    var needsRead: Bool { task == nil && reason == nil && photo?.preview == nil }
    func display(in view: MobileMarkdownImagePreview.Row, title: String, values ctx: TabCtx) {
      (view.semanticContentAttribute, view.overrideUserInterfaceStyle, view.backgroundColor) = (
        ctx.isRightToLeft ? .forceRightToLeft : .forceLeftToRight,
        ctx.colorScheme == .dark ? .dark : .light, photo == nil ? ThemeColor.hover.resolve(in: ctx) : .clear
      )
      view.show(photo, image: photo?.preview, title: title, enabled: ctx.isEnabled)
    }
  #endif
  func cancel() {
    cancelTask(&task)
    #if os(macOS)
      stopSpinner()
    #endif
  }
  func reset() {
    cancel()
    (photo, reason) = (nil, nil)
  }
  func start(
    delay: Duration? = nil, suggestedName: String?, scale: CGFloat = 2,
    read: @escaping @MainActor () async throws -> Data,
    current: @escaping @MainActor () -> Bool = { true },
    changed: @escaping @MainActor () -> Void
  ) {
    guard needsRead else { return }
    #if os(macOS)
      if let delay {
        pending = Task { [weak self] in
          try? await Task.sleep(for: delay)
          if !Task.isCancelled, let self, task != nil { progress.isSpinning = true }
        }
      } else {
        progress.isSpinning = true
      }
      task = Task { [weak self] in
        let res: Result<MacChatPhoto, any Error>
        do {
          let data = try await read()
          try Task.checkCancellation()
          res = .success(MacChatPhoto(data: data, image: try await MacChatPhoto.preview(from: data), suggestedName: suggestedName))
        } catch is CancellationError { return } catch { res = .failure(error) }
        guard !Task.isCancelled, let self else { return }
        task = nil
        stopSpinner()
        guard current() else { return }
        switch res {
        case .success(let loaded): photo = loaded
        case .failure(let err): (reason, photo) = (err.localizedDescription, nil)
        }
        changed()
      }
    #else
      let prev = photo
      task = Task { [weak self] in
        defer { if !Task.isCancelled { self?.task = nil } }
        guard !Task.isCancelled, current() else { return }
        do {
          let loaded: MobileChatPhoto
          if let prev {
            loaded = prev
          } else {
            let bytes = try await read()
            guard !Task.isCancelled, current() else { return }
            loaded = try MobileChatPhoto(data: bytes, suggestedName: suggestedName, scale: scale)
            self?.photo = loaded
            changed()
          }
          try await loaded.preparePreview()
          guard !Task.isCancelled, current() else { return }
        } catch {
          guard !(error is CancellationError), !Task.isCancelled, current(), let self else { return }
          (reason, photo) = (error.localizedDescription, nil)
        }
        changed()
      }
    #endif
  }
}
final class ChatImageCardSlot: NativeLayoutView {
  let loader = TranscriptPhotoLoader()
  var onAttach: (@MainActor () -> Void)?
  var previewSize: ((CGFloat) -> CGSize)?
  var placeholderColor: NativeColor = .clear
  var placeholderMaxSize: CGSize?
  var rightToLeft = false
  #if os(macOS)
    let preview = MacChatImageView(frame: .zero)
  #else
    private(set) var preview: MobileMarkdownImagePreview.Row?
  #endif
  private(set) var failure: NativeView?
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      addSubviews([loader.progress, preview])
    #endif
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        onAttach?()
      } else {
        closePreview()
        loader.cancel()
      }
    }
  }
  func closePreview() {
    #if os(macOS)
      preview.closePreview()
    #else
      preview?.closePreview()
    #endif
  }
  func reset() {
    loader.reset()
    #if os(macOS)
      preview.show(nil, title: "", enabled: false)
    #else
      preview?.show(nil, image: nil, title: "", enabled: false)
    #endif
    clearFailure()
  }
  func clearFailure() {
    (failure as? TranscriptAttachmentFileButton)?.retire()
    detachView(&failure)
  }
  func setFailure(_ make: () -> NativeView) {
    clearFailure()
    _ = ensure(&failure, make)
  }
  func syncPreview(
    title: String, enabled: Bool, rtl: Bool, placeholder: NativeColor? = nil, ctx: TabCtx? = nil,
    hidesEmptyPreview: Bool = false
  ) {
    (rightToLeft, placeholderColor) = (rtl, placeholder ?? placeholderColor)
    #if os(macOS)
      loader.progress.isHidden = !loader.isLoading
      if !loader.isLoading { loader.stopSpinner() }
      loader.progress.configureAccessibility(label: "Loading image \(title)")
      preview.rightToLeft = rtl
      preview.isHidden = hidesEmptyPreview && loader.photo == nil
      preview.show(loader.photo, title: title, enabled: enabled)
      setNeedsRedraw()
      requestLayout()
    #else
      guard isAttachedToWindow, let ctx else { return }
      if loader.reason != nil {
        closePreview()
        detachView(&preview)
        return
      }
      let view = ensure(&preview) { MobileMarkdownImagePreview.Row(frame: bounds) }
      loader.display(in: view, title: title, values: ctx)
    #endif
  }
  #if os(macOS)
    private func placeholderRect(in rect: CGRect) -> CGRect {
      guard let cap = placeholderMaxSize else { return rect }
      return .rtl(leading: 0, top: 0, width: min(cap.width, rect.width), height: min(cap.height, rect.height), in: rect.width, rtl: rightToLeft)
    }
    override func draw(_ dirtyRect: NSRect) {
      guard loader.isLoading else { return }
      placeholderRect(in: bounds).fillRounded(radius: Theme.Radius.small, color: placeholderColor)
    }
    override func arrange(in rect: CGRect) {
      let fit = previewSize?(rect.width) ?? rect.size
      preview.placeRTL(0, 0, fit.width, fit.height, in: rect.width, rightToLeft)
      if let failure {
        if previewSize != nil {
          let failSz = failure.contentSizeThatFits(width: rect.width)
          failure.placeRTL(0, 0, min(rect.width, ceil(failSz.width)), ceil(failSz.height), in: rect.width, rightToLeft)
        } else {
          failure.frame = rect
        }
      }
      loader.center(in: placeholderRect(in: rect))
    }
  #else
    override func arrange(in rect: CGRect) {
      preview?.frame = rect
      failure?.frame = rect
    }
  #endif
}
@MainActor final class TranscriptImageSizes {
  struct Key: Hashable {
    var row: String
    var version: Int
    var piece = 0
  }
  private var scopeTracker = TranscriptImageScope()
  var generation: Int { scopeTracker.generation }
  #if os(macOS)
    enum Outcome { case loaded(MacChatImageView.Geometry), failed(String) }
    private final class Entry { var outcome: Outcome? }
    private var outcomes = BoundedCache<Key, Entry>(limit: 64)
    func refreshScope(_ ctx: TabCtx) -> Bool {
      guard scopeTracker.refresh(ctx) else { return false }
      outcomes = BoundedCache(limit: 64)
      return true
    }
    func store(_ outcome: Outcome, for key: Key) { outcomes.value(for: key) { Entry() }.outcome = outcome }
    func geometry(for key: Key) -> MacChatImageView.Geometry? {
      if case .loaded(let geom) = outcomes.cached(key)?.outcome { geom } else { nil }
    }
    func height(for block: MarkdownBlock, key: Key, width: CGFloat, environment: TrEnv) -> CGFloat? {
      guard let img = TranscriptMarkdownImage(block) else { return nil }
      if case .failed(let reason) = outcomes.cached(key)?.outcome {
        return ceil(MarkdownImageView(source: img.source, alt: img.alt, failure: reason).makeView(in: environment.values ?? TabCtx()).contentSizeThatFits(width: width).height)
      }
      return MacChatImageView.size(geometry(for: key), width: width).height
    }
  #else
    typealias Geometry = MobileMarkdownImagePreview.Geometry
    enum AttachmentSize { case loaded(Geometry), unavailable }
    private var (typeSize, enabled) = (nil as InterfaceTextSize?, true)
    private(set) var previews: AttachmentPreviews?
    var attachments = BoundedCache<String, AttachmentSize>(limit: 256)
    var sizes = BoundedCache<Key, Geometry>(limit: 64)
    func recordAttachment(_ geom: Geometry?, for ref: String) {
      if let prev = attachments.cached(ref) {
        switch (prev, geom) {
        case (.loaded, .some), (.unavailable, .none): return
        default: attachments.removeAll { key, _ in key == ref }
        }
      }
      attachments.store(geom.map(AttachmentSize.loaded) ?? .unavailable, for: ref)
    }
    func refresh(_ ctx: TabCtx) -> Bool {
      let (readerChg, geomChg, uploadsChg) = (scopeTracker.refresh(ctx), typeSize != ctx.dynamicTypeSize, previews !== ctx.attachmentPreviews)
      guard readerChg || geomChg || uploadsChg || enabled != ctx.isEnabled else { return false }
      (typeSize, enabled, previews) = (ctx.dynamicTypeSize, ctx.isEnabled, ctx.attachmentPreviews)
      if uploadsChg { attachments = BoundedCache(limit: attachments.capacity) }
      if readerChg || geomChg { sizes = BoundedCache(limit: sizes.capacity) }
      return true
    }
  #endif
}

struct TranscriptMarkdownImage: Equatable {
  let source, alt: String
  init(source: String, alt: String) { (self.source, self.alt) = (source, alt) }
  init?(_ block: MarkdownBlock) {
    guard case .image(let source, let alt) = block, PullRequestMarkdownAttachment(source) == nil else { return nil }
    (self.source, self.alt) = (source, alt)
  }
}
@MainActor struct TranscriptImageScope {
  private var (reader, viewer) = (nil as WorkspaceFileLinks?, nil as WorkspaceFileLinks?)
  private var scope: WorkspaceFileLinks.Scope?
  private(set) var generation = 0
  mutating func refresh(_ ctx: TabCtx) -> Bool {
    let (next, nextScope) = (ctx.workspaceImageLinks, ctx.workspaceImageLinks?.scope)
    guard reader !== next || viewer !== ctx.workspaceFileLinks || scope != nextScope else { return false }
    (reader, viewer, scope, generation) = (next, ctx.workspaceFileLinks, nextScope, generation + 1)
    return true
  }
}
struct TranscriptCollectionStripLayout: Equatable {
  let size: CGSize
  let frames: [CGRect]
  init?(_ paths: [UserPrompt.Mention], width: CGFloat, font: NativeFont, scale: CGFloat) {
    guard !paths.isEmpty else { return nil }
    let pixelScale = max(1, scale)
    var cursor = FlowLayout.Cursor(width: width, spacing: Gap.extraSmall)
    frames = paths.map { path in
      let attrs: AttrMap = [.font: font]
      let (lbl, glyph) = (AttrStr(string: path.path, attributes: attrs).size(), Self.symbolSize(path, font: font))
      let pad = glyph.width + 3 * Gap.small
      let avail = max(0, width - pad)
      let lblW = lbl.width <= avail ? lbl.width : Self.truncatedWidth(path.path, attrs: attrs, maxW: avail)
      let cap = cgSize(
        min(max(0, width), ceil((pad + lblW) * pixelScale) / pixelScale),
        ceil(max(font.lineHeight, glyph.height) * pixelScale) / pixelScale + 2 * Gap.tiny)
      return CGRect(origin: cursor.place(cap), size: cap)
    }
    size = cgSize(cursor.size.width, ceil(cursor.size.height))
  }
  private static func truncatedWidth(_ text: String, attrs: AttrMap, maxW: CGFloat) -> CGFloat {
    guard maxW > 0 else { return 0 }
    let line = CTLineCreateWithAttributedString(AttrStr(string: text, attributes: attrs))
    let dots = CTLineCreateWithAttributedString(AttrStr(string: "…", attributes: attrs))
    return CTLineCreateTruncatedLine(line, maxW, .middle, dots).map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) } ?? maxW
  }
  static func symbolSize(_ path: UserPrompt.Mention, font: NativeFont) -> CGSize {
    NativeImage.symbol(path.symbol, pointSize: font.pointSize)?.size ?? .zero
  }
}
final class TranscriptMentionChips: TranscriptFlippedView {
  private weak var style: TranscriptNativeTextStyle?
  private var chips: [Chip] = []
  private var (shownWidth, styleSerial) = (nil as CGFloat?, -1)
  private(set) var accessory: TranscriptTableAccessory?
  private(set) var idealSize = CGSize.zero
  var (onToggle, sizeChanged) = (nil as (@MainActor () -> Void)?, nil as (() -> Void)?)
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(role: .staticText, isElement: true)
  }
  convenience init(style: TranscriptNativeTextStyle) {
    self.init(frame: .zero)
    self.style = style
  }
  required init?(coder: NSCoder) { nil }
  func show(
    _ paths: [UserPrompt.Mention], layout: TranscriptCollectionStripLayout, font: NativeFont, locale: Locale,
    mirrored: Bool, foreground: NativeColor = .primaryLabel, background: NativeColor = .transcriptQuaternaryLabel
  ) {
    a11y(label: locale.locRes(UserPrompt.attachedPathLabel(paths)))
    while chips.count > paths.count { chips.removeLast().removeFromSuperview() }
    for (idx, path) in paths.enumerated() {
      if idx == chips.count {
        let chip = Chip(frame: .zero)
        chips.append(chip)
        addSubview(chip)
      }
      var rect = layout.frames[idx]
      if mirrored { rect.origin.x = layout.size.width - rect.maxX }
      chips[idx].place(in: rect)
      chips[idx].show(path, font: font, rtl: mirrored, ink: foreground, fill: background)
    }
    idealSize = layout.size
  }
  private final class Chip: TranscriptFlippedView {
    private let (icon, title) = (NativeIcon(), NativeLabel("", lines: 1))
    override init(frame: CGRect) {
      super.init(frame: frame)
      configureAccessibility(isElement: false)
      (title.lineBreakMode, clipsToBounds) = (.byTruncatingMiddle, true)
      addPassive([icon, title])
    }
    required init?(coder: NSCoder) { nil }
    func show(_ path: UserPrompt.Mention, font: NativeFont, rtl: Bool, ink: NativeColor, fill: NativeColor) {
      setSurface(background: fill, cornerRadius: bounds.height / 2, continuous: false)
      let (edge, bnd) = (Gap.small, bounds)
      icon.show(symbol: path.symbol, pointSize: font.pointSize, tintColor: ink)
      let iconSz = TranscriptCollectionStripLayout.symbolSize(path, font: font)
      let iconW = min(iconSz.width, max(0, bnd.width - 2 * edge))
      icon.placeRTL(edge, (bnd.height - iconSz.height) / 2, iconW, iconSz.height, in: bnd.width, rtl)
      (title.font, title.textColor, title.value) = (font, ink, path.path)
      title.align(alignRTL(rtl))
      let (titleH, titleW) = (min(bnd.height, font.lineHeight), max(0, bnd.width - 3 * edge - iconW))
      title.placeRTL(2 * edge + iconW, floor((bnd.height - titleH) / 2), titleW, titleH, in: bnd.width, rtl)
      setToolTip(path.path)
    }
  }
}
#if os(macOS)
  extension TranscriptMentionChips: TranscriptTableAccessorySurface {
    static func measure(_ mentions: [UserPrompt.Mention], width: CGFloat) -> CGSize {
      TranscriptCollectionStripLayout(mentions, width: width, font: .preferredFont(forTextStyle: .caption1), scale: 1)?.size ?? .zero
    }
    func show(_ accessory: TranscriptTableAccessory, rowID _: String, width: CGFloat) {
      guard case .mentions(let mentions) = accessory, let style, let ctx = style.environment.values,
        self.accessory != accessory || shownWidth != width || styleSerial != style.serial
      else { return }
      (self.accessory, styleSerial, shownWidth) = (accessory, style.serial, width)
      let font = NSFont.preferredFont(forTextStyle: .caption1)
      guard let layout = TranscriptCollectionStripLayout(mentions, width: width, font: font, scale: 1) else {
        idealSize = .zero
        return
      }
      show(
        mentions, layout: layout, font: font, locale: ctx.locale, mirrored: ctx.isRightToLeft,
        foreground: NativeColor.primaryText.resolved(in: ctx), background: NSColor.quaternaryLabelColor.resolved(in: ctx))
    }
  }
  extension MacChatImageView.Geometry {
    init(_ photo: MacChatPhoto) { self.init(natural: photo.image.size, canSave: photo.document != nil) }
  }
  final class TranscriptTableImageView: NativeSlot, TranscriptTableBlockSurface {
    typealias Image = TranscriptMarkdownImage
    private let slot = ChatImageCardSlot()
    private var (key, image) = (nil as TranscriptImageSizes.Key?, nil as Image?)
    private var (width, generation) = (CGFloat(0), -1)
    private weak var style: TranscriptTableTextStyle?
    var piece: Int { key?.piece ?? -1 }
    var markdownTable: MarkdownTable? { nil }
    var sizeChanged: (() -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      slot.placeholderMaxSize = cgSize(160, 120)
      slot.previewSize = { [weak self] _ in self?.fittedSize ?? .zero }
      slot.onAttach = { [weak self] in self?.startIfVisible() }
      content = slot
    }
    func show(_ image: Image, key: TranscriptImageSizes.Key, width: CGFloat, style: TranscriptTableTextStyle) {
      let changed = self.key != key || self.image != image || self.style !== style || generation != style.images.generation
      (self.width, self.style) = (width, style)
      if changed {
        slot.reset()
        (self.key, self.image, generation) = (key, image, style.images.generation)
      }
      slot.syncPreview(
        title: image.alt, enabled: style.controlsEnabled, rtl: style.environment.values?.isRightToLeft ?? false,
        placeholder: style.palette?.hover ?? .controlBackgroundColor)
      if let reason = slot.loader.reason, let ctx = style.environment.values { mountFailure(image, reason: reason, in: ctx) }
      startIfVisible()
    }
    private func mountFailure(_ image: Image, reason: String, in ctx: TabCtx) {
      slot.setFailure { MarkdownImageView(source: image.source, alt: image.alt, failure: reason).makeView(in: ctx) }
    }
    private var fittedSize: CGSize {
      let known = slot.loader.photo.map(MacChatImageView.Geometry.init) ?? key.flatMap { style?.images.geometry(for: $0) }
      return MacChatImageView.size(known, width: width)
    }
    var idealHeight: CGFloat { slot.failure.map { ceil($0.contentSizeThatFits(width: width).height) } ?? fittedSize.height }
    private func startIfVisible() {
      guard slot.isAttachedToWindow, slot.loader.needsRead, let image, let style, let key else { return }
      let links = style.environment.values?.workspaceImageLinks
      let (scope, gen) = (links?.scope, generation)
      slot.loader.start(
        suggestedName: MarkdownImageSource(image.source)?.suggestedName,
        read: { try await MarkdownImageSource.read(image.source, using: links) },
        current: { [weak self, weak style] in
          self?.key == key && style?.images.generation == gen
            && style?.environment.values?.workspaceImageLinks === links && links?.scope == scope
        },
        changed: { [weak self, weak style] in
          guard let self, let style else { return }
          if let photo = slot.loader.photo {
            style.images.store(.loaded(.init(photo)), for: key)
          } else if let reason = slot.loader.reason {
            if let ctx = style.environment.values { mountFailure(image, reason: reason, in: ctx) }
            style.images.store(.failed(reason), for: key)
          }
          slot.syncPreview(
            title: image.alt, enabled: style.controlsEnabled, rtl: style.environment.values?.isRightToLeft ?? false,
            placeholder: style.palette?.hover ?? .controlBackgroundColor)
          sizeChanged?()
        })
    }
  }
  final class TranscriptTableMathView: NSImageView, TranscriptTableBlockSurface {
    struct Equation {
      let request: RichBlockRequest
      let rendered: RenderedRichBlock
      static func cached(_ block: MarkdownBlock, style: TranscriptTableTextStyle, keeping prev: Self? = nil) -> Self? {
        guard case .math(let tex) = block, style.environment.values?.dynamicTypeSize == .large else { return nil }
        let req = RichBlockRequest(kind: .math(display: true, size: style.ramp.body), source: tex)
        if prev?.request == req { return prev }
        return RichBlockRenderer.shared.cached(req).map { Self(request: req, rendered: $0) }
      }
      func height(width: CGFloat, scroller: NSScroller.Style) -> CGFloat {
        let bar = scroller == .legacy && rendered.size.width.rounded(.up) > width + 0.5
          ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return (rendered.size.height + 2 * Gap.small).rounded(.up) + bar
      }
    }
    private var (overflow, snapshot, offeredWidth) = (nil as Overflow?, nil as NSImage?, CGFloat(0))
    private(set) var (equation, piece) = (nil as Equation?, -1)
    var markdownTable: MarkdownTable? { nil }
    var idealHeight: CGFloat {
      equation?.height(width: offeredWidth, scroller: overflow?.scrollerStyle ?? NSScroller.preferredScrollerStyle) ?? 0
    }
    var sizeChanged: (() -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (imageScaling, imageAlignment) = (.scaleNone, .alignCenter)
      configureAccessibility(label: "Math", role: .image, isElement: true)
      attachContextMenu { [weak self] in [NativeMenuItem(title: "Copy TeX") { _ = self?.copyTeX() }] }
      setCustomAccessibilityActions([("Copy TeX", { [weak self] in self?.copyTeX() ?? false })])
    }
    required init?(coder: NSCoder) { nil }
    func show(_ next: Equation, piece: Int, width: CGFloat, tint: NSColor?) {
      (self.piece, offeredWidth) = (piece, width)
      if equation?.request != next.request {
        equation = next
        let img = NSImage(cgImage: next.rendered.image, size: next.rendered.size)
        img.isTemplate = true
        snapshot = img
        setToolTip(next.request.source)
        a11y(value: next.request.source)
        overflow?.contentView.scroll(to: .zero)
      }
      contentTintColor = tint
      let renderedW = next.rendered.size.width.rounded(.up)
      if renderedW > width + 0.5 {
        let scroll = ensure(&overflow) { Overflow(frame: .zero) }
        scroll.changed = { [weak self] in self?.sizeChanged?() }
        (scroll.menu, scroll.contentView.menu, scroll.face.menu) = (menu, menu, menu)
        (image, scroll.face.image, scroll.face.contentTintColor) = (nil, snapshot, tint)
        scroll.face.setToolTip(toolTip)
        let size = cgSize(renderedW, (next.rendered.size.height + 2 * Gap.small).rounded(.up))
        if scroll.face.frame.size != size { scroll.face.setFrameSize(size) }
        scroll.frame = bounds
      } else {
        overflow?.changed = nil
        detachView(&overflow)
        if image !== snapshot { image = snapshot }
      }
    }
    override func layout() {
      super.layout()
      overflow?.place(in: bounds)
    }
    private final class Overflow: InnerScrollView {
      let face = NSImageView()
      var changed: (() -> Void)?
      override var scrollerStyle: NSScroller.Style { didSet { if oldValue != scrollerStyle { changed?() } } }
      override init(frame: CGRect) {
        super.init(frame: frame)
        (drawsBackground, contentView.drawsBackground) = (false, false)
        (hasHorizontalScroller, autohidesScrollers, verticalScrollElasticity) = (true, true, .none)
        (face.imageScaling, face.imageAlignment) = (.scaleNone, .alignCenter)
        face.configureAccessibility(isElement: false)
        configureAccessibility(isElement: false)
        documentView = face
      }
      required init?(coder: NSCoder) { nil }
    }
    @discardableResult private func copyTeX() -> Bool { equation.map { Pasteboard.write($0.request.source) } ?? false }
  }
#else
  extension TrMsg {
    typealias CollectionImage = TranscriptMarkdownImage
    var collectionImage: CollectionImage? {
      guard role == .answer, !row.isStreaming, entries.count == 1,
        case .piece(let piece) = entries[0], case .block(.image(let src, let alt)) = piece.content,
        PullRequestMarkdownAttachment(src) == nil, MarkdownImageSource(src) != nil
      else { return nil }
      return CollectionImage(source: src, alt: alt)
    }
    var canPrewarmDrawing: Bool {
      !usesProseEditor && row.awaitingAgentSince == nil && messageStatus == nil
        && (entries.count == 1 || messageAccessory != nil || hasTrailingFigures) && collectionImage == nil
    }
    var usesDrawingHeight: Bool { !decoration.showsActions && canPrewarmDrawing && !hasTrailingFigures }
    var hasTrailingFigures: Bool {
      guard role == .answer, !row.isStreaming, entries.count > 1,
        case .piece(let first) = entries[0], case .text = first.content
      else { return false }
      if split.separatesTable { return true }
      return entries.dropFirst().allSatisfy { entry in
        guard case .piece(let piece) = entry, case .block(let block) = piece.content else { return false }
        return switch block {
        case .math, .table: true
        case .code(let lang, _): CodeHighlighting.fenceName(lang) == "mermaid"
        default: false
        }
      }
    }
    var messageAccessory: TranscriptTableAccessory? {
      guard !row.isStreaming, entries.count >= 2 else { return nil }
      let prompt = role == .user
      if prompt {
        guard !decoration.showsActions, supportsPromptStatus, entries.count == (promptFold == nil ? 2 : 3) else { return nil }
      } else if entries.count != (row.interrupted ? 3 : 2) {
        return nil
      }
      guard case .accessory(let acc) = entries[prompt ? 0 : 1],
        case .piece(let piece) = entries[prompt ? 1 : 0], case .text = piece.content
      else { return nil }
      return switch acc {
      case .mentions(let paths) where prompt && !paths.isEmpty: acc
      case .attachments(let files) where !files.isEmpty: acc
      default: nil
      }
    }
  }
  final class TranscriptCollectionImageCell: TranscriptNativeCellView, TranscriptFlashRow,
    TranscriptCollectionMessageActions, UIContextMenuInteractionDelegate
  {
    let style: TranscriptCollectionTextStyle
    var kind: TrCellKind? { .native(.answer) }
    var actionRow: Row? { message?.row }
    var selectionDocument: AttrStr? { nil }
    func endMessageSelection() {}
    var flashFrame: CGRect = .zero
    private let slot = ChatImageCardSlot()
    private var (generation, styleSerial, message, image) = (
      -1, -1, nil as TrMsg?, nil as TrMsg.CollectionImage?
    )
    private var actions: TranscriptCollectionAnswerFooter?
    private var key: TranscriptImageSizes.Key? { shown.map { .init(row: $0.id, version: $0.version) } }
    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      configureSemanticGroup()
      slot.onAttach = { [weak self] in self?.display() }
      addSubview(slot)
      addInteraction(UIContextMenuInteraction(delegate: self))
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TrRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != styleSerial || style.images.generation != generation,
        let msg = style.message(for: row, version: version), let img = msg.collectionImage
      else { return }
      if shown?.id != row.id || shown?.version != version || style.images.generation != generation {
        slot.reset()
      }
      (message, image, generation, styleSerial, shown) = (msg, img, style.images.generation, style.serial, next)
      identify("message-\(msg.row.id)")
      display()
      showCurrentFlash()
    }
    private func display() {
      guard let image, let ctx = style.environment.unobservedValues else { return }
      slot.syncPreview(title: image.alt, enabled: ctx.isEnabled, rtl: style.layoutDirection == .rightToLeft, ctx: ctx)
      slot.preview?.preview.accessibilityCustomActions = messageAccessibilityActions()
      if let geom = slot.preview?.geometry, let key { style.images.sizes.store(geom, for: key) }
      if let reason = slot.loader.reason, slot.failure == nil {
        slot.setFailure { MarkdownImageView(source: image.source, alt: image.alt, failure: reason).makeView(in: ctx) }
      }
      place()
      guard isAttachedToWindow, slot.loader.needsRead, let key else { return }
      let reader = ctx.workspaceImageLinks
      let (scope, gen) = (reader?.scope, generation)
      slot.loader.start(
        suggestedName: MarkdownImageSource(image.source)?.suggestedName, scale: ctx.displayScale,
        read: { try await MarkdownImageSource.read(image.source, using: reader) },
        current: { [weak self] in
          self?.key == key && self?.style.images.generation == gen
            && self?.style.environment.unobservedValues?.workspaceImageLinks === reader && reader?.scope == scope
        },
        changed: { [weak self] in self?.resizeIfHeightChanged { self?.display() } })
    }
    private func place() {
      guard let shown, let key, let message else { return }
      let col = style.metrics(width: shown.width)
      let (width, rtl) = (col.columnWidth, style.layoutDirection == .rightToLeft)
      let size: CGSize
      if let failure = slot.failure {
        let fit = failure.contentSizeThatFits(width: width)
        size = cgSize(min(fit.width, width), ceil(fit.height))
      } else {
        let known = slot.preview?.geometry ?? style.images.sizes.cached(key)
        size = MobileMarkdownImagePreview.Geometry.size(known, in: .init(width: width, height: nil))
      }
      var bottom = slot.stackFrame(col.columnX + (rtl ? width - size.width : 0), 0, size.width, size.height)
      slot.layoutNow()
      if message.decoration.showsActions || message.decoration.workedFor != nil {
        let footer = ensure(&actions) { TranscriptCollectionAnswerFooter(style: style) }
        footer.sizeChanged = { [weak self] in self?.resizeIfHeightChanged { self?.display() } }
        let ftrH = footer.show(message.row, decoration: message.decoration, width: width)
        bottom = footer.stackFrame(col.columnX, bottom + (ftrH > 0 ? Gap.small : 0), width, ftrH)
      } else {
        actions?.sizeChanged = nil
        detachView(&actions)
      }
      flashFrame = cgRect(col.columnX, 0, width, bottom).insetBy(dx: -Gap.small, dy: -Gap.small)
      idealHeight = ceil(bottom + Gap.row)
    }
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
      .menu { [weak self] in self.map { UIMenu(children: $0.messageMenu()) } }
    }
  }
  final class TranscriptCollectionFigures: NativeLayoutView {
    private let style: TranscriptCollectionTextStyle
    private let environment: TranscriptCollectionRowEnvironment
    private let content = TranscriptHostedContent()
    private var (shown, styleSerial, trailingSerial) = (nil as TranscriptTableShown?, -1, UInt64(0))
    private(set) weak var trailingRun: MessageTextRunView?
    var height: CGFloat { content.height }
    var sizeChanged: (() -> Void)?
    init(style: TranscriptCollectionTextStyle) {
      (self.style, environment) = (style, .init(style.environment))
      super.init(frame: .zero)
      attachmentDidChange = { [env = environment] in env.setMounted($0) }
    }
    override func arrange(in rect: CGRect) { content.place(at: .zero, width: rect.width) }
    func prepareForMeasurement() { environment.prepare() }
    func restoreBitmap() -> Bool {
      guard trailingRun?.restoreBitmap(document: trailingSerial) == false else { return true }
      shown = nil
      return false
    }
    func show(_ msg: TrMsg, version: Int, width: CGFloat) {
      environment.prepare()
      let next = TranscriptTableShown(id: msg.row.id, version: version, width: width)
      guard shown != next || styleSerial != style.serial else { return }
      (shown, styleSerial, trailingRun) = (next, style.serial, nil)
      let (text, pieces) = (msg.split.separatesTable && msg.split.cited.isEmpty ? msg.markdown : nil, msg.split.pieces.dropFirst())
      let root = TranscriptClosureContent(width: width, figure: true, rowEnv: environment) { [weak self] ctx, _ in
        let stack = NativeStack()
        for piece in pieces {
          let view: NativeView =
            switch piece.content {
            case .block(let block): MarkdownBlockView(block: block).makeView(in: ctx)
            case .text(let blocks):
              text.flatMap { self?.drawing(afterTable: piece, text: $0, width: width) } ?? MarkdownBlocksView(blocks: blocks).makeView(in: ctx)
            }
          stack.append(NativeStack(insets: ContentInsets(top: piece.gapAbove), views: [view]))
        }
        return stack
      }
      content.show(root, in: self) { [weak self] in self?.sizeChanged?() }
    }
    private func drawing(afterTable piece: MessageTextPiece, text: String, width: CGFloat) -> MessageTextRunView? {
      guard let palette = style.style, piece.inlineMath.isEmpty else { return nil }
      let key = MessageTextDocumentKey(text: text, piece: piece.id, style: palette, linked: [], math: [], separatesTable: true)
      guard let doc = MessageTextDocuments.shared.cached(key), doc.chrome.isEmpty,
        let ras = style.keptRaster(for: doc, width: width), !ras.overflows, ras.surface != nil,
        ras.size.height * ras.scale <= TranscriptCollectionTextStyle.tallestDrawing
      else { return nil }
      let view = MessageTextRunView(run: doc.run, raster: ras)
      view.openURL = { [weak self] in self?.style.environment.openLink($0) }
      view.copyFileCitation = { [weak self] in self?.style.environment.values?.copyFileCitation($0) }
      (trailingRun, trailingSerial) = (view, doc.serial)
      return view
    }
  }
  extension TranscriptCollectionTextView {
    func placeMentions(_ msg: TrMsg, frames: TranscriptCollectionTextFrames) {
      guard case .mentions(let paths) = msg.messageAccessory, let rect = frames.strip, let chips = frames.stripLayout else {
        clearMentions()
        return
      }
      let view = ensure(&mentionChips) { TranscriptMentionChips(frame: rect) }
      view.frame = rect
      view.show(paths, layout: chips, font: style.captionFont, locale: style.locale, mirrored: style.layoutDirection == .rightToLeft)
    }
    func clearMentions() { detach(&mentionChips) }
  }
#endif
