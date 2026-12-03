#if os(iOS)
  import SwiftUI
  import UIKit

  extension CodeBlockView {
    @ViewBuilder func mobileBlock(
      wraps: Binding<Bool>, isOpen: Bool, @ViewBuilder unbounded: () -> some View
    ) -> some View {
      if let maxLines {
        MobileBoundedCodeBlock(
          code: code, language: language, maxLines: maxLines, wraps: wraps, isOpen: isOpen,
          codeFont: MessageCodeFont())
      } else {
        unbounded()
      }
    }
  }

  /// A tool's code field keeps its selectable document when the result grows or wrapping changes.
  struct MobileBoundedCodeBlock: UIViewRepresentable {
    let code: String
    let language: String?
    let maxLines: Int
    @Binding var wraps: Bool
    let isOpen: Bool
    let codeFont: MessageCodeFont

    func makeUIView(context: Context) -> Panel { Panel() }

    func updateUIView(_ view: Panel, context: Context) {
      view.semanticContentAttribute =
        context.environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      view.show(self, style: MessageTextStyle(environment: context.environment, code: codeFont))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Panel, context: Context) -> CGSize? {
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
#endif
