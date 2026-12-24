import CoreText
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A selectable diff whose native text view and measurement use the same glyphs.
final class ToolDiffDocument {
  let storage = NSTextStorage()
  let container = NSTextContainer(size: .zero)
  private let layout = ToolDiffLayoutManager()
  private var lines: ArraySlice<DiffSummary.Line> = []
  private var appearance: Appearance?
  private var size: CGSize?
  private var measuredWidth: CGFloat?

  private struct Appearance: Equatable {
    let font: PlatformFont
    let primary: PlatformColor
    let secondary: PlatformColor
    let added: PlatformColor
    let removed: PlatformColor

    init(_ font: NativeFont, in environment: NativeViewContext) {
      self.font = font
      primary = ThemeColor.primary.resolve(in: environment)
      secondary = ThemeColor.secondary.resolve(in: environment)
      added = ThemeColor.diffAdded.resolve(in: environment)
      removed = ThemeColor.diffRemoved.resolve(in: environment)
    }
  }

  init() {
    container.lineFragmentPadding = 0
    container.widthTracksTextView = false
    container.heightTracksTextView = false
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
  }

  @discardableResult
  func show(
    _ next: ArraySlice<DiffSummary.Line>, font: NativeFont, in environment: NativeViewContext,
    selection: NSRange? = nil, restoreSelection: ((NSRange) -> Void)? = nil
  ) -> Bool {
    let style = Appearance(font, in: environment)
    guard appearance != style || lines != next else { return false }
    let result = NSMutableAttributedString()
    let addedFill = style.added.withAlphaComponent(0.1)
    let removedFill = style.removed.withAlphaComponent(0.1)
    for index in next.indices {
      let line = next[index]
      let foreground: PlatformColor
      let fill: PlatformColor?
      switch line.kind {
      case .added: (foreground, fill) = (style.added, addedFill)
      case .removed: (foreground, fill) = (style.removed, removedFill)
      case .header: (foreground, fill) = (style.secondary, nil)
      case .context: (foreground, fill) = (style.primary, nil)
      }
      var attributes: [NSAttributedString.Key: Any] = [
        .font: style.font, .foregroundColor: foreground,
      ]
      attributes[ToolDiffLayoutManager.fillKey] = fill
      let text = index == next.endIndex - 1 ? line.text : line.text + "\n"
      result.append(NSAttributedString(string: text, attributes: attributes))
    }
    let selected = selection.flatMap(selectedString)
    storage.setAttributedString(result)
    if let selected, let selection {
      let restored =
        selectedString(in: selection) == selected
        ? selection : NSRange(location: min(selection.location, storage.length), length: 0)
      restoreSelection?(restored)
    }
    lines = next
    appearance = style
    size = nil
    return true
  }

  private func selectedString(in range: NSRange) -> String? {
    guard range.length > 0, range.location != NSNotFound, NSMaxRange(range) <= storage.length
    else { return nil }
    return storage.attributedSubstring(from: range).string
  }

  /// The glyph area, excluding the text view's insets. A nil width keeps lines unwrapped.
  func measure(wrappingAt width: CGFloat?) -> CGSize {
    let width = width.flatMap { $0.isFinite ? max(1, $0) : nil }
    if let size, measuredWidth == width { return size }
    measuredWidth = width
    let dimensions = CGSize(
      width: width ?? CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    if container.size != dimensions { container.size = dimensions }
    layout.ensureLayout(for: container)
    let used = layout.usedRect(for: container)
    var height = used.maxY
    if !lines.isEmpty && lines.last?.text.isEmpty == true {
      height = max(height, layout.extraLineFragmentRect.maxY)
      if height == 0, let appearance {
        height = appearance.font.lineHeight
      }
    }
    let answer = CGSize(width: width ?? ceil(used.maxX), height: lines.isEmpty ? 0 : ceil(height))
    size = answer
    return answer
  }

  #if os(macOS)
    func setDrawingWidth(_ width: CGFloat, horizontalInset: CGFloat) {
      layout.drawingWidth = width
      layout.horizontalInset = horizontalInset
    }
  #else
    func enumerateFills(in rect: CGRect, _ visit: @escaping (CGRect, PlatformColor) -> Void) {
      let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
      layout.enumerateFills(for: glyphs, visit)
    }
  #endif
}

private nonisolated final class ToolDiffLayoutManager: NSLayoutManager {
  static let fillKey = NSAttributedString.Key("OmnigentDiffLineFill")

  func enumerateFills(for glyphs: NSRange, _ visit: @escaping (CGRect, PlatformColor) -> Void) {
    guard let storage = unsafe textStorage else { return }
    unsafe enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
      guard range.length > 0, range.location != NSNotFound else { return }
      let index = self.characterIndexForGlyph(at: range.location)
      guard index < storage.length,
        let fill = unsafe storage.attribute(Self.fillKey, at: index, effectiveRange: nil)
          as? PlatformColor
      else { return }
      visit(rect, fill)
    }
  }

