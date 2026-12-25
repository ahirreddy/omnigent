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
  static func entry(for language: String?) -> (label: String, ext: String)? {
    CodeHighlighting.fenceName(language).flatMap { known[$0] }
  }
  static func label(for language: String?) -> String {
    guard let name = CodeHighlighting.fenceName(language) else { return "Code" }
    return known[name]?.label
      ?? language?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name
  }
  private static let known: [String: (label: String, ext: String)] = {
    let table =
      "bash:Bash:sh c:C:c c#,cs,csharp:C#:cs c++,cpp:C++:cpp css:CSS:css console:Console:sh "
      + "diff,patch:Diff:diff dockerfile:Dockerfile:dockerfile go,golang:Go:go html:HTML:html "
      + "java:Java:java javascript,js:JavaScript:js json:JSON:json jsx:JSX:jsx kotlin:Kotlin:kt "
      + "makefile:Makefile:mk markdown,md:Markdown:md plaintext,text:Text:txt py,python:Python:py "
      + "rb,ruby:Ruby:rb rs,rust:Rust:rs scss:SCSS:scss sh,shell:Shell:sh sql:SQL:sql "
      + "swift:Swift:swift toml:TOML:toml ts,typescript:TypeScript:ts tsx:TSX:tsx xml:XML:xml "
      + "yaml,yml:YAML:yaml zsh:Zsh:sh"
    return table.split(separator: " ").reduce(into: [:]) { map, item in
      let parts = item.split(separator: ":")
      for key in parts[0].split(separator: ",") {
        map[String(key)] = (String(parts[1]), String(parts[2]))
      }
    }
  }()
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
    let cap = max(1, maxLines)
    return code.utf8.lazy.filter { $0 == 10 }.prefix(cap).count == cap
  }
  static func fenceName(_ language: String?) -> String? {
    language?.split(whereSeparator: \.isWhitespace).first?.lowercased()
  }
  static func supports(_ language: String?) -> Bool {
    fenceName(language).map {
      $0 == "diff" || $0 == "patch" || SyntaxLanguage(fenceName: $0) != nil
    } ?? false
  }
  static func spans(_ code: String, language: String?) -> [CodeSpan] {
    guard let name = fenceName(language) else { return [] }
    if name == "diff" || name == "patch" {
      var (spans, offset) = ([] as [CodeSpan], 0)
      for line in code.rawLines {
        let len = line.utf16.count
        let tok: CodeToken? =
          ["+++", "---", "@@", "diff ", "index "].contains { line.hasPrefix($0) }
          ? .header : line.hasPrefix("+") ? .inserted : line.hasPrefix("-") ? .deleted : nil
        if let tok, len > 0 { spans.append(.init(token: tok, range: offset..<offset + len)) }
        offset += len + 1
      }
      return spans
    }
    guard let syn = SyntaxLanguage(fenceName: name) else { return [] }
    return SyntaxHighlighter(language: syn).spans(inText: code).map {
      .init(token: .syntax($0.token), range: $0.range)
    }
  }
  @MainActor static func attributed(_ code: String, spans: [CodeSpan], scheme: InterfaceScheme)
    -> AStr
  { attributed(code, spans: spans) { color($0, scheme: scheme) } }
  static func attributed(_ code: String, spans: [CodeSpan], color: (CodeToken) -> NativeColor)
    -> AStr
  {
    guard !spans.isEmpty else { return AStr(code) }
    let utf16 = code.utf16
    var (res, pos, off) = (AStr(), code.startIndex, 0)
    for span in spans where span.range.lowerBound >= off {
      guard
        let low = utf16.index(
          pos, offsetBy: span.range.lowerBound - off, limitedBy: utf16.endIndex),
        let high = utf16.index(low, offsetBy: span.range.count, limitedBy: utf16.endIndex),
        let start = String.Index(low, within: code), let end = String.Index(high, within: code)
      else { continue }
      res.append(AStr(code[pos..<start]))
      var piece = AStr(code[start..<end])
      piece.foregroundColor = color(span.token)
      res.append(piece)
      (pos, off) = (end, span.range.upperBound)
    }
    res.append(AStr(code[pos...]))
    return res
  }
  @MainActor static func color(_ token: CodeToken, scheme: InterfaceScheme) -> NativeColor {
    let dark = scheme == .dark
    return switch token {
    case .syntax(let syn): WorkspaceTheme.tokenColor(syn, scheme)
    case .inserted: dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light
    case .deleted: dark ? StatusColors.diffRemoved.dark : StatusColors.diffRemoved.light
    case .header: dark ? StatusColors.info.dark : StatusColors.info.light
    }
  }
}
@MainActor final class CodeHighlightCache {
  static let shared = CodeHighlightCache(limit: 256)
  private var entries: BoundedCache<KeyTriple<String, String?, Bool>, AStr>
  init(limit: Int) { entries = .init(limit: limit) }
  func attributed(_ code: String, language: String?, scheme: InterfaceScheme) -> AStr? {
    CodeHighlighting.supports(language)
      ? entries.value(for: .init(first: code, second: language, third: scheme == .dark)) {
        CodeHighlighting.attributed(
          code, spans: CodeSpanCache.shared.spans(code, language: language), scheme: scheme)
      } : nil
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
    let env = context.environment
    #if os(iOS)
      view.applyLayoutDirection(env.isRightToLeft)
    #endif
    view.show(
      self, style: MTStyle(environment: env, code: codeFont), isEnabled: env.isEnabled,
      direction: env.layoutDirection)
  }
  func measure(_ proposal: CtrlLimit, control view: Panel, context: Context) -> CGSize? {
    if let wid = proposal.width, wid.isFinite { return cgSize(wid, view.height(for: wid)) }
    #if os(macOS)
      guard maxLines == nil else { return nil }
      let wid = view.preferredWidth
      return cgSize(wid, view.height(for: wid))
    #else
      return nil
    #endif
  }
  final class Panel: NativeLayoutView {
    private static let (inset, headerH) = (Gap.large, MTMetrics.codeHeaderHeight)
    private let rule = NativeView(frame: .zero)
    private var (palette, maxHeight) = (nil as MTPalette?, nil as CGFloat?)
    private var (header, code, language) = (nil as CodeHdr?, nil as String?, nil as String?)
    private var (plain, wraps, fillsViewport) = (false, true, false)
    #if os(macOS)
      let scroll = InnerScrollView()
      let textView: NSTextView
      private let (storage, engine) = (NSTextStorage(), NSLayoutManager())
      private let container = NSTextContainer()
      private var (measuredSize, measuredWidth) = (nil as CGSize?, nil as CGFloat?)
      private var naturalWidth: CGFloat?
      private var codeStorage: NSTextStorage { storage }
      override init(frame: CGRect) {
        storage.addLayoutManager(engine)
        engine.addTextContainer(container)
        container.configureForMessageText()
        textView = NSTextView(frame: .zero, textContainer: container)
        super.init(frame: frame)
        (textView.isEditable, textView.isSelectable, textView.drawsBackground) = (
          false, true, false
        )
        (textView.isHorizontallyResizable, textView.isVerticallyResizable) = (false, false)
        textView.textContainerInset = cgSize(Self.inset, Self.inset)
        textView.a11y(label: String(localized: "Code"))
        (scroll.drawsBackground, scroll.autohidesScrollers, scroll.documentView) = (
          false, true, textView
        )
        addSubviews([scroll, rule])
        rule.configureAccessibility(isElement: false)
        backingLayer?.masksToBounds = true
        configureAccessibility(role: .group, isElement: true)
      }
    #else
      let text = UITextView(usingTextLayoutManager: false)
      let sideways = UIScrollView()
      private var (unwrappedWidth, measurement) = (nil as CGFloat?, nil as CGSize?)
      private var codeStorage: NSTextStorage { text.textStorage }
      override init(frame: CGRect) {
        super.init(frame: frame)
        let pad = Self.inset
        text.configureReadOnly(
          scrollable: true, inset: UIEdgeInsets(top: pad, left: pad, bottom: pad, right: pad))
        text.alwaysBounceVertical = false
        text.a11y(id: "markdown.code.text", label: String(localized: "Code"))
        (sideways.contentInsetAdjustmentBehavior, sideways.showsVerticalScrollIndicator) = (
          .never, false
        )
        sideways.isDirectionalLockEnabled = true
        sideways.addSubview(text)
        addSubviews([sideways, rule])
        (accessibilityContainerType, clipsToBounds) = (.semanticGroup, true)
      }
    #endif
    private func updateStorage(_ block: NativeCodeBlock, palette: MTPalette, restyle: Bool) {
      let keepsPrefix = code.map { block.code.utf8.starts(with: $0.utf8) } ?? false
      let appendOnly =
        keepsPrefix && !restyle && language == block.language && plain == block.isOpen
        && (block.isOpen || !CodeHighlighting.supports(language)) && codeStorage.length > 0
      #if os(macOS)
        let ranges = keepsPrefix ? textView.selectedRanges : [NSValue(range: NSRange())]
      #else
        let (sel, off) = (
          keepsPrefix ? text.selectedRange : NSRange(), keepsPrefix ? text.contentOffset : .zero
        )
      #endif
      if appendOnly {
        let start = String.Index(utf16Offset: codeStorage.length, in: block.code)
        let attrs = unsafe codeStorage.attributes(at: codeStorage.length - 1, effectiveRange: nil)
        codeStorage.append(
          AttrStr(string: String(block.code.unicodeScalars[start...]), attributes: attrs))
      } else {
        let fmt = palette.highlighted(block.code, language: block.language, plain: block.isOpen)
        let (para, lineH) = (MutPara(), palette.style.ramp.codeLineHeight)
        (para.minimumLineHeight, para.maximumLineHeight) = (lineH, lineH)
        fmt.addAttribute(.paragraphStyle, value: para, range: fmt.fullRange)
        codeStorage.setAttributedString(fmt)
      }
      #if os(macOS)
        if textView.selectedRanges != ranges { textView.selectedRanges = ranges }
        (measuredSize, naturalWidth) = (nil, nil)
      #else
        if text.selectedRange != sel { text.selectedRange = sel }
        if text.contentOffset != off { text.setContentOffset(off, animated: false) }
        if !keepsPrefix { sideways.contentOffset = .zero }
        (unwrappedWidth, measurement) = (nil, nil)
      #endif
    }
    func show(
      _ block: NativeCodeBlock, style: MTStyle, isEnabled: Bool = true,
      direction: InterfaceDirection = .leftToRight
    ) {
      let restyle = palette?.style != style
      if restyle {
        let colors = MTPalette(style)
        palette = colors
        setSurface(
          background: colors.codeSurface, border: colors.border, borderWidth: 1,
          cornerRadius: Theme.Radius.large, continuous: false)
        rule.setSurface(background: colors.border)
        #if os(macOS)
          let lineH = style.ramp.codeLineHeight
          let glyph = MessageTextBuilder.glyphHeight(
            colors.codeFont, lineHeight: lineH, scale: style.scale)
          textView.textContainerInset = cgSize(Self.inset, max(0, Self.inset - (lineH - glyph)))
          header?.removeFromSuperview()
          let ctrls = CodeHdr(
            language: block.language, code: block.code, palette: colors, showsLanguage: true)
          ctrls.setSurface(background: colors.hover)
          addSubview(ctrls)
          header = ctrls
        #else
          if let header {
            header.apply(colors)
          } else {
            let btns = CodeHdr(
              code: block.code, language: block.language, palette: colors, showsLanguage: true,
              unwrap: {})
            addSubview(btns)
            header = btns
            accessibilityElements =
              ([btns.languageLabel, btns.wrapButton, btns.downloadButton, btns.copyButton, text]
              as [Any?]).compactMap { $0 }
          }
        #endif
      }
      let changed = code?.utf8.elementsEqual(block.code.utf8) != true || language != block.language
      if changed {
        a11y(label: String(localized: "Code block, \(CodeLanguageName.label(for: block.language))"))
        header?.setContent(code: block.code, language: block.language)
      }
      if restyle || changed || plain != block.isOpen, let palette {
        updateStorage(block, palette: palette, restyle: restyle)
      }
      (code, language, plain) = (block.code, block.language, block.isOpen)
      let limit = block.maxLines.map { CGFloat($0) * style.ramp.codeLineHeight + Gap.extraLarge }
      if changed || maxHeight != limit {
        fillsViewport =
          block.maxLines.map { CodeHighlighting.exceedsLineCap(block.code, maxLines: $0) } ?? false
      }
      header?.wrapChanged = { [binding = block.$wraps] in binding.wrappedValue = $0 }
      #if os(macOS)
        if let header {
          header.rightToLeft = direction == .rightToLeft
          for btn in [header.wrapButton, header.downloadButton, header.copyButton] {
            btn.isEnabled = isEnabled
          }
        }
        if wraps != block.wraps || maxHeight != limit {
          (measuredSize, wraps, maxHeight) = (nil, block.wraps, limit)
          (scroll.hasVerticalScroller, scroll.hasHorizontalScroller) = (limit != nil, !wraps)
          if wraps { scroll.contentView.scroll(to: cgPoint(0, scroll.contentView.bounds.minY)) }
        }
        let needsMeasure = measuredSize == nil
      #else
        if restyle || wraps != block.wraps {
          wraps = block.wraps
          if wraps { sideways.contentOffset = .zero }
          measurement = nil
        }
        if changed || maxHeight != limit { (maxHeight, measurement) = (limit, nil) }
        let needsMeasure = measurement == nil
      #endif
      if header?.wrapsLines != wraps { header?.wrapsLines = wraps }
      if needsMeasure { invalidateMeasurement() }
    }
    override func arrange(in rect: CGRect) {
      header?.place(x: 0, y: 0, width: rect.width, height: Self.headerH)
      rule.place(x: 0, y: Self.headerH, width: rect.width, height: 1)
      let top = Self.headerH + 1
      let body = cgRect(0, top, rect.width, max(0, rect.height - top))
      #if os(macOS)
        scroll.place(in: body)
        let wid = scroll.contentSize.width
        guard wid > 0 else { return }
        let content = documentSize(wrappingAt: wraps ? wid : nil)
        let size = cgSize(
          wraps ? wid : max(wid, content.width), max(scroll.contentSize.height, content.height))
        if textView.frame.size != size { textView.setFrameSize(size) }
      #else
        sideways.place(in: body)
        let size = cgSize(documentWidth(for: rect.width), body.height)
        if sideways.contentSize != size { sideways.contentSize = size }
        sideways.isScrollEnabled = size.width > rect.width
        if text.frame.size != size { text.frame = CGRect(origin: .zero, size: size) }
      #endif
    }
    #if os(macOS)
      private func documentSize(wrappingAt wid: CGFloat?) -> CGSize {
        let lineW = wid.map { max(1, $0 - 2 * Self.inset) } ?? .greatestFiniteMagnitude
        if measuredWidth == lineW, let measuredSize { return measuredSize }
        container.containerSize = cgSize(lineW, .greatestFiniteMagnitude)
        engine.ensureLayout(for: container)
        let used = engine.usedRect(for: container)
        let textH = max(
          palette?.style.ramp.codeLineHeight ?? 0, used.maxY, engine.extraLineFragmentUsedRect.maxY)
        var textW = used.maxX
        if wid == nil {
          textW = 0
          unsafe engine.enumerateLineFragments(forGlyphRange: nsRange(0, engine.numberOfGlyphs)) {
            _, occupied, _, _, _ in textW = max(textW, occupied.maxX)
          }
        }
        let size = cgSize(ceil(textW) + 2 * Self.inset, ceil(textH) + 2 * Self.inset)
        (measuredWidth, measuredSize) = (lineW, size)
        return size
      }
      var preferredWidth: CGFloat {
        let headerW = header?.preferredWidth ?? 0
        guard wraps else { return headerW }
        let wid = naturalWidth ?? documentSize(wrappingAt: nil).width
        naturalWidth = wid
        return max(headerW, wid)
      }
      func height(for wid: CGFloat) -> CGFloat {
        if fillsViewport, let maxHeight { return Self.headerH + 1 + maxHeight }
        let (size, visW) = (documentSize(wrappingAt: wraps ? wid : nil), scroll.contentSize.width)
        if wraps, scroll.frame.width > 0, abs(visW - wid) > 0.5 {
          _ = documentSize(wrappingAt: visW)
        }
        let bar = scroll.legacyHorizontalBarHeight(overflows: !wraps && size.width > wid)
        return Self.headerH + 1 + min(maxHeight ?? .greatestFiniteMagnitude, size.height + bar)
      }
    #else
      private func documentWidth(for wid: CGFloat) -> CGFloat {
        guard !wraps else { return wid }
        let nat = unwrappedWidth ?? ceil(text.textStorage.size().width) + Self.inset * 2 + 1
        unwrappedWidth = nat
        return max(wid, nat)
      }
      func height(for wid: CGFloat) -> CGFloat {
        if let measurement, measurement.width == wid { return measurement.height }
        let cap = maxHeight ?? .greatestFiniteMagnitude
        let fit = cgSize(max(1, documentWidth(for: wid)), .greatestFiniteMagnitude)
        let body = fillsViewport ? cap : min(cap, ceil(text.sizeThatFits(fit).height))
        let hgt = Self.headerH + 1 + body
        measurement = cgSize(wid, hgt)
        return hgt
      }
    #endif
  }
}
