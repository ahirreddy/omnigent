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
        #if os(macOS)
          height = layout.defaultLineHeight(for: appearance.font)
        #else
          height = appearance.font.lineHeight
        #endif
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

// MARK: - MacToolDiffPanel

#if os(macOS)
  /// A selectable patch and its controls, shared by tool rows and change previews.
  final class MacToolDiffPanel: NSView {
    private let files = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let copyPatch = MacToolCopyButton()
    private let lines = MacToolDiffLines()
    private let remaining = NSTextField(wrappingLabelWithString: "")
    private let expand = MacPressButton(title: "", target: nil, action: nil)
    private var model: DiffView?
    private var rightToLeft = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      files.lineBreakMode = .byTruncatingMiddle
      counts.lineBreakMode = .byTruncatingTail
      copyPatch.cell?.setAccessibilityIdentifier("copy-diff")
      expand.cell = MacPressButton.AccessibleCell()
      expand.cell?.setAccessibilityIdentifier("preview-show-all")
      expand.isBordered = false
      expand.bezelStyle = .inline
      expand.target = self
      expand.action = #selector(showAll)
      remaining.textColor = .secondaryLabelColor
      expand.contentTintColor = .secondaryLabelColor
      for view in [files, counts, copyPatch, lines, remaining, expand] as [NSView] {
        addSubview(view)
      }
      wantsLayer = true
      layer?.cornerRadius = Theme.Radius.medium
      layer?.masksToBounds = true
      layer?.borderWidth = 1
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }

    func show(_ card: DiffView, environment: NativeViewContext) {
      model = card
      rightToLeft = environment.layoutDirection == .rightToLeft
      files.stringValue = card.fileNames
      files.toolTip = card.diff.files.joined(separator: "\n")
      files.alignment = rightToLeft ? .right : .left
      files.font =
        Theme.Typography.section
      layer?.backgroundColor = Theme.codeBackground.resolved(in: environment).cgColor
      layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
      showCounts(card.diff, environment: environment)
      copyPatch.show(label: String(localized: "Copy diff"), enabled: environment.isEnabled) {
        card.patchText
      }
      lines.show(
        card.diff.lines.prefix(card.maxLines), font: card.codeFont, wraps: card.wrapsLines,
        environment: environment)
      let hidden = card.diff.lines.count - card.maxLines
      remaining.isHidden = hidden <= 0 || card.showAll != nil
      expand.isHidden = hidden <= 0 || card.showAll == nil
      let caption = environment.font(.caption1)
      if !remaining.isHidden {
        remaining.font = caption
        remaining.alignment = rightToLeft ? .right : .left
        remaining.stringValue = String(localized: "\(hidden) more lines")
      }
      if !expand.isHidden {
        expand.font = caption
        expand.isEnabled = environment.isEnabled
        expand.title = ShowAllButton.title(hidden)
      }
      needsLayout = true
    }

    private func showCounts(_ diff: DiffSummary, environment: NativeViewContext) {
      let font =
        NSFont.monospacedDigitSystemFont(
          ofSize: environment.font(.caption1).pointSize, weight: .medium)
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
      counts.attributedStringValue = value
      counts.setAccessibilityLabel(
        String(localized: "\(diff.added) lines added, \(diff.removed) removed"))
    }

    @objc private func showAll() { model?.showAll?() }

    private var headerHeight: CGFloat {
      ceil(
        max(
          files.intrinsicContentSize.height, counts.intrinsicContentSize.height,
          Theme.Control.target) + 2 * Theme.Spacing.extraSmall)
    }

    private func footerHeight(for width: CGFloat) -> CGFloat {
      if !expand.isHidden { return expand.intrinsicContentSize.height + Theme.Spacing.small }
      if !remaining.isHidden {
        return MacToolDetailStyle.height(remaining, width: max(0, width - 2 * Theme.Spacing.small))
          + 2 * Theme.Spacing.small
      }
      return 0
    }

    var naturalWidth: CGFloat {
      let gap = Theme.Spacing.small
      let header =
        Theme.Spacing.medium + files.intrinsicContentSize.width + 3 * gap
        + max(0, counts.intrinsicContentSize.width) + Theme.Control.target
      let footer: CGFloat
      if !expand.isHidden {
        footer = 2 * Theme.Spacing.medium + expand.intrinsicContentSize.width
      } else if !remaining.isHidden {
        footer = 2 * gap + remaining.intrinsicContentSize.width
      } else {
        footer = 0
      }
      return ceil(max(header, footer, lines.size(fitting: nil).width))
    }

    func height(for width: CGFloat) -> CGFloat {
      ceil(headerHeight + 1 + lines.size(fitting: width).height + footerHeight(for: width))
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      let header = headerHeight
      let target = min(width, Theme.Control.target)
      let gap = Theme.Spacing.small
      func frame(_ leading: CGFloat, _ top: CGFloat, _ itemWidth: CGFloat, _ height: CGFloat)
        -> CGRect
      {
        CGRect(
          x: rightToLeft ? width - leading - itemWidth : leading, y: top, width: itemWidth,
          height: height)
      }
      let copyLeading = max(0, width - gap - target)
      copyPatch.frame = frame(copyLeading, (header - target) / 2, target, target)
      let digitSize = counts.intrinsicContentSize
      let countWidth = min(max(0, digitSize.width), max(0, copyLeading - 2 * gap))
      let countX = max(0, copyLeading - gap - countWidth)
      counts.frame = frame(countX, (header - digitSize.height) / 2, countWidth, digitSize.height)
      let labelHeight = files.intrinsicContentSize.height
      let left = min(width, Theme.Spacing.medium)
      files.frame = frame(
        left, (header - labelHeight) / 2, max(0, countX - gap - left), labelHeight)
      let footer = footerHeight(for: width)
      lines.frame = CGRect(
        x: 0, y: header + 1, width: width, height: max(0, bounds.height - header - 1 - footer))
      if !remaining.isHidden {
        remaining.frame = frame(
          gap, lines.frame.maxY + gap, max(0, width - 2 * gap), footer - 2 * gap)
      }
      if !expand.isHidden {
        expand.frame = frame(
          left, lines.frame.maxY, min(max(0, width - 2 * left), expand.intrinsicContentSize.width),
          footer - gap)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      NSColor.separatorColor.withAlphaComponent(0.6).setFill()
      CGRect(x: 0, y: headerHeight, width: bounds.width, height: 1).fill()
    }
  }