  #if os(macOS)
    var drawingWidth: CGFloat = 0
    var horizontalInset: CGFloat = 0

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
      if drawingWidth > 0 {
        enumerateFills(for: glyphsToShow) { rect, fill in
          fill.setFill()
          let band = CGRect(
            x: origin.x - self.horizontalInset, y: origin.y + rect.minY,
            width: self.drawingWidth, height: rect.height)
          NSBezierPath(rect: band).fill()
        }
      }
      super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
  #endif
}

// MARK: - NativeToolDiffPanel

/// A selectable patch and its controls, shared by tool rows and change previews.
final class NativeToolDiffPanel: NativeLayoutView {
  private let files = NativeLabel(lines: 1)
  private let counts = NativeLabel(lines: 1)
  private let copyPatch: NativeToolCopyButton
  private let lines = ToolDiffLines()
  private let rule = NativeView(frame: .zero)
  private let remaining = NativeLabel(secondary: true)
  private let expand: ContentButton
  private var card: DiffView?
  private var mirrored = false
  private var pixel: CGFloat = 1

  override init(frame: CGRect) {
    copyPatch = Self.makeCopyButton()
    expand = Self.makeExpandButton()
    super.init(frame: frame)
    files.lineBreakMode = .byTruncatingMiddle
    counts.lineBreakMode = .byTruncatingTail
    copyPatch.identify("copy-diff")
    for view in [files, counts, copyPatch, lines, rule, remaining, expand] as [NativeView] {
      addSubview(view)
    }
    configurePlatformChrome()
  }

  func show(_ card: DiffView, environment: NativeViewContext) {
    show(card, in: environment)
  }

  func show(_ next: DiffView, in environment: NativeViewContext) {
    let patchChanged = card?.diff != next.diff
    card = next
    mirrored = environment.layoutDirection == .rightToLeft
    pixel = platformBorderWidth(in: environment)
    files.font = Theme.Typography.section
    files.align(mirrored ? .right : .left)
    files.value = next.fileNames
    files.setToolTip(next.diff.files.joined(separator: "\n"))
    let border = NativeColor.separator.withAlphaComponent(0.6)
    setSurface(
      background: Theme.codeBackground.resolved(in: environment), border: border,
      borderWidth: pixel, cornerRadius: Theme.Radius.medium)
    rule.setSurface(background: border)
    configureCounts(next.diff, in: environment)
    copyPatch.show(
      label: String(localized: "Copy diff", locale: environment.locale),
      enabled: environment.isEnabled, sourceChanged: patchChanged
    ) { next.patchText }
    lines.show(
      next.diff.lines.prefix(next.maxLines), font: next.codeFont, wraps: next.wrapsLines,
      in: environment)
    let hidden = next.diff.lines.count - next.maxLines
    remaining.isHidden = hidden <= 0 || next.showAll != nil
    expand.isHidden = hidden <= 0 || next.showAll == nil
    let caption = environment.font(.caption1)
    if !remaining.isHidden {
      remaining.font = caption
      remaining.align(mirrored ? .right : .left)
      remaining.value = String(localized: "\(hidden) more lines", locale: environment.locale)
    }
    if !expand.isHidden {
      configureExpand(
        title: ShowAllButton.title(hidden), font: caption, enabled: environment.isEnabled)
    }
    updateAccessibilityOrder()
    requestLayout()
  }

