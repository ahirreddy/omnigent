import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a code block's header calls its language: "Python" for a ```` ```py title=x ```` fence.
nonisolated enum CodeLanguageName {
  /// The language's name as people write it, a name this table doesn't know as the fence wrote it,
  /// and "Code" when the fence names none.
  /// - Parameter language: The fence's info string.
  /// - Returns: The header's label.
  static func label(for language: String?) -> String {
    guard let name = CodeHighlighting.fenceName(language) else { return "Code" }
    if let known = known[name] { return known }
    return language?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name
  }

  private static let known = [
    "bash": "Bash", "c": "C", "c#": "C#", "c++": "C++", "console": "Console", "cpp": "C++",
    "cs": "C#", "csharp": "C#", "css": "CSS", "diff": "Diff", "dockerfile": "Dockerfile",
    "go": "Go", "golang": "Go", "html": "HTML", "java": "Java", "javascript": "JavaScript",
    "js": "JavaScript", "json": "JSON", "jsx": "JSX", "kotlin": "Kotlin", "makefile": "Makefile",
    "markdown": "Markdown", "md": "Markdown", "patch": "Diff", "plaintext": "Text",
    "py": "Python", "python": "Python", "rb": "Ruby", "rs": "Rust", "ruby": "Ruby", "rust": "Rust",
    "scss": "SCSS", "sh": "Shell", "shell": "Shell", "sql": "SQL", "swift": "Swift", "text": "Text",
    "toml": "TOML", "ts": "TypeScript", "tsx": "TSX", "typescript": "TypeScript", "xml": "XML",
    "yaml": "YAML", "yml": "YAML", "zsh": "Zsh",
  ]
}

/// A colored class of code text in a markdown code block.
nonisolated enum CodeToken: Hashable, Sendable {
  /// A token from the shared ``SyntaxHighlighter``.
  case syntax(SyntaxToken)
  /// A diff's added line.
  case inserted
  /// A diff's removed line.
  case deleted
  /// A diff's file header or hunk header.
  case header
}

/// One colored span of a code block, in UTF-16 offsets of its code.
nonisolated struct CodeSpan: Hashable, Sendable {
  var token: CodeToken
  var range: Range<Int>
}

/// Syntax coloring for fenced code: the shared ``SyntaxHighlighter`` for the languages it knows
/// (the web uses Shiki), and added, removed and header lines for diffs.
nonisolated enum CodeHighlighting {
  /// The language a fence's info string names, lowercased: its first word.
  static func fenceName(_ language: String?) -> String? {
    language?.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() }
  }

  /// Whether `language` names something this highlighter colors.
  static func supports(_ language: String?) -> Bool {
    guard let name = fenceName(language) else { return false }
    return isDiff(name) || SyntaxLanguage(fenceName: name) != nil
  }

  /// The colored spans of `code`, or none for a language it does not know.
  static func spans(_ code: String, language: String?) -> [CodeSpan] {
    guard let name = fenceName(language) else { return [] }
    if isDiff(name) { return diffSpans(code) }
    guard let syntax = SyntaxLanguage(fenceName: name) else { return [] }
    return SyntaxHighlighter(language: syntax).spans(inText: code).map {
      CodeSpan(token: .syntax($0.token), range: $0.range)
    }
  }

  private static func isDiff(_ name: String) -> Bool { name == "diff" || name == "patch" }

  private static func diffSpans(_ code: String) -> [CodeSpan] {
    var spans: [CodeSpan] = []
    var offset = 0
    for line in code.split(separator: "\n", omittingEmptySubsequences: false) {
      let length = line.utf16.count
      let token: CodeToken? =
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@")
          || line.hasPrefix("diff ") || line.hasPrefix("index ")
        {
          .header
        } else if line.hasPrefix("+") {
          .inserted
        } else if line.hasPrefix("-") {
          .deleted
        } else {
          nil
        }
      if let token, length > 0 {
        spans.append(CodeSpan(token: token, range: offset..<offset + length))
      }
      offset += length + 1
    }
    return spans
  }

  /// `code` with `spans` colored for `scheme`.
  @MainActor static func attributed(_ code: String, spans: [CodeSpan], scheme: InterfaceScheme)
    -> AttributedString
  {
    attributed(code, spans: spans) { color($0, scheme: scheme) }
  }

  /// `code` with each span in the color `color` gives its token, built in one pass over the
  /// code. Spans come in order without overlapping; one that overlaps or runs past the end, or
  /// splits a character, is skipped.
  static func attributed(
    _ code: String, spans: [CodeSpan], color: (CodeToken) -> NativeColor
  ) -> AttributedString {
    guard !spans.isEmpty else { return AttributedString(code) }
    let utf16 = code.utf16
    var result = AttributedString()
    var position = code.startIndex
    var offset = 0
    for span in spans where span.range.lowerBound >= offset {
      guard
        let lower = utf16.index(
          position, offsetBy: span.range.lowerBound - offset, limitedBy: utf16.endIndex),
        let upper = utf16.index(lower, offsetBy: span.range.count, limitedBy: utf16.endIndex),
        let start = String.Index(lower, within: code), let end = String.Index(upper, within: code)
      else { continue }
      result.append(AttributedString(code[position..<start]))
      var piece = AttributedString(code[start..<end])
      piece.foregroundColor = color(span.token)
      result.append(piece)
      position = end
      offset = span.range.upperBound
    }
    result.append(AttributedString(code[position...]))
    return result
  }

  @MainActor private static func color(_ token: CodeToken, scheme: InterfaceScheme) -> NativeColor {
    let dark = scheme == .dark
    return switch token {
    case .syntax(let syntax): WorkspaceTheme.tokenColor(syntax, scheme)
    case .inserted: dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light
    case .deleted: dark ? StatusColors.diffRemoved.dark : StatusColors.diffRemoved.light
    case .header: dark ? StatusColors.info.dark : StatusColors.info.light
    }
  }
}

