#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A selectable code document. Tool output can cap its height and scroll vertically.
  struct MacCodeBlock: NativeControlConfiguration {
    let code: String
    let language: String?
    let maxLines: Int?
    @NativeValue var wraps: Bool
    let isOpen: Bool
    let codeFont: MessageCodeFont

    typealias Coordinator = Void
    typealias Control = Panel
    func makeControl(context: Context) -> Panel { Panel() }

    func refresh(_ view: Panel, context: Context) {
      view.show(
        self, style: MessageTextStyle(environment: context.environment, code: codeFont),
        isEnabled: context.environment.isEnabled, direction: context.environment.layoutDirection)
    }

    func measure(_ proposal: ControlSizeLimit, control view: Panel, context: Context) -> CGSize? {
      if let width = proposal.width, width.isFinite {
        return CGSize(width: width, height: view.height(for: width))
      }
      guard maxLines == nil else { return nil }
      let width = view.preferredWidth
      return CGSize(width: width, height: view.height(for: width))
    }

    final class Panel: NSView {
      let scroll = InnerScrollView()
      let textView: NSTextView
      private let storage = NSTextStorage()
      private let engine = NSLayoutManager()
      private let container = NSTextContainer()
      private var header: MessageCodeHeaderView?
      private var palette: MessageTextPalette?
      private var code: String?
      private var language: String?
      private var plain = false
      private var wraps = true
      private var maxHeight: CGFloat?
      private var fillsViewport = false
      private var measuredSize: CGSize?
      private var measuredWidth: CGFloat?
      private var naturalWidth: CGFloat?
      private static let inset = Theme.Spacing.large
      private static let headerHeight = MessageTextBuilder.codeHeaderHeight

      override var isFlipped: Bool { true }

      override init(frame: CGRect) {
        storage.addLayoutManager(engine)
        engine.addTextContainer(container)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        textView = NSTextView(frame: .zero, textContainer: container)
        super.init(frame: frame)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = false
        textView.textContainerInset = CGSize(width: Self.inset, height: Self.inset)
        textView.setAccessibilityLabel(String(localized: "Code"))
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        addSubview(scroll)
        wantsLayer = true
        layer?.cornerRadius = Theme.Radius.large
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      func show(
        _ block: MacCodeBlock, style: MessageTextStyle, isEnabled: Bool,
        direction: InterfaceDirection
      ) {
        let restyle = palette?.style != style
        if restyle { apply(style, to: block) }
        header?.rightToLeft = direction == .rightToLeft
        setControlsEnabled(isEnabled)
        let changed = code != block.code || language != block.language
        if changed {
          header?.setContent(code: block.code, language: block.language)
          setAccessibilityLabel(
            String(localized: "Code block, \(CodeLanguageName.label(for: block.language))"))
        }
        if restyle || changed || plain != block.isOpen, let palette {
          updateDocument(block, palette: palette, restyle: restyle)
          measuredSize = nil
          naturalWidth = nil
        }
        code = block.code
        language = block.language
        plain = block.isOpen
        let limit = block.maxLines.map {
          CGFloat($0) * style.ramp.codeLineHeight + Theme.Spacing.extraLarge
        }
        if changed || maxHeight != limit {
          fillsViewport =
            block.maxLines.map { maxLines in
              let lineLimit = max(1, maxLines)
              return block.code.utf8.lazy.filter { $0 == 10 }.prefix(lineLimit).count == lineLimit
            } ?? false
        }
        if wraps != block.wraps || maxHeight != limit {
          measuredSize = nil
          wraps = block.wraps
          maxHeight = limit
          scroll.hasVerticalScroller = limit != nil
          scroll.hasHorizontalScroller = !wraps
          if wraps {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: scroll.contentView.bounds.minY))
          }
        }
        header?.wrapChanged = { [binding = block.$wraps] in binding.wrappedValue = $0 }
        if header?.wrapsLines != wraps { header?.wrapsLines = wraps }
        if measuredSize == nil {
          needsLayout = true
          invalidateIntrinsicContentSize()
        }
      }

      private func apply(_ style: MessageTextStyle, to block: MacCodeBlock) {
        let colors = MessageTextPalette(style)
        palette = colors
        let lineHeight = style.ramp.codeLineHeight
        let glyphHeight = MessageTextBuilder.glyphHeight(
          colors.codeFont, lineHeight: lineHeight, scale: style.scale)
        textView.textContainerInset = CGSize(
          width: Self.inset, height: max(0, Self.inset - (lineHeight - glyphHeight)))
        header?.removeFromSuperview()
        let controls = MessageCodeHeaderView(
          language: block.language, code: block.code, palette: colors, showsLanguage: true)
        controls.wantsLayer = true
        controls.layer?.backgroundColor = colors.hover.cgColor
        addSubview(controls)
        header = controls
        layer?.backgroundColor = colors.codeSurface.cgColor
        layer?.borderColor = colors.border.cgColor
      }

      private func setControlsEnabled(_ enabled: Bool) {
        guard let header else { return }
        header.wrapButton.isEnabled = enabled
        header.downloadButton.isEnabled = enabled
        header.copyButton.isEnabled = enabled
      }

      private func updateDocument(
        _ block: MacCodeBlock, palette: MessageTextPalette, restyle: Bool
      ) {
        let keepsPrefix = code.map { block.code.utf8.starts(with: $0.utf8) } ?? false
        let ranges = keepsPrefix ? textView.selectedRanges : [NSValue(range: NSRange())]
        if keepsPrefix, !restyle, language == block.language, plain == block.isOpen,
          block.isOpen || !CodeHighlighting.supports(language), storage.length > 0
        {
          let start = String.Index(utf16Offset: storage.length, in: block.code)
          let suffix = String(block.code.unicodeScalars[start...])
          let attributes = unsafe storage.attributes(at: storage.length - 1, effectiveRange: nil)
          storage.append(NSAttributedString(string: suffix, attributes: attributes))
        } else {
          let formatted = palette.highlighted(
            block.code, language: block.language, plain: block.isOpen)
          let paragraph = NSMutableParagraphStyle()
          paragraph.minimumLineHeight = palette.style.ramp.codeLineHeight
          paragraph.maximumLineHeight = palette.style.ramp.codeLineHeight
          formatted.addAttribute(
            .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: formatted.length)
          )
          storage.setAttributedString(formatted)
        }
        if textView.selectedRanges != ranges { textView.selectedRanges = ranges }
      }

      override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        palette?.border.setFill()
        NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: 1).fill()
      }

      private func documentSize(wrappingAt width: CGFloat?) -> CGSize {
        let lineWidth = width.map { max(1, $0 - 2 * Self.inset) } ?? .greatestFiniteMagnitude
        if measuredWidth == lineWidth, let measuredSize { return measuredSize }
        container.containerSize = CGSize(width: lineWidth, height: CGFloat.greatestFiniteMagnitude)
        engine.ensureLayout(for: container)
        let used = engine.usedRect(for: container)
        let lineHeight = palette?.style.ramp.codeLineHeight ?? 0
        let textHeight = max(lineHeight, used.maxY, engine.extraLineFragmentUsedRect.maxY)
        var textWidth = used.maxX
        if width == nil {
          // For an unbounded container usedRect can include the entire line fragment beyond the glyphs.
          textWidth = 0
          unsafe engine.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: engine.numberOfGlyphs)
          ) { _, occupied, _, _, _ in
            textWidth = max(textWidth, occupied.maxX)
          }
        }
        let size = CGSize(
          width: ceil(textWidth) + 2 * Self.inset, height: ceil(textHeight) + 2 * Self.inset)
        measuredWidth = lineWidth
        measuredSize = size
        return size
      }

      var preferredWidth: CGFloat {
        let headerWidth = header?.preferredWidth ?? 0
        guard wraps else { return headerWidth }
        let width = naturalWidth ?? documentSize(wrappingAt: nil).width
        naturalWidth = width
        return max(headerWidth, width)
      }

      func height(for width: CGFloat) -> CGFloat {
        if fillsViewport, let maxHeight { return Self.headerHeight + 1 + maxHeight }
        let size = documentSize(wrappingAt: wraps ? width : nil)
        // A width proposal may be temporary. Keep the visible width for selection and drawing.
        let visibleWidth = scroll.contentSize.width
        if wraps, scroll.frame.width > 0, abs(visibleWidth - width) > 0.5 {
          _ = documentSize(wrappingAt: visibleWidth)
        }
        let horizontalBar =
          scroll.scrollerStyle == .legacy && !wraps && size.width > width
          ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return Self.headerHeight + 1
          + min(maxHeight ?? .greatestFiniteMagnitude, size.height + horizontalBar)
      }

      override func layout() {
        super.layout()
        header?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        let top = Self.headerHeight + 1
        let viewport = CGRect(
          x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
        if scroll.frame != viewport { scroll.frame = viewport }
        let width = scroll.contentSize.width
        guard width > 0 else { return }
        let content = documentSize(wrappingAt: wraps ? width : nil)
        let size = CGSize(
          width: wraps ? width : max(width, content.width),
          height: max(scroll.contentSize.height, content.height))
        if textView.frame.size != size { textView.setFrameSize(size) }
      }
    }
  }
#endif