  private func configureCounts(_ diff: DiffSummary, in environment: NativeViewContext) {
    let font = NativeFont.monospacedDigit(
      size: environment.font(.caption1).pointSize, weight: .medium)
    let value = NSMutableAttributedString()
    for (count, sign, tint) in [
      (diff.added, "+", ThemeColor.diffAdded), (diff.removed, "−", ThemeColor.diffRemoved),
    ] where count > 0 {
      let color = tint.resolve(in: environment)
      let prefix = value.length == 0 ? "" : " "
      value.append(
        NSAttributedString(
          string: "\(prefix)\(sign)\(count)", attributes: [.font: font, .foregroundColor: color]))
    }
    counts.attributedText = value
    counts.configureAccessibility(
      label: String(
        localized: "\(diff.added) lines added, \(diff.removed) removed",
        locale: environment.locale))
  }

  @objc private func showAll() { card?.showAll?() }

  private var headerHeight: CGFloat {
    ceil(
      max(
        Theme.Control.target, files.font?.lineHeight ?? 0, files.intrinsicContentSize.height,
        counts.intrinsicContentSize.height)) + 2 * Theme.Spacing.extraSmall
  }

  private func footerHeight(for width: CGFloat) -> CGFloat {
    if !remaining.isHidden {
      return remaining.height(for: max(1, width - 2 * Theme.Spacing.small))
        + 2 * Theme.Spacing.small
    }
    return expand.isHidden ? 0 : expandSize.height + Theme.Spacing.small
  }

  var naturalWidth: CGFloat {
    let gap = Theme.Spacing.small
    let header =
      Theme.Spacing.medium + files.intrinsicContentSize.width + 3 * gap
      + max(0, counts.intrinsicContentSize.width) + Theme.Control.target
    let footer: CGFloat =
      if !expand.isHidden {
        2 * Theme.Spacing.medium + expandSize.width
      } else if !remaining.isHidden {
        2 * gap + remaining.intrinsicContentSize.width
      } else {
        0
      }
    return ceil(max(header, footer, lines.size(fitting: nil).width))
  }

  func height(for width: CGFloat) -> CGFloat {
    ceil(headerHeight + pixel + lines.size(fitting: width).height + footerHeight(for: width))
  }

  func size(fitting proposal: CGFloat?) -> CGSize {
    let width = proposal.flatMap { $0.isFinite ? max(0, $0) : nil } ?? naturalWidth
    return CGSize(width: width, height: height(for: width))
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    size(fitting: limit.width)
  }

  override func arrange(in rect: CGRect) {
    let width = rect.width
    let header = headerHeight
    let gap = Theme.Spacing.small
    let actionSize = min(Theme.Control.target, max(0, width - gap))
    func placeRect(_ leading: CGFloat, _ top: CGFloat, _ itemWidth: CGFloat, _ itemHeight: CGFloat)
      -> CGRect
    {
      CGRect(
        x: mirrored ? width - leading - itemWidth : leading, y: top, width: max(0, itemWidth),
        height: max(0, itemHeight))
    }
    let copyLeading = max(0, width - gap - actionSize)
    copyPatch.place(in: placeRect(copyLeading, (header - actionSize) / 2, actionSize, actionSize))
    let digitSize = counts.intrinsicContentSize
    let countWidth = min(max(0, ceil(digitSize.width)), max(0, copyLeading - 2 * gap))
    let countX = max(0, copyLeading - gap - countWidth)
    counts.place(in: placeRect(countX, (header - digitSize.height) / 2, countWidth, digitSize.height))
    let labelHeight = max(files.font?.lineHeight ?? 0, files.intrinsicContentSize.height)
    let leading = min(width, Theme.Spacing.medium)
    files.place(
      in: placeRect(leading, (header - labelHeight) / 2, max(0, countX - gap - leading), labelHeight))
    rule.place(x: 0, y: header, width: width, height: pixel)
    let footer = footerHeight(for: width)
    lines.place(x: 0, y: header + pixel, width: width, height: rect.height - header - pixel - footer)
    if !remaining.isHidden {
      remaining.place(in: placeRect(gap, lines.frame.maxY + gap, width - 2 * gap, footer - 2 * gap))
    }
    if !expand.isHidden {
      expand.place(
        in: placeRect(
          leading, lines.frame.maxY, min(max(0, width - 2 * leading), expandSize.width),
          footer - gap))
    }
  }

