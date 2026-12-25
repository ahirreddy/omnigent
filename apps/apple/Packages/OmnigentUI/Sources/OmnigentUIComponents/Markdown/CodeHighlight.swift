import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
  typealias MacCodeBlock = NativeCodeBlock
#else
  import UIKit
  typealias MobileBoundedCodeBlock = NativeCodeBlock
#endif
nonisolated enum CodeLanguageName {
  static func label(for language: String?) -> String {
    guard let name = CodeHighlighting.fenceName(language) else { return "Code" }
    return known[name]
      ?? language?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name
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
nonisolated enum CodeToken: Hashable, Sendable {
  case syntax(SyntaxToken)
  case inserted, deleted, header
}
nonisolated struct CodeSpan: Hashable, Sendable {
  var token: CodeToken
  var range: Range<Int>
}
nonisolated enum CodeHighlighting {
  static func exceedsLineCap(_ code: String, maxLines: Int) -> Bool {
    let limit = max(1, maxLines)
    return code.utf8.lazy.filter { $0 == 10 }.prefix(limit).count == limit
  }
  static func fenceName(_ language: String?) -> String? {
    language?.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() }
  }
  static func supports(_ language: String?) -> Bool {
    guard let name = fenceName(language) else { return false }
    return name == "diff" || name == "patch" || SyntaxLanguage(fenceName: name) != nil
  }
  static func spans(_ code: String, language: String?) -> [CodeSpan] {
    guard let name = fenceName(language) else { return [] }
    if name == "diff" || name == "patch" { return diffSpans(code) }
    guard let syntax = SyntaxLanguage(fenceName: name) else { return [] }
    return SyntaxHighlighter(language: syntax).spans(inText: code).map {
      CodeSpan(token: .syntax($0.token), range: $0.range)
    }
  }
  private static func diffSpans(_ code: String) -> [CodeSpan] {
    var spans: [CodeSpan] = []
    var offset = 0
    for line in code.split(separator: "\n", omittingEmptySubsequences: false) {
      let length = line.utf16.count
      let token: CodeToken? =
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("@@")
          || line.hasPrefix("diff ") || line.hasPrefix("index ")
        { .header } else if line.hasPrefix("+") { .inserted } else if line.hasPrefix("-") {
          .deleted
        } else { nil }
      if let token, length > 0 {
        spans.append(.init(token: token, range: offset..<offset + length))
      }
      offset += length + 1
    }
    return spans
  }
  @MainActor static func attributed(_ code: String, spans: [CodeSpan], scheme: InterfaceScheme)
    -> AttributedString
  { attributed(code, spans: spans) { color($0, scheme: scheme) } }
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
      (position, offset) = (end, span.range.upperBound)
    }
    result.append(AttributedString(code[position...]))
    return result
  }
  @MainActor static func color(_ token: CodeToken, scheme: InterfaceScheme) -> NativeColor {
    let dark = scheme == .dark
    return switch token {
    case .syntax(let syntax): WorkspaceTheme.tokenColor(syntax, scheme)
    case .inserted: dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light
    case .deleted: dark ? StatusColors.diffRemoved.dark : StatusColors.diffRemoved.light
    case .header: dark ? StatusColors.info.dark : StatusColors.info.light
    }
  }
}
@MainActor
final class CodeHighlightCache {
  static let shared = CodeHighlightCache(limit: 256)
  private struct Key: Hashable {
    var code: String
    var language: String?
    var dark: Bool
  }
  private var entries: BoundedCache<Key, AttributedString>
  init(limit: Int) { entries = BoundedCache(limit: limit) }
  func attributed(_ code: String, language: String?, scheme: InterfaceScheme) -> AttributedString? {
    CodeHighlighting.supports(language)
      ? entries.value(for: Key(code: code, language: language, dark: scheme == .dark)) {
        CodeHighlighting.attributed(
          code, spans: CodeSpanCache.shared.spans(code, language: language), scheme: scheme)
      } : nil
  }
}
extension MessageTextPalette {
  func updateCodeStorage(
    _ storage: NSTextStorage, code: String, keepsPrefix: Bool, language: String?,
    previousLanguage: String?, isOpen: Bool, wasOpen: Bool, restyle: Bool
  ) {
    if keepsPrefix, !restyle, previousLanguage == language, wasOpen == isOpen,
      isOpen || !CodeHighlighting.supports(previousLanguage), storage.length > 0
    {
      let start = String.Index(utf16Offset: storage.length, in: code)
      let attributes = unsafe storage.attributes(at: storage.length - 1, effectiveRange: nil)
      storage.append(
        NSAttributedString(string: String(code.unicodeScalars[start...]), attributes: attributes))
      return
    }
    let formatted = highlighted(code, language: language, plain: isOpen)
    let paragraph = NSMutableParagraphStyle()
    (paragraph.minimumLineHeight, paragraph.maximumLineHeight) = (
      style.ramp.codeLineHeight, style.ramp.codeLineHeight
    )
    formatted.addAttribute(
      .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: formatted.length))
    storage.setAttributedString(formatted)
  }
}
struct NativeCodeBlock: NativeControlConfiguration {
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
    #if os(iOS)
      view.semanticContentAttribute =
        context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
    #endif
    view.show(
      self, style: MessageTextStyle(environment: context.environment, code: codeFont),
      isEnabled: context.environment.isEnabled, direction: context.environment.layoutDirection)
  }
  func measure(_ proposal: ControlSizeLimit, control view: Panel, context: Context) -> CGSize? {
    if let width = proposal.width, width.isFinite {
      return CGSize(width: width, height: view.height(for: width))
    }
    #if os(macOS)
      guard maxLines == nil else { return nil }
      let width = view.preferredWidth
      return CGSize(width: width, height: view.height(for: width))
    #else
      return nil
    #endif
  }
  final class Panel: NativeView {
    private static let inset = Theme.Spacing.large
    private static let headerHeight = MessageTextMetrics.codeHeaderHeight
    private var palette: MessageTextPalette?
    private var code: String?
    private var language: String?
    private var plain = false
    private var wraps = true
    private var maxHeight: CGFloat?
    private var fillsViewport = false
    private var header: MessageCodeHeaderView?
    #if os(macOS)
      let scroll = InnerScrollView()
      let textView: NSTextView
      private let storage = NSTextStorage()
      private let engine = NSLayoutManager()
      private let container = NSTextContainer()
      private var measuredSize: CGSize?
      private var measuredWidth: CGFloat?
      private var naturalWidth: CGFloat?
      override var isFlipped: Bool { true }
      override init(frame: CGRect) {
        storage.addLayoutManager(engine)
        engine.addTextContainer(container)
        (
          container.lineFragmentPadding, container.widthTracksTextView,
          container.heightTracksTextView
        ) =
          (0, false, false)
        textView = NSTextView(frame: .zero, textContainer: container)
        super.init(frame: frame)
        (
          textView.isEditable, textView.isSelectable, textView.drawsBackground,
          textView.isHorizontallyResizable, textView.isVerticallyResizable
        ) = (false, true, false, false, false)
        textView.textContainerInset = CGSize(width: Self.inset, height: Self.inset)
        textView.configureAccessibility(label: String(localized: "Code"))
        (scroll.drawsBackground, scroll.autohidesScrollers, scroll.documentView) = (
          false, true, textView
        )
        addSubview(scroll)
        wantsLayer = true
        layer?.masksToBounds = true
        configureAccessibility(role: .group, isElement: true)
      }
    #else
      let text = UITextView(usingTextLayoutManager: false)
      let sideways = UIScrollView()
      private let rule = UIView()
      private var unwrappedWidth: CGFloat?
      private var measurement: CGSize?
      private var changeWrap: (Bool) -> Void = { _ in }
      override init(frame: CGRect) {
        super.init(frame: frame)
        (
          text.isEditable, text.isSelectable, text.backgroundColor,
          text.alwaysBounceVertical, text.contentInsetAdjustmentBehavior
        ) = (false, true, .clear, false, .never)
        text.textContainer.lineFragmentPadding = 0
        text.textContainerInset = UIEdgeInsets(
          top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
        text.configureAccessibility(id: "markdown.code.text", label: String(localized: "Code"))
        (
          sideways.contentInsetAdjustmentBehavior, sideways.isDirectionalLockEnabled,
          sideways.showsVerticalScrollIndicator
        ) = (.never, true, false)
        sideways.addSubview(text)
        addSubview(sideways)
        addSubview(rule)
        (accessibilityContainerType, clipsToBounds) = (.semanticGroup, true)
      }
    #endif
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    func show(
      _ block: NativeCodeBlock, style: MessageTextStyle,
      isEnabled: Bool = true, direction: InterfaceDirection = .leftToRight
    ) {
      let restyle = palette?.style != style
      if restyle {
        let colors = MessageTextPalette(style)
        palette = colors
        setSurface(
          background: colors.codeSurface, border: colors.border, borderWidth: 1,
          cornerRadius: Theme.Radius.large, continuous: false)
        #if os(macOS)
          let lineHeight = style.ramp.codeLineHeight
          let glyph = MessageTextBuilder.glyphHeight(
            colors.codeFont, lineHeight: lineHeight, scale: style.scale)
          textView.textContainerInset = CGSize(
            width: Self.inset, height: max(0, Self.inset - (lineHeight - glyph)))
          header?.removeFromSuperview()
          let controls = MessageCodeHeaderView(
            language: block.language, code: block.code, palette: colors, showsLanguage: true)
          controls.setSurface(background: colors.hover)
          addSubview(controls)
          header = controls
        #else
          rule.backgroundColor = colors.border
          if let header {
            header.apply(colors)
          } else {
            let buttons = MessageTextCodeControls(
              code: block.code, language: block.language, palette: colors, showsLanguage: true,
              unwrap: {})
            addSubview(buttons)
            header = buttons
            accessibilityElements =
              ([
                buttons.languageLabel, buttons.wrapButton, buttons.downloadButton,
                buttons.copyButton,
                text,
              ] as [Any?]).compactMap { $0 }
          }
        #endif
      }
      let changed = code?.utf8.elementsEqual(block.code.utf8) != true || language != block.language
      if changed {
        configureAccessibility(
          label: String(localized: "Code block, \(CodeLanguageName.label(for: block.language))"))
        header?.setContent(code: block.code, language: block.language)
      }
      if restyle || changed || plain != block.isOpen, let palette {
        let keepsPrefix = code.map { block.code.utf8.starts(with: $0.utf8) } ?? false
        #if os(macOS)
          let ranges = keepsPrefix ? textView.selectedRanges : [NSValue(range: NSRange())]
          palette.updateCodeStorage(
            storage, code: block.code, keepsPrefix: keepsPrefix, language: block.language,
            previousLanguage: language, isOpen: block.isOpen, wasOpen: plain, restyle: restyle)
          if textView.selectedRanges != ranges { textView.selectedRanges = ranges }
          (measuredSize, naturalWidth) = (nil, nil)
        #else
          let selection = keepsPrefix ? text.selectedRange : NSRange(location: 0, length: 0)
          let offset = keepsPrefix ? text.contentOffset : .zero
          palette.updateCodeStorage(
            text.textStorage, code: block.code, keepsPrefix: keepsPrefix, language: block.language,
            previousLanguage: language, isOpen: block.isOpen, wasOpen: plain, restyle: restyle)
          if text.selectedRange != selection { text.selectedRange = selection }
          if text.contentOffset != offset { text.setContentOffset(offset, animated: false) }
          if !keepsPrefix { sideways.contentOffset = .zero }
          (unwrappedWidth, measurement) = (nil, nil)
        #endif
      }
      (code, language, plain) = (block.code, block.language, block.isOpen)
      let limit = block.maxLines.map {
        CGFloat($0) * style.ramp.codeLineHeight + Theme.Spacing.extraLarge
      }
      if changed || maxHeight != limit {
        fillsViewport =
          block.maxLines.map { CodeHighlighting.exceedsLineCap(block.code, maxLines: $0) } ?? false
      }
      #if os(macOS)
        if let header {
          header.rightToLeft = direction == .rightToLeft
          (
            header.wrapButton.isEnabled, header.downloadButton.isEnabled,
            header.copyButton.isEnabled
          ) =
            (isEnabled, isEnabled, isEnabled)
        }
        if wraps != block.wraps || maxHeight != limit {
          (measuredSize, wraps, maxHeight) = (nil, block.wraps, limit)
          (scroll.hasVerticalScroller, scroll.hasHorizontalScroller) = (limit != nil, !wraps)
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
      #else
        changeWrap = { [binding = block.$wraps] in binding.wrappedValue = $0 }
        if restyle || wraps != block.wraps {
          wraps = block.wraps
          header?.wrapButton.show(
            wrapped: wraps, symbol: .init(pointSize: style.ramp.body)
          ) { [weak self] in self?.changeWrap($0) }
          if wraps { sideways.contentOffset = .zero }
          measurement = nil
        }
        if changed || maxHeight != limit { (maxHeight, measurement) = (limit, nil) }
        if measurement == nil {
          invalidateIntrinsicContentSize()
          setNeedsLayout()
        }
      #endif
    }
    #if os(macOS)
      override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        palette?.border.setFill()
        NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: 1).fill()
      }
      private func documentSize(wrappingAt width: CGFloat?) -> CGSize {
        let lineWidth = width.map { max(1, $0 - 2 * Self.inset) } ?? .greatestFiniteMagnitude
        if measuredWidth == lineWidth, let measuredSize { return measuredSize }
        container.containerSize = CGSize(width: lineWidth, height: .greatestFiniteMagnitude)
        engine.ensureLayout(for: container)
        let used = engine.usedRect(for: container)
        let textHeight = max(
          palette?.style.ramp.codeLineHeight ?? 0, used.maxY, engine.extraLineFragmentUsedRect.maxY)
        var textWidth = used.maxX
        if width == nil {
          textWidth = 0
          unsafe engine.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: engine.numberOfGlyphs)
          ) { _, occupied, _, _, _ in textWidth = max(textWidth, occupied.maxX) }
        }
        let size = CGSize(
          width: ceil(textWidth) + 2 * Self.inset, height: ceil(textHeight) + 2 * Self.inset)
        (measuredWidth, measuredSize) = (lineWidth, size)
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
    #else
      private func documentWidth(for width: CGFloat) -> CGFloat {
        guard !wraps else { return width }
        let natural = unwrappedWidth ?? ceil(text.textStorage.size().width) + Self.inset * 2 + 1
        unwrappedWidth = natural
        return max(width, natural)
      }
      func height(for width: CGFloat) -> CGFloat {
        if let measurement, measurement.width == width { return measurement.height }
        let cap = maxHeight ?? .greatestFiniteMagnitude
        let body =
          fillsViewport
          ? cap
          : min(
            cap,
            ceil(
              text.sizeThatFits(
                CGSize(width: max(1, documentWidth(for: width)), height: .greatestFiniteMagnitude)
              ).height))
        let height = Self.headerHeight + 1 + body
        measurement = CGSize(width: width, height: height)
        return height
      }
      override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        header?.frame = CGRect(x: 0, y: 0, width: width, height: Self.headerHeight)
        rule.frame = CGRect(x: 0, y: Self.headerHeight, width: width, height: 1)
        let viewport = CGRect(
          x: 0, y: rule.frame.maxY, width: width, height: max(0, bounds.height - rule.frame.maxY))
        if sideways.frame != viewport { sideways.frame = viewport }
        let size = CGSize(width: documentWidth(for: width), height: viewport.height)
        if sideways.contentSize != size { sideways.contentSize = size }
        sideways.isScrollEnabled = size.width > width
        if text.frame.size != size { text.frame = CGRect(origin: .zero, size: size) }
      }
    #endif
  }
}
#if os(iOS)
  final class TouchCodeWrapButton: UIButton {
    private var setWrapped: (Bool) -> Void = { _ in }
    override init(frame: CGRect) {
      super.init(frame: frame)
      configureAccessibility(id: "markdown.code.wrap", label: "Wrap code lines")
      addAction(
        UIAction { [weak self] _ in if let self { setWrapped(!isSelected) } },
        for: .primaryActionTriggered)
    }
    required init?(coder: NSCoder) { nil }
    func show(
      wrapped: Bool, symbol: UIImage.SymbolConfiguration, setWrapped: @escaping (Bool) -> Void
    ) {
      (self.setWrapped, isSelected) = (setWrapped, wrapped)
      configureAccessibility(value: wrapped ? "On" : "Off", selected: wrapped)
      setImage(UIImage(systemName: "text.word.spacing", withConfiguration: symbol), for: .normal)
    }
  }
#endif