#endif

// MARK: - MacToolDiffLines

#if os(macOS)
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
      text.setAccessibilityIdentifier("transcript-diff-lines")
      documentView = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ lines: ArraySlice<DiffSummary.Line>, font: NativeFont, wraps: Bool,
      environment: NativeViewContext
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
#endif

// MARK: - MacToolCopyButton

#if os(macOS)
  /// Copies the current section, including content outside a folded preview.
  final class MacToolCopyButton: MacPressButton {
    private let showsLabel: Bool
    private var copyLabel = ""
    private var source: (() -> String)?
    private var reset: Task<Void, Never>?

    init(showsLabel: Bool = false) {
      self.showsLabel = showsLabel
      super.init(frame: .zero)
      cell = AccessibleCell()
      isBordered = false
      imagePosition = showsLabel ? .imageLeading : .imageOnly
      imageHugsTitle = showsLabel
      contentTintColor = .secondaryLabelColor
      target = self
      action = #selector(copySource)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(label: String, enabled: Bool, source: @escaping () -> String) {
      self.source = source
      isEnabled = enabled
      if copyLabel != label {
        copyLabel = label
        toolTip = label
        reset?.cancel()
        setCopied(false)
      }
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
      image = NSImage(
        systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: nil)
      let label = copied ? String(localized: "Copied") : copyLabel
      if showsLabel { title = label }
      setAccessibilityLabel(label)
    }
  }
#endif

// MARK: - MobileToolDiffPanel