  #if os(macOS)
    private static func makeCopyButton() -> NativeToolCopyButton { NativeToolCopyButton() }
    private static func makeExpandButton() -> ContentButton { ContentButton(frame: .zero) }

    private func configurePlatformChrome() {
      wantsLayer = true
      layer?.masksToBounds = true
      expand.cell = MacPressButton.AccessibleCell()
      expand.identify("preview-show-all")
      expand.isBordered = false
      expand.bezelStyle = .inline
      expand.contentTintColor = .secondaryLabelColor
      expand.target = self
      expand.action = #selector(showAll)
      configureAccessibility(role: .group, isElement: true)
    }

    private func platformBorderWidth(in environment: NativeViewContext) -> CGFloat { 1 }

    private func configureExpand(title: String, font: NativeFont, enabled: Bool) {
      expand.font = font
      expand.isEnabled = enabled
      expand.title = title
    }

    private var expandSize: CGSize { expand.intrinsicContentSize }
    private func updateAccessibilityOrder() {}
  #else
    private static func makeCopyButton() -> NativeToolCopyButton {
      NativeToolCopyButton(type: .system)
    }
    private static func makeExpandButton() -> ContentButton { ContentButton(type: .system) }

    private func configurePlatformChrome() {
      clipsToBounds = true
      counts.isAccessibilityElement = true
      expand.identify("preview-show-all")
      expand.tintColor = .secondaryLabel
      expand.addTarget(self, action: #selector(showAll), for: .primaryActionTriggered)
      accessibilityContainerType = .semanticGroup
    }

    private func platformBorderWidth(in environment: NativeViewContext) -> CGFloat {
      1 / max(1, environment.displayScale)
    }

    private func configureExpand(title: String, font: NativeFont, enabled: Bool) {
      expand.titleLabel?.font = font
      expand.setTitle(title, for: .normal)
      expand.isEnabled = enabled
    }

    private var expandSize: CGSize {
      CGSize(
        width: ceil(expand.titleLabel?.intrinsicContentSize.width ?? 0),
        height: ceil(expand.titleLabel?.font.lineHeight ?? 0))
    }

    private func updateAccessibilityOrder() {
      accessibilityElements = [files, counts, copyPatch, lines, remaining, expand].filter {
        !$0.isHidden
      }
    }
  #endif
}

typealias MacToolDiffPanel = NativeToolDiffPanel
typealias MobileToolDiffPanel = NativeToolDiffPanel

// MARK: - NativeToolCopyButton

/// Copies the current section, including content outside a folded preview.
final class NativeToolCopyButton: ContentButton {
  private var showsLabel = false
  private var copyLabel = ""
  private var source: (() -> String)?
  private var reset: Task<Void, Never>?

  override init(frame: CGRect) {
    super.init(frame: frame)
    configurePlatformButton()
  }

  convenience init(showsLabel: Bool) {
    self.init(frame: .zero)
    self.showsLabel = showsLabel
    applyLabelMode()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    label: String, enabled: Bool, sourceChanged: Bool = false, source: @escaping () -> String
  ) {
    self.source = source
    isEnabled = enabled
    if copyLabel != label || sourceChanged {
      copyLabel = label
      updateToolTip(label)
      reset?.cancel()
      setCopied(false)
    }
  }

  func show(label: String, sourceChanged: Bool, source: @escaping () -> String) {
    show(label: label, enabled: isEnabled, sourceChanged: sourceChanged, source: source)
  }

  @objc private func copySource() {
    guard let source else { return }
    Pasteboard.copy(source())
    reset?.cancel()
    setCopied(true)
    reset = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5))) } catch { return }
      self?.setCopied(false)
    }
  }

  private func setCopied(_ copied: Bool) {
    let symbol = copied ? "checkmark" : "doc.on.doc"
    let label = copied ? String(localized: "Copied") : copyLabel
    applyCopiedAppearance(symbol: symbol, label: label)
    configureAccessibility(label: label)
  }
}

typealias MacToolCopyButton = NativeToolCopyButton
typealias MobileToolCopyButton = NativeToolCopyButton