/// Highlighted code, cached by code, language and scheme so a transcript's code blocks color
/// once however often they redraw. The spans usually come tokenized already
/// (``MarkdownWarmup``), so a miss here only colors them.
@MainActor
final class CodeHighlightCache {
  static let shared = CodeHighlightCache(limit: 256)

  private struct Key: Hashable {
    var code: String
    var language: String?
    var dark: Bool
  }

  private var entries: BoundedCache<Key, AttributedString>

  init(limit: Int) {
    entries = BoundedCache(limit: limit)
  }

  /// `code` colored for `scheme`, or `nil` when the language is not highlighted.
  func attributed(_ code: String, language: String?, scheme: InterfaceScheme) -> AttributedString? {
    guard CodeHighlighting.supports(language) else { return nil }
    let key = Key(code: code, language: language, dark: scheme == .dark)
    return entries.value(for: key) {
      CodeHighlighting.attributed(
        code, spans: CodeSpanCache.shared.spans(code, language: language), scheme: scheme)
    }
  }
}

#if os(macOS)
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

#if os(iOS)
  /// A tool's code field keeps its selectable document when the result grows or wrapping changes.
  struct MobileBoundedCodeBlock: NativeControlConfiguration {
    let code: String
    let language: String?
    let maxLines: Int
    @NativeValue var wraps: Bool
    let isOpen: Bool
    let codeFont: MessageCodeFont

    typealias Control = Panel
    typealias Coordinator = Void
    func makeControl(context: Context) -> Panel { Panel() }

    func refresh(_ view: Panel, context: Context) {
      view.semanticContentAttribute =
        context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      view.show(self, style: MessageTextStyle(environment: context.environment, code: codeFont))
    }

    func measure(_ proposal: ControlSizeLimit, control uiView: Panel, context: Context) -> CGSize? {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: uiView.height(for: width))
    }

    final class Panel: UIView {
      let text = UITextView(usingTextLayoutManager: false)
      let sideways = UIScrollView()
      private let label = UILabel()
      private let header = UIView()
      private let rule = UIView()
      private var controls: MessageTextCodeControls?
      private var palette: MessageTextPalette?
      private var source: String?
      private var language: String?
      private var plain = false
      private var wraps = true
      private var limit: CGFloat = 0
      private var fillsViewport = false
      private var unwrappedWidth: CGFloat?
      private var measurement: CGSize?
      private var changeWrap: (Bool) -> Void = { _ in }
      private static let inset = Theme.Spacing.large
      private static let headerHeight = MessageTextBuilder.codeHeaderHeight

      override init(frame: CGRect) {
        super.init(frame: frame)
        text.isEditable = false
        text.isSelectable = true
        text.backgroundColor = .clear
        text.textContainer.lineFragmentPadding = 0
        text.textContainerInset = UIEdgeInsets(
          top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
        text.alwaysBounceVertical = false
        text.contentInsetAdjustmentBehavior = .never
        text.accessibilityLabel = String(localized: "Code")
        text.accessibilityIdentifier = "markdown.code.text"
        sideways.contentInsetAdjustmentBehavior = .never
        sideways.isDirectionalLockEnabled = true
        sideways.showsVerticalScrollIndicator = false
        sideways.addSubview(text)
        addSubview(sideways)
        addSubview(header)
        header.addSubview(label)
        addSubview(rule)
        label.lineBreakMode = .byTruncatingTail
        accessibilityContainerType = .semanticGroup
        clipsToBounds = true
        layer.cornerRadius = Theme.Radius.large
        layer.borderWidth = 1
      }

      required init?(coder: NSCoder) { nil }

      func show(_ block: MobileBoundedCodeBlock, style: MessageTextStyle) {
        let restyle = palette?.style != style
        if restyle { updateStyle(style, block: block) }
        let changed =
          source?.utf8.elementsEqual(block.code.utf8) != true || language != block.language
        if changed {
          controls?.setContent(code: block.code, language: block.language)
          label.text = CodeLanguageName.label(for: block.language)
          accessibilityLabel = String(
            localized: "Code block, \(CodeLanguageName.label(for: block.language))")
        }
        if changed || restyle || plain != block.isOpen, let palette {
          updateText(block, palette: palette, restyle: restyle)
          unwrappedWidth = nil
          measurement = nil
        }
        source = block.code
        language = block.language
        plain = block.isOpen
        changeWrap = { [binding = block.$wraps] in binding.wrappedValue = $0 }
        if restyle || wraps != block.wraps {
          wraps = block.wraps
          let symbol = UIImage.SymbolConfiguration(pointSize: style.ramp.body)
          controls?.wrapButton.show(wrapped: wraps, symbol: symbol) { [weak self] in
            self?.changeWrap($0)
          }
          if wraps { sideways.contentOffset = .zero }
          measurement = nil
        }
        let cap = CGFloat(block.maxLines) * style.ramp.codeLineHeight + Theme.Spacing.extraLarge
        if changed || limit != cap {
          let lines = max(1, block.maxLines)
          fillsViewport = block.code.utf8.lazy.filter { $0 == 10 }.prefix(lines).count == lines
          limit = cap
          measurement = nil
        }
        if measurement == nil {
          invalidateIntrinsicContentSize()
          setNeedsLayout()
        }
      }

      private func updateStyle(_ style: MessageTextStyle, block: MobileBoundedCodeBlock) {
        let colors = MessageTextPalette(style)
        palette = colors
        backgroundColor = colors.codeSurface
        layer.borderColor = colors.border.cgColor
        header.backgroundColor = colors.hover
        rule.backgroundColor = colors.border
        label.font = colors.sectionFont
        label.textColor = colors.secondary
        if let controls {
          controls.apply(colors)
        } else {
          let buttons = MessageTextCodeControls(
            code: block.code, language: block.language, palette: colors, unwrap: {})
          header.addSubview(buttons)
          controls = buttons
          accessibilityElements = [
            label, buttons.wrapButton, buttons.downloadButton, buttons.copyButton, text,
          ]
        }
      }

      private func updateText(
        _ block: MobileBoundedCodeBlock, palette: MessageTextPalette, restyle: Bool
      ) {
        let retainsPrefix = source.map { block.code.utf8.starts(with: $0.utf8) } ?? false
        let selection = retainsPrefix ? text.selectedRange : NSRange(location: 0, length: 0)
        let offset = retainsPrefix ? text.contentOffset : .zero
        let storage = text.textStorage
        if retainsPrefix, !restyle, plain == block.isOpen, language == block.language,
          block.isOpen || !CodeHighlighting.supports(language), storage.length > 0
        {
          let start = String.Index(utf16Offset: storage.length, in: block.code)
          let suffix = String(block.code.unicodeScalars[start...])
          let attributes = unsafe storage.attributes(at: storage.length - 1, effectiveRange: nil)
          storage.append(NSAttributedString(string: suffix, attributes: attributes))
        } else {
          let attributed = palette.highlighted(
            block.code, language: block.language, plain: block.isOpen)
          let paragraph = NSMutableParagraphStyle()
          paragraph.minimumLineHeight = palette.style.ramp.codeLineHeight
          paragraph.maximumLineHeight = palette.style.ramp.codeLineHeight
          attributed.addAttribute(
            .paragraphStyle, value: paragraph,
            range: NSRange(location: 0, length: attributed.length))
          storage.setAttributedString(attributed)
        }
        if text.selectedRange != selection { text.selectedRange = selection }
        if text.contentOffset != offset { text.setContentOffset(offset, animated: false) }
        if !retainsPrefix { sideways.contentOffset = .zero }
      }

      private func documentWidth(for width: CGFloat) -> CGFloat {
        guard !wraps else { return width }
        if unwrappedWidth == nil {
          unwrappedWidth = ceil(text.textStorage.size().width) + Self.inset * 2 + 1
        }
        return max(width, unwrappedWidth ?? width)
      }

      func height(for width: CGFloat) -> CGFloat {
        if let measurement, measurement.width == width { return measurement.height }
        let body =
          fillsViewport
          ? limit
          : min(
            limit,
            ceil(
              text.sizeThatFits(
                CGSize(
                  width: max(1, documentWidth(for: width)), height: .greatestFiniteMagnitude)
              ).height))
        let height = Self.headerHeight + 1 + body
        measurement = CGSize(width: width, height: height)
        return height
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        header.frame = CGRect(x: 0, y: 0, width: width, height: Self.headerHeight)
        if let controls {
          controls.frame = header.bounds
          controls.layoutIfNeeded()
          let leftToRight = effectiveUserInterfaceLayoutDirection != .rightToLeft
          let margin = Theme.Spacing.medium
          let start = leftToRight ? margin : controls.wrapButton.frame.maxX + Theme.Spacing.small
          let end =
            leftToRight ? controls.wrapButton.frame.minX - Theme.Spacing.small : width - margin
          label.frame = CGRect(
            x: start, y: 0, width: max(0, end - start), height: header.bounds.height)
        }
        rule.frame = CGRect(x: 0, y: header.frame.maxY, width: width, height: 1)
        let viewport = CGRect(
          x: 0, y: rule.frame.maxY, width: width, height: max(0, bounds.height - rule.frame.maxY))
        if sideways.frame != viewport { sideways.frame = viewport }
        let size = CGSize(width: documentWidth(for: width), height: viewport.height)
        if sideways.contentSize != size { sideways.contentSize = size }
        sideways.isScrollEnabled = size.width > width
        if text.frame.size != size { text.frame = CGRect(origin: .zero, size: size) }
      }
    }
  }

  /// The same wrap control in a drawn header and in a horizontally scrolling code block.
  final class TouchCodeWrapButton: UIButton {
    private var setWrapped: (Bool) -> Void = { _ in }

    override init(frame: CGRect) {
      super.init(frame: frame)
      accessibilityLabel = "Wrap code lines"
      accessibilityIdentifier = "markdown.code.wrap"
      addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          setWrapped(!isSelected)
        }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      wrapped: Bool, symbol: UIImage.SymbolConfiguration, setWrapped: @escaping (Bool) -> Void
    ) {
      self.setWrapped = setWrapped
      isSelected = wrapped
      if wrapped {
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }
      accessibilityValue = wrapped ? "On" : "Off"
      setImage(UIImage(systemName: "text.word.spacing", withConfiguration: symbol), for: .normal)
    }
  }

  struct CodeWrapControl: NativeControlConfiguration {
    @NativeValue var wraps: Bool

    typealias Coordinator = Void
    typealias Control = TouchCodeWrapButton
    func makeControl(context: Context) -> TouchCodeWrapButton {
      TouchCodeWrapButton(type: .system)
    }

    func refresh(_ button: TouchCodeWrapButton, context: Context) {
      button.tintColor = .secondaryLabel
      button.show(wrapped: wraps, symbol: .init(pointSize: context.environment.typeRamp.body)) {
        wraps = $0
      }
    }
  }
#endif
