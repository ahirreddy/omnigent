import CoreText
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias DiffLinesScrollBase = InnerScrollView
  private typealias DiffTextView = NSTextView
#else
  import UIKit
  private typealias DiffLinesScrollBase = UIScrollView
  private typealias DiffTextView = UITextView
#endif
final class ToolDiffDocument {
  let (storage, container) = (NSTextStorage(), NSTextContainer(size: .zero))
  fileprivate let layout = ToolDiffLayoutManager()
  private var lines: ArraySlice<DiffSummary.Line> = []
  private var appearance: Appearance?
  private var (size, measuredWidth) = (nil as CGSize?, nil as CGFloat?)
  private struct Appearance: Equatable {
    let font: PlatformFont
    let primary, secondary, added, removed: PlatformColor
    init(_ font: NativeFont, in env: TabCtx) {
      (self.font, primary, secondary) = (font, env.tint(.primary), env.tint(.secondary))
      (added, removed) = (env.tint(.diffAdded), env.tint(.diffRemoved))
    }
  }
  init() {
    container.configureForMessageText()
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
  }
  @discardableResult func show(
    _ next: ArraySlice<DiffSummary.Line>, font: NativeFont, in env: TabCtx,
    selection: NSRange? = nil, restoreSelection: ((NSRange) -> Void)? = nil
  ) -> Bool {
    let style = Appearance(font, in: env)
    guard appearance != style || lines != next else { return false }
    let res = MutAttrStr()
    let (add, rem) = (style.added.withAlphaComponent(0.1), style.removed.withAlphaComponent(0.1))
    for idx in next.indices {
      let line = next[idx]
      let (ink, fill): (PlatformColor, PlatformColor?) =
        line.kind == .added
        ? (style.added, add)
        : line.kind == .removed
          ? (style.removed, rem) : (line.kind == .header ? style.secondary : style.primary, nil)
      var attrs: AttrMap = [.font: style.font, .foregroundColor: ink]
      attrs[ToolDiffLayoutManager.fillKey] = fill
      res.append(
        AttrStr(string: idx == next.endIndex - 1 ? line.text : line.text + "\n", attributes: attrs))
    }
    let selected = selection.flatMap(selectedString)
    storage.setAttributedString(res)
    if let selected, let selection {
      restoreSelection?(
        selectedString(in: selection) == selected
          ? selection : nsRange(min(selection.location, storage.length), 0))
    }
    (lines, appearance, size) = (next, style, nil)
    return true
  }
  private func selectedString(in rng: NSRange) -> String? {
    rng.length > 0 && rng.location != NSNotFound && NSMaxRange(rng) <= storage.length
      ? storage.attributedSubstring(from: rng).string : nil
  }
  func measure(wrappingAt width: CGFloat?) -> CGSize {
    let wid = width.flatMap { $0.isFinite ? max(1, $0) : nil }
    if let size, measuredWidth == wid { return size }
    measuredWidth = wid
    let dims = cgSize(wid ?? .greatestFiniteMagnitude, .greatestFiniteMagnitude)
    if container.size != dims { container.size = dims }
    layout.ensureLayout(for: container)
    let used = layout.usedRect(for: container)
    var hgt = used.maxY
    if !lines.isEmpty && lines.last?.text.isEmpty == true {
      hgt = max(hgt, layout.extraLineFragmentRect.maxY)
      if hgt == 0, let appearance { hgt = appearance.font.lineHeight }
    }
    let ans = cgSize(wid ?? ceil(used.maxX), lines.isEmpty ? 0 : ceil(hgt))
    size = ans
    return ans
  }
  #if os(macOS)
    func setDrawingWidth(_ width: CGFloat, horizontalInset: CGFloat) {
      (layout.drawingWidth, layout.horizontalInset) = (width, horizontalInset)
    }
  #else
    func enumerateFills(in rect: CGRect, _ visit: @escaping (CGRect, PlatformColor) -> Void) {
      layout.enumerateFills(for: layout.glyphRange(forBoundingRect: rect, in: container), visit)
    }
  #endif
}
private nonisolated final class ToolDiffLayoutManager: NSLayoutManager {
  static let fillKey = NSAttributedString.Key("OmnigentDiffLineFill")
  func enumerateFills(for glyphs: NSRange, _ visit: @escaping (CGRect, PlatformColor) -> Void) {
    guard let storage = unsafe textStorage else { return }
    unsafe enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, rng, _ in
      guard rng.length > 0, rng.location != NSNotFound else { return }
      let idx = self.characterIndexForGlyph(at: rng.location)
      guard idx < storage.length,
        let fill = unsafe storage.attribute(Self.fillKey, at: idx, effectiveRange: nil)
          as? PlatformColor
      else { return }
      visit(rect, fill)
    }
  }
  #if os(macOS)
    var (drawingWidth, horizontalInset) = (CGFloat(0), CGFloat(0))
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
      if drawingWidth > 0 {
        enumerateFills(for: glyphsToShow) { rect, fill in
          fill.setFill()
          let box = cgRect(
            origin.x - self.horizontalInset, origin.y + rect.minY, self.drawingWidth, rect.height)
          NSBezierPath(rect: box).fill()
        }
      }
      super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
  #endif
}
final class NativeToolDiffPanel: NativeLayoutView {
  private let (files, counts) = (NativeLabel(lines: 1), NativeLabel(lines: 1))
  private let remaining = NativeLabel(secondary: true)
  private let (lines, rule) = (ToolDiffLines(), NativeView(frame: .zero))
  private let copyPatch = NativeToolCopyButton(frame: .zero)
  private let expand: ContentButton
  private var (card, mirrored, pixel) = (nil as DiffView?, false, CGFloat(1))
  override init(frame: CGRect) {
    #if os(macOS)
      expand = ContentButton(frame: .zero)
    #else
      expand = ContentButton(type: .system)
    #endif
    super.init(frame: frame)
    (files.lineBreakMode, counts.lineBreakMode) = (.byTruncatingMiddle, .byTruncatingTail)
    copyPatch.identify("copy-diff")
    expand.identify("preview-show-all")
    expand.setButtonTint(.secondaryLabel)
    expand.setPrimaryAction(target: self, action: #selector(showAll))
    addSubviews([files, counts, copyPatch, lines, rule, remaining, expand])
    configureSemanticGroup()
    #if os(macOS)
      wantsLayer = true
      layer?.masksToBounds = true
      (expand.cell, expand.isBordered) = (MacPressButton.AccessibleCell(), false)
      expand.bezelStyle = .inline
    #else
      (clipsToBounds, counts.isAccessibilityElement) = (true, true)
    #endif
  }
  func show(_ next: DiffView, in env: TabCtx) {
    let changed = card?.diff != next.diff
    (card, mirrored) = (next, env.isRightToLeft)
    pixel = platformValue(mac: 1, ios: 1 / max(1, env.displayScale))
    (files.font, files.value) = (Theme.Typography.section, next.fileNames)
    files.alignRTL(mirrored)
    files.setToolTip(next.diff.files.nlJoined)
    let border = NativeColor.separator.withAlphaComponent(0.6)
    setSurface(
      background: Theme.codeBackground.resolved(in: env), border: border, borderWidth: pixel,
      cornerRadius: Theme.Radius.medium)
    rule.setSurface(background: border)
    let countFont = NativeFont.monospacedDigit(size: env.font(.caption1).pointSize, weight: .medium)
    let countAttr = MutAttrStr()
    for (count, sign, tint) in [
      (next.diff.added, "+", ThemeColor.diffAdded),
      (next.diff.removed, "−", ThemeColor.diffRemoved),
    ] where count > 0 {
      let txt = "\(countAttr.length == 0 ? "" : " ")\(sign)\(count)"
      countAttr.add(txt, font: countFont, color: env.tint(tint))
    }
    counts.attributedText = countAttr
    counts.a11y(
      label: env.locale.loc("\(next.diff.added) lines added, \(next.diff.removed) removed"))
    copyPatch.show(
      label: env.locale.loc("Copy diff"), enabled: env.isEnabled, sourceChanged: changed
    ) { next.patchText }
    let shown = next.diff.lines.prefix(next.maxLines)
    lines.show(shown, font: next.codeFont, wraps: next.wrapsLines, in: env)
    let (hidden, caption) = (next.diff.lines.count - next.maxLines, env.font(.caption1))
    remaining.isHidden = hidden <= 0 || next.showAll != nil
    expand.isHidden = hidden <= 0 || next.showAll == nil
    if !remaining.isHidden {
      (remaining.font, remaining.value) = (caption, env.locale.loc("\(hidden) more lines"))
      remaining.alignRTL(mirrored)
    }
    if !expand.isHidden {
      let title = ShowAllButton.title(hidden)
      expand.isEnabled = env.isEnabled
      #if os(macOS)
        (expand.font, expand.title) = (caption, title)
      #else
        expand.titleLabel?.font = caption
        expand.setTitle(title, for: .normal)
      #endif
    }
    #if os(iOS)
      let all: [NativeView] = [files, counts, copyPatch, lines, remaining, expand]
      accessibilityElements = all.filter { !$0.isHidden }
    #endif
    requestLayout()
  }
  @objc private func showAll() { card?.showAll?() }
  private var expandSize: CGSize {
    #if os(macOS)
      expand.intrinsicContentSize
    #else
      cgSize(
        ceil(expand.titleLabel?.intrinsicContentSize.width ?? 0),
        ceil(expand.titleLabel?.font.lineHeight ?? 0))
    #endif
  }
  private var headerHeight: CGFloat {
    ceil(
      max(
        Theme.Control.target, files.font?.lineHeight ?? 0, files.intrinsicContentSize.height,
        counts.intrinsicContentSize.height)) + 2 * Gap.extraSmall
  }
  private func footerHeight(for width: CGFloat) -> CGFloat {
    if !remaining.isHidden {
      return remaining.height(for: max(1, width - 2 * Gap.small)) + 2 * Gap.small
    }
    return expand.isHidden ? 0 : expandSize.height + Gap.small
  }
  var naturalWidth: CGFloat {
    let header =
      Gap.medium + files.intrinsicContentSize.width + 3 * Gap.small
      + max(0, counts.intrinsicContentSize.width) + Theme.Control.target
    let footer: CGFloat =
      !expand.isHidden
      ? 2 * Gap.medium + expandSize.width
      : (!remaining.isHidden ? 2 * Gap.small + remaining.intrinsicContentSize.width : 0)
    return ceil(max(header, footer, lines.size(fitting: nil).width))
  }
  func height(for width: CGFloat) -> CGFloat {
    ceil(headerHeight + pixel + lines.size(fitting: width).height + footerHeight(for: width))
  }
  func size(fitting proposal: CGFloat?) -> CGSize {
    let wid = proposal.flatMap { $0.isFinite ? max(0, $0) : nil } ?? naturalWidth
    return cgSize(wid, height(for: wid))
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(fitting: limit.width) }
  override func arrange(in rect: CGRect) {
    let (wid, head, gap) = (rect.width, headerHeight, Gap.small)
    let actSize = min(Theme.Control.target, max(0, wid - gap))
    func box(_ lead: CGFloat, _ top: CGFloat, _ wdt: CGFloat, _ hgt: CGFloat) -> CGRect {
      .rtl(leading: lead, top: top, width: max(0, wdt), height: max(0, hgt), in: wid, rtl: mirrored)
    }
    let copyLead = max(0, wid - gap - actSize)
    copyPatch.place(in: box(copyLead, (head - actSize) / 2, actSize, actSize))
    let digitSize = counts.intrinsicContentSize
    let countW = min(max(0, ceil(digitSize.width)), max(0, copyLead - 2 * gap))
    let countX = max(0, copyLead - gap - countW)
    counts.place(in: box(countX, (head - digitSize.height) / 2, countW, digitSize.height))
    let labelH = max(files.font?.lineHeight ?? 0, files.intrinsicContentSize.height)
    let lead = min(wid, Gap.medium)
    files.place(in: box(lead, (head - labelH) / 2, max(0, countX - gap - lead), labelH))
    rule.place(x: 0, y: head, width: wid, height: pixel)
    let foot = footerHeight(for: wid)
    lines.place(x: 0, y: head + pixel, width: wid, height: rect.height - head - pixel - foot)
    if !remaining.isHidden {
      remaining.place(in: box(gap, lines.frame.maxY + gap, wid - 2 * gap, foot - 2 * gap))
    }
    if !expand.isHidden {
      expand.place(
        in: box(lead, lines.frame.maxY, min(max(0, wid - 2 * lead), expandSize.width), foot - gap))
    }
  }
}
final class NativeToolCopyButton: ContentButton {
  private var (showsLabel, copyLabel) = (false, "")
  private var source: (() -> String)?
  private let reset = TranscriptCopyReset()
  override init(frame: CGRect) {
    super.init(frame: frame)
    setPrimaryAction(target: self, action: #selector(copySource))
    setButtonTint(.secondaryLabel)
    #if os(macOS)
      (cell, isBordered) = (AccessibleCell(), false)
      (imagePosition, imageHugsTitle) = (.imageOnly, false)
    #endif
  }
  convenience init(showsLabel: Bool) {
    self.init(frame: .zero)
    self.showsLabel = showsLabel
    #if os(macOS)
      (imagePosition, imageHugsTitle) = (showsLabel ? .imageLeading : .imageOnly, showsLabel)
    #endif
  }
  required init?(coder: NSCoder) { nil }
  func show(
    label: String, enabled: Bool, sourceChanged: Bool = false, source: @escaping () -> String
  ) {
    isEnabled = enabled
    show(label: label, sourceChanged: sourceChanged, source: source)
  }
  func show(label: String, sourceChanged: Bool = false, source: @escaping () -> String) {
    self.source = source
    guard copyLabel != label || sourceChanged else { return }
    copyLabel = label
    setToolTip(label)
    reset.cancel()
    setCopied(false)
  }
  @objc private func copySource() {
    guard let source else { return }
    Pasteboard.copy(source())
    setCopied(true)
    reset.schedule { [weak self] in self?.setCopied(false) }
  }
  private func setCopied(_ copied: Bool) {
    let label = copied ? sloc("Copied") : copyLabel
    setButtonImage(.sym(copied ? "checkmark" : "doc.on.doc"))
    #if os(macOS)
      if showsLabel { title = label }
    #endif
    a11y(label: label)
  }
}
typealias MacToolCopyButton = NativeToolCopyButton
typealias MobileToolCopyButton = NativeToolCopyButton
private final class ToolDiffLines: DiffLinesScrollBase {
  private let document = ToolDiffDocument()
  private let text: DiffTextView
  private var wraps = false
  private let (padX, padY) = (Gap.medium, Gap.small)
  #if os(iOS)
    private var (paintedSize, paintedScale, strips) = (nil as CGSize?, CGFloat(0), [] as [CALayer])
  #endif
  init() {
    text = DiffTextView(frame: .zero, textContainer: document.container)
    super.init(frame: .zero)
    (text.isEditable, text.isSelectable) = (false, true)
    #if os(macOS)
      (drawsBackground, contentView.drawsBackground) = (false, false)
      (hasHorizontalScroller, hasVerticalScroller, autohidesScrollers) = (true, false, true)
      (verticalScrollElasticity, text.drawsBackground, text.isRichText) = (.none, false, false)
      (text.isHorizontallyResizable, text.isVerticallyResizable) = (false, false)
      (document.container.lineFragmentPadding, text.textContainerInset) = (padX, cgSize(0, padY))
      text.identify("transcript-diff-lines")
      documentView = text
    #else
      (contentInsetAdjustmentBehavior, showsVerticalScrollIndicator) = (.never, false)
      (isDirectionalLockEnabled, text.backgroundColor, text.isScrollEnabled) = (true, .clear, false)
      text.textContainerInset = UIEdgeInsets(top: padY, left: padX, bottom: padY, right: padX)
      let box = document.container
      (box.widthTracksTextView, box.heightTracksTextView) = (false, false)
      addSubview(text)
    #endif
  }
  required init?(coder: NSCoder) { nil }
  func show(_ lines: ArraySlice<DiffSummary.Line>, font: NativeFont, wraps: Bool, in env: TabCtx) {
    let changed = document.show(lines, font: font, in: env, selection: selectionRange) {
      [weak self] in self?.selectionRange = $0
    }
    guard changed || self.wraps != wraps else { return }
    self.wraps = wraps
    #if os(macOS)
      (hasHorizontalScroller, needsLayout, text.needsDisplay) = (!wraps, true, true)
    #else
      paintedSize = nil
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    #endif
  }
  func size(fitting proposed: CGFloat?) -> CGSize {
    let wid = proposed.flatMap { $0.isFinite ? max(0, $0) : nil }
    #if os(macOS)
      let measured = document.measure(wrappingAt: wraps ? wid : nil)
      let offered = wid ?? measured.width
      let legacy = !wraps && scrollerStyle == .legacy && measured.width > offered + 0.5
      let barH = legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
      if wraps, wid != contentView.bounds.width { needsLayout = true }
      return cgSize(offered, measured.height + 2 * padY + barH)
    #else
      let body = contentSize(fitting: wid)
      return cgSize(wid ?? body.width, body.height)
    #endif
  }
  #if os(macOS)
    private var selectionRange: NSRange {
      get { text.selectedRange() }
      set { if text.selectedRange() != newValue { text.setSelectedRange(newValue) } }
    }
    override func layout() {
      super.layout()
      let view = contentView.bounds.size
      guard view.width > 0 else { return }
      let measured = document.measure(wrappingAt: wraps ? view.width : nil)
      let wid = wraps ? view.width : max(view.width, measured.width)
      document.setDrawingWidth(wid, horizontalInset: 0)
      let size = cgSize(wid, measured.height + 2 * padY)
      if text.frame.size != size { text.setFrameSize(size) }
    }
  #else
    private var selectionRange: NSRange {
      get { text.selectedRange }
      set { if text.selectedRange != newValue { text.selectedRange = newValue } }
    }
    private func contentSize(fitting wid: CGFloat?) -> CGSize {
      let glyphs = document.measure(wrappingAt: wraps ? wid.map { max(1, $0 - 2 * padX) } : nil)
      return cgSize(glyphs.width + 2 * padX, glyphs.height + 2 * padY)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      let size = contentSize(fitting: bounds.width)
      let box = cgRect(0, 0, wraps ? bounds.width : max(size.width, bounds.width), size.height)
      updateFills(size: box.size)
      if text.frame != box { text.frame = box }
      if contentSize != box.size { contentSize = box.size }
    }
    private func updateFills(size: CGSize) {
      guard size.width > 0 else { return }
      let scale = max(1, traitCollection.displayScale)
      let geom = cgSize(wraps ? size.width : 0, size.height)
      if paintedSize == geom && paintedScale == scale {
        for bar in strips where bar.frame.width != size.width { bar.frame.size.width = size.width }
        return
      }
      (paintedSize, paintedScale) = (geom, scale)
      let fmt = UIGraphicsImageRendererFormat()
      (fmt.scale, fmt.opaque) = (scale, false)
      let pixels = Int(ceil(size.height * scale))
      var count = 0
      for start in stride(from: 0, to: pixels, by: 4_096) {
        let (top, hgt) = (CGFloat(start) / scale, CGFloat(min(pixels - start, 4_096)) / scale)
        let (area, tex) = (cgRect(0, top - padY, size.width, hgt), cgSize(1 / scale, hgt))
        let img = UIGraphicsImageRenderer(size: tex, format: fmt).image { ctx in
          document.enumerateFills(in: area) { line, color in
            color.setFill()
            ctx.fill(cgRect(0, line.minY - area.minY, tex.width, line.height))
          }
        }
        if count == strips.count {
          let added = CALayer()
          added.magnificationFilter = .nearest
          added.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
          layer.insertSublayer(added, below: text.layer)
          strips.append(added)
        }
        let strip = strips[count]
        (strip.contents, strip.frame) = (img.cgImage, cgRect(0, top, size.width, hgt))
        count += 1
      }
      while strips.count > count { strips.removeLast().removeFromSuperlayer() }
    }
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
      if recognizer === panGestureRecognizer {
        let vel = panGestureRecognizer.velocity(in: self)
        if wraps || contentSize.width <= bounds.width || abs(vel.y) > abs(vel.x) { return false }
      }
      return super.gestureRecognizerShouldBegin(recognizer)
    }
  #endif
}