// MARK: - Platform Diff Views

#if os(macOS)
  extension NativeToolCopyButton {
    fileprivate func configurePlatformButton() {
      cell = AccessibleCell()
      isBordered = false
      contentTintColor = .secondaryLabelColor
      target = self
      action = #selector(copySource)
      applyLabelMode()
    }

    fileprivate func applyLabelMode() {
      imagePosition = showsLabel ? .imageLeading : .imageOnly
      imageHugsTitle = showsLabel
    }

    fileprivate func updateToolTip(_ label: String) { toolTip = label }

    fileprivate func applyCopiedAppearance(symbol: String, label: String) {
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      if showsLabel { title = label }
    }
  }

  private typealias ToolDiffLines = MacToolDiffLines

  final class MacToolDiffLines: InnerScrollView {
    private let document = ToolDiffDocument()
    private let text: NSTextView
    private var wraps = false
    private let inset = CGSize(width: Theme.Spacing.medium, height: Theme.Spacing.small)

    init() {
      text = NSTextView(frame: .zero, textContainer: document.container)
      super.init(frame: .zero)
      drawsBackground = false
      contentView.drawsBackground = false
      hasHorizontalScroller = true
      hasVerticalScroller = false
      autohidesScrollers = true
      verticalScrollElasticity = .none
      text.drawsBackground = false
      text.isEditable = false
      text.isSelectable = true
      text.isRichText = false
      text.isHorizontallyResizable = false
      text.isVerticallyResizable = false
      // AppKit clips TextKit drawing to the text container. Put the inset inside it so the full line can be tinted.
      document.container.lineFragmentPadding = inset.width
      text.textContainerInset = CGSize(width: 0, height: inset.height)
      text.identify("transcript-diff-lines")
      documentView = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ lines: ArraySlice<DiffSummary.Line>, font: NativeFont, wraps: Bool,
      in environment: NativeViewContext
    ) {
      let changed = document.show(
        lines, font: font, in: environment, selection: text.selectedRange()
      ) { [text] range in
        if text.selectedRange() != range { text.setSelectedRange(range) }
      }
      guard changed || self.wraps != wraps else { return }
      self.wraps = wraps
      hasHorizontalScroller = !wraps
      needsLayout = true
      text.needsDisplay = true
    }

    func size(fitting proposed: CGFloat?) -> CGSize {
      let width = proposed.flatMap { $0.isFinite ? max(0, $0) : nil }
      let measured = glyphs(at: width)
      let naturalWidth = measured.width
      let offered = width ?? naturalWidth
      let legacy = !wraps && scrollerStyle == .legacy && naturalWidth > offered + 0.5
      let scrollerHeight =
        legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
      if wraps, width != contentView.bounds.width { needsLayout = true }
      return CGSize(width: offered, height: measured.height + 2 * inset.height + scrollerHeight)
    }

    private func glyphs(at width: CGFloat?) -> CGSize {
      document.measure(wrappingAt: wraps ? width : nil)
    }

    override func layout() {
      super.layout()
      let viewport = contentView.bounds.size
      guard viewport.width > 0 else { return }
      let measured = glyphs(at: viewport.width)
      let width = wraps ? viewport.width : max(viewport.width, measured.width)
      let size = CGSize(width: width, height: measured.height + 2 * inset.height)
      document.setDrawingWidth(width, horizontalInset: 0)
      if text.frame.size != size { text.setFrameSize(size) }
    }
  }