#if os(iOS)
  /// A selectable patch with its filename, counts, copy action and folded tail.
  final class MobileToolDiffPanel: UIView {
    private let files = UILabel()
    private let counts = UILabel()
    private let copyPatch = MobileToolCopyButton(type: .system)
    private let lines = MobileToolDiffView()
    private let rule = UIView()
    private let remaining = UILabel()
    private let expand = TouchPrimaryActionButton(type: .system)
    private let help = UIToolTipInteraction()
    private var card: DiffView?
    private var mirrored = false
    private var pixel: CGFloat = 1

    override init(frame: CGRect) {
      super.init(frame: frame)
      clipsToBounds = true
      layer.cornerRadius = Theme.Radius.medium
      layer.cornerCurve = .continuous
      files.lineBreakMode = .byTruncatingMiddle
      files.addInteraction(help)
      counts.isAccessibilityElement = true
      remaining.numberOfLines = 0
      remaining.textColor = .secondaryLabel
      expand.tintColor = .secondaryLabel
      expand.accessibilityIdentifier = "preview-show-all"
      expand.addTarget(self, action: #selector(showAll), for: .primaryActionTriggered)
      copyPatch.accessibilityIdentifier = "copy-diff"
      accessibilityContainerType = .semanticGroup
      for view in [files, counts, copyPatch, lines, rule, remaining, expand] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: DiffView, in environment: NativeViewContext) {
      let patchChanged = card?.diff != next.diff
      card = next
      mirrored = environment.layoutDirection == .rightToLeft
      pixel = 1 / max(1, environment.displayScale)
      let context = environment
      files.font = Theme.Typography.section
      files.textAlignment = mirrored ? .right : .left
      files.text = next.fileNames
      help.defaultToolTip = next.diff.files.joined(separator: "\n")
      copyPatch.show(
        label: String(localized: "Copy diff", locale: environment.locale),
        sourceChanged: patchChanged
      ) { next.patchText }
      copyPatch.isEnabled = environment.isEnabled
      configureCounts(next.diff, in: environment)
      lines.show(
        next.diff.lines.prefix(next.maxLines), font: next.codeFont, wraps: next.wrapsLines,
        in: environment)
      let hidden = next.diff.lines.count - next.maxLines
      remaining.isHidden = hidden <= 0 || next.showAll != nil
      expand.isHidden = hidden <= 0 || next.showAll == nil
      remaining.font = context.font(.caption1)
      remaining.textAlignment = mirrored ? .right : .left
      if !remaining.isHidden {
        remaining.text = String(localized: "\(hidden) more lines", locale: environment.locale)
      }
      if !expand.isHidden {
        expand.titleLabel?.font = remaining.font
        expand.setTitle(ShowAllButton.title(hidden), for: .normal)
        expand.isEnabled = environment.isEnabled
      }
      backgroundColor = Theme.codeBackground.resolved(in: environment)
      layer.borderWidth = pixel
      let border = UIColor.separator.withAlphaComponent(0.6)
      layer.borderColor = border.cgColor
      rule.backgroundColor = border
      accessibilityElements = [files, counts, copyPatch, lines, remaining, expand].filter {
        !$0.isHidden
      }
      setNeedsLayout()
    }

    private func configureCounts(_ diff: DiffSummary, in environment: NativeViewContext) {
      let font =
        UIFont.monospacedDigitSystemFont(
          ofSize: environment.font(.caption1).pointSize, weight: .medium)
      let value = NSMutableAttributedString(string: "")
      for (count, sign, tint) in [
        (diff.added, "+", ThemeColor.diffAdded), (diff.removed, "−", ThemeColor.diffRemoved),
      ] where count > 0 {
        let prefix = value.length == 0 ? "" : " "
        let color = tint.resolve(in: environment)
        value.append(
          NSAttributedString(
            string: "\(prefix)\(sign)\(count)", attributes: [.font: font, .foregroundColor: color]))
      }
      counts.attributedText = value
      counts.accessibilityLabel = String(
        localized: "\(diff.added) lines added, \(diff.removed) removed", locale: environment.locale)
    }

    @objc private func showAll() { card?.showAll?() }

    func size(fitting proposal: CGFloat?) -> CGSize {
      let doc = lines.size(fitting: proposal)
      let width =
        proposal
        ?? max(
          doc.width,
          files.intrinsicContentSize.width + counts.intrinsicContentSize.width
            + Theme.Control.target + 2 * Theme.Spacing.medium)
      return CGSize(width: width, height: headerHeight + pixel + doc.height + footerHeight(width))
    }

    private var headerHeight: CGFloat {
      ceil(max(Theme.Control.target, files.font.lineHeight, counts.intrinsicContentSize.height)) + 2
        * Theme.Spacing.extraSmall
    }

    private func footerHeight(_ width: CGFloat) -> CGFloat {
      if !remaining.isHidden {
        return ceil(
          remaining.sizeThatFits(
            CGSize(width: max(1, width - 2 * Theme.Spacing.small), height: .greatestFiniteMagnitude)
          ).height) + 2 * Theme.Spacing.small
      }
      return expand.isHidden
        ? 0 : ceil(expand.titleLabel?.font.lineHeight ?? 0) + Theme.Spacing.small
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = bounds.width
      let header = headerHeight
      let gap = Theme.Spacing.small
      let actionSize = min(Theme.Control.target, max(0, width - gap))
      func frame(_ leading: CGFloat, _ top: CGFloat, _ itemWidth: CGFloat, _ itemHeight: CGFloat)
        -> CGRect
      {
        CGRect(
          x: mirrored ? width - leading - itemWidth : leading, y: top, width: itemWidth,
          height: itemHeight)
      }
      let copyX = max(0, width - gap - actionSize)
      copyPatch.frame = frame(copyX, (header - actionSize) / 2, actionSize, actionSize)
      let countWidth = min(ceil(counts.intrinsicContentSize.width), max(0, copyX - gap))
      let countX = max(0, copyX - gap - countWidth)
      counts.frame = frame(countX, 0, countWidth, header)
      let leading = min(width, Theme.Spacing.medium)
      files.frame = frame(leading, 0, max(0, countX - gap - leading), header)
      rule.frame = CGRect(x: 0, y: header, width: width, height: pixel)
      let footer = footerHeight(width)
      lines.frame = CGRect(
        x: 0, y: header + pixel, width: width,
        height: max(0, bounds.height - header - pixel - footer))
      if !remaining.isHidden {
        remaining.frame = frame(
          gap, lines.frame.maxY + gap, max(0, width - 2 * gap), max(0, footer - 2 * gap))
      }
      if !expand.isHidden {
        expand.frame = frame(
          leading, lines.frame.maxY,
          min(
            max(0, width - 2 * leading), ceil(expand.titleLabel?.intrinsicContentSize.width ?? 0)),
          max(0, footer - gap))
      }
    }
  }
#endif

// MARK: - MobileToolDiffLines

#if os(iOS)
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
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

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

// MARK: - MobileToolCopyButton

#if os(iOS)
  /// Copies the current raw tool section, including lines outside a folded preview.
  final class MobileToolCopyButton: TouchPrimaryActionButton {
    private var label = ""
    private var source: (() -> String)?
    private var confirmation: Task<Void, Never>?

    override init(frame: CGRect) {
      super.init(frame: frame)
      tintColor = .secondaryLabel
      addTarget(self, action: #selector(copySource), for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(label: String, sourceChanged: Bool, source: @escaping () -> String) {
      self.source = source
      if self.label != label || sourceChanged {
        self.label = label
        confirmation?.cancel()
        showCopied(false)
      }
    }

    @objc private func copySource() {
      guard let source else { return }
      Pasteboard.copy(source())
      showCopied(true)
      confirmation?.cancel()
      confirmation = Task { [weak self] in
        do { try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5))) } catch { return }
        self?.showCopied(false)
      }
    }

    private func showCopied(_ copied: Bool) {
      accessibilityLabel = copied ? String(localized: "Copied") : label
      setImage(UIImage(systemName: copied ? "checkmark" : "doc.on.doc"), for: .normal)
    }
  }
#endif