#else
  extension NativeToolCopyButton {
    fileprivate func configurePlatformButton() {
      tintColor = .secondaryLabel
      addTarget(self, action: #selector(copySource), for: .primaryActionTriggered)
    }

    fileprivate func applyLabelMode() {}
    fileprivate func updateToolTip(_ label: String) {}

    fileprivate func applyCopiedAppearance(symbol: String, label: String) {
      setImage(UIImage(systemName: symbol), for: .normal)
    }
  }

  private typealias ToolDiffLines = MobileToolDiffView

  final class MobileToolDiffView: UIScrollView {
    private let document: ToolDiffDocument
    private let text: UITextView
    private var wraps = false
    private var paintedSize: CGSize?
    private var paintedScale: CGFloat = 0
    private var strips: [CALayer] = []
    private let inset = UIEdgeInsets(
      top: Theme.Spacing.small, left: Theme.Spacing.medium,
      bottom: Theme.Spacing.small, right: Theme.Spacing.medium)

    init() {
      let document = ToolDiffDocument()
      self.document = document
      text = UITextView(frame: .zero, textContainer: document.container)
      super.init(frame: .zero)
      contentInsetAdjustmentBehavior = .never
      showsVerticalScrollIndicator = false
      isDirectionalLockEnabled = true
      text.backgroundColor = .clear
      text.isEditable = false
      text.isSelectable = true
      text.isScrollEnabled = false
      text.textContainerInset = inset
      document.container.widthTracksTextView = false
      document.container.heightTracksTextView = false
      addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ lines: ArraySlice<DiffSummary.Line>, font: NativeFont, wraps: Bool,
      in environment: NativeViewContext
    ) {
      let changed = document.show(
        lines, font: font, in: environment, selection: text.selectedRange
      ) { [text] range in
        if text.selectedRange != range { text.selectedRange = range }
      }
      guard changed || self.wraps != wraps else { return }
      self.wraps = wraps
      paintedSize = nil
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    func size(fitting width: CGFloat?) -> CGSize {
      let offered = width.flatMap { $0.isFinite ? max(0, $0) : nil }
      let content = contentSize(fitting: offered)
      return CGSize(width: offered ?? content.width, height: content.height)
    }

    private func contentSize(fitting width: CGFloat?) -> CGSize {
      let padding = inset.left + inset.right
      let glyphs = document.measure(wrappingAt: wraps ? width.map { max(1, $0 - padding) } : nil)
      return CGSize(width: glyphs.width + padding, height: glyphs.height + inset.top + inset.bottom)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let size = contentSize(fitting: bounds.width)
      let width = wraps ? bounds.width : max(size.width, bounds.width)
      let frame = CGRect(x: 0, y: 0, width: width, height: size.height)
      updateFills(size: frame.size)
      if text.frame != frame { text.frame = frame }
      if contentSize != frame.size { contentSize = frame.size }
    }

    // Each texture is one pixel wide. Revealing a distant line only composites its cached color.
    private func updateFills(size: CGSize) {
      guard size.width > 0 else { return }
      let scale = max(1, traitCollection.displayScale)
      let geometry = CGSize(width: wraps ? size.width : 0, height: size.height)
      if paintedSize == geometry && paintedScale == scale {
        for strip in strips where strip.frame.width != size.width {
          strip.frame.size.width = size.width
        }
        return
      }
      paintedSize = geometry
      paintedScale = scale
      let format = UIGraphicsImageRendererFormat()
      format.scale = scale
      format.opaque = false
      let pixels = Int(ceil(size.height * scale))
      var count = 0
      for start in stride(from: 0, to: pixels, by: 4096) {
        let top = CGFloat(start) / scale
        let height = CGFloat(min(pixels - start, 4096)) / scale
        let area = CGRect(x: 0, y: top - inset.top, width: size.width, height: height)
        let textureSize = CGSize(width: 1 / scale, height: height)
        let image = UIGraphicsImageRenderer(size: textureSize, format: format).image { context in
          document.enumerateFills(in: area) { line, color in
            color.setFill()
            context.fill(
              CGRect(x: 0, y: line.minY - area.minY, width: textureSize.width, height: line.height))
          }
        }
        let strip: CALayer
        if count < strips.count {
          strip = strips[count]
        } else {
          strip = CALayer()
          strip.magnificationFilter = .nearest
          strip.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
          layer.insertSublayer(strip, below: text.layer)
          strips.append(strip)
        }
        strip.contents = image.cgImage
        strip.frame = CGRect(x: 0, y: top, width: size.width, height: height)
        count += 1
      }
      while strips.count > count { strips.removeLast().removeFromSuperlayer() }
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
      if recognizer === panGestureRecognizer {
        let velocity = panGestureRecognizer.velocity(in: self)
        if wraps || contentSize.width <= bounds.width || abs(velocity.y) > abs(velocity.x) {
          return false
        }
      }
      return super.gestureRecognizerShouldBegin(recognizer)
    }
  }
#endif
