#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacSourceText: NSViewRepresentable {
    let viewer: CodeTextView
    let font: NSFont
    let gutterFont: NSFont
    let lineHeight: CGFloat

    func makeNSView(context: Context) -> MacSourceScrollView { MacSourceScrollView() }

    func updateNSView(_ scroll: MacSourceScrollView, context: Context) {
      scroll.locale = context.environment.locale
      scroll.show(self, scheme: context.environment.colorScheme)
    }
  }

  final class MacSourceScrollView: NSScrollView, NSTextViewDelegate {
    var locale = Locale.current
    private let storage = NSTextStorage()
    private let layoutEngine = NSLayoutManager()
    private let container = NSTextContainer(
      size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
    private let sourceView: SourceView
    private var viewer: CodeTextView?
    private var lines = SourceLines()
    private var colors: [SyntaxToken: NSColor] = [:]
    private var highlighter: SyntaxHighlighter?
    private var styled = IndexSet()
    private var scheme: ColorScheme?
    private var font: NSFont?
    private var comments: [UInt64: [FileCommentLine]] = [:]
    private var linkIDs: [URL: String] = [:]
    private var marked: Int?
    private var minimumDocumentHeight: CGFloat = 0
    private var pendingReveal = false
    private var updatePending = false
    private var visibleLines = 0..<0
    private var rowElements: [Int: NSAccessibilityElement] = [:]
    private var gutter: SourceGutter?

    override init(frame: NSRect) {
      storage.addLayoutManager(layoutEngine)
      layoutEngine.addTextContainer(container)
      layoutEngine.allowsNonContiguousLayout = true
      container.widthTracksTextView = false
      container.heightTracksTextView = false
      container.lineFragmentPadding = 0
      sourceView = SourceView(frame: .zero, textContainer: container)
      super.init(frame: frame)
      hasVerticalScroller = true
      hasHorizontalScroller = true
      autohidesScrollers = true
      borderType = .noBorder
      sourceView.isEditable = false
      sourceView.isSelectable = true
      sourceView.isRichText = true
      sourceView.isAutomaticLinkDetectionEnabled = false
      sourceView.importsGraphics = false
      sourceView.drawsBackground = false
      sourceView.isHorizontallyResizable = true
      sourceView.isVerticallyResizable = true
      sourceView.maxSize = CGSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      sourceView.textContainerInset = CGSize(width: 0, height: 6)
      sourceView.delegate = self
      sourceView.linkTextAttributes = [:]
      sourceView.setAccessibilityLabel("Source code")
      sourceView.owner = self
      documentView = sourceView
      let ruler = SourceGutter(scrollView: self, orientation: .verticalRuler)
      ruler.owner = self
      ruler.clientView = sourceView
      gutter = ruler
      verticalRulerView = ruler
      hasVerticalRuler = true
      hasHorizontalRuler = false
      rulersVisible = true
      contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(viewportChanged), name: NSView.boundsDidChangeNotification,
        object: contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    func show(_ next: MacSourceText, scheme: ColorScheme) {
      let previous = viewer
      let viewer = next.viewer
      self.viewer = viewer
      let newText = previous?.preview.text != viewer.preview.text
      let styleChanged =
        newText || self.scheme != scheme || font != next.font
        || previous?.preview.language != viewer.preview.language
        || previous?.preview.skipHighlighting != viewer.preview.skipHighlighting
      if newText {
        visibleLines = 0..<0
        rowElements.removeAll()
        lines = SourceLines(viewer.lines)
      }
      if styleChanged {
        applyStyle(next, scheme: scheme, newText: newText)
      }
      if styleChanged || previous?.review?.comments != viewer.review?.comments
        || previous?.selectedCommentID != viewer.selectedCommentID
      {
        comments = viewer.review?.commentsByLine ?? [:]
        updateLinks(for: viewer)
      }
      if newText || previous?.markedLine != viewer.markedLine {
        marked = viewer.markedLine.flatMap(Int.init(exactly:)).flatMap {
          $0 > 0 && $0 <= lines.text.count ? $0 - 1 : nil
        }
        pendingReveal = marked != nil
      }
      viewportChanged()
    }

    private func applyStyle(_ next: MacSourceText, scheme: ColorScheme, newText: Bool) {
      let viewer = next.viewer
      self.scheme = scheme
      font = next.font
      styled.removeAll()
      colors.removeAll()
      highlighter =
        viewer.preview.skipHighlighting
        ? nil : viewer.preview.language.map { SyntaxHighlighter(language: $0) }
      backgroundColor = scheme == .dark ? NSColor(Color.black.opacity(0.15)) : .white
      gutter?.font = next.gutterFont
      gutter?.ruleThickness = CGFloat(max(2, String(lines.text.count).count)) * 7.5 + 22
      let paragraph = NSMutableParagraphStyle()
      paragraph.minimumLineHeight = next.lineHeight
      minimumDocumentHeight =
        CGFloat(lines.text.count) * next.lineHeight + 2 * sourceView.textContainerInset.height
      let attrs: [NSAttributedString.Key: Any] = [
        .font: next.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
      ]
      if newText {
        storage.setAttributedString(
          NSAttributedString(string: viewer.preview.text, attributes: attrs))
      } else {
        storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
      }
      layoutEngine.removeTemporaryAttribute(
        .foregroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
    }

    private func updateLinks(for viewer: CodeTextView) {
      let whole = NSRange(location: 0, length: storage.length)
      storage.beginEditing()
      if !linkIDs.isEmpty {
        storage.removeAttribute(.link, range: whole)
        storage.removeAttribute(.backgroundColor, range: whole)
      }
      linkIDs.removeAll()
      let marks = SourceCommentMark.lines(
        lines.text, comments: viewer.review?.comments ?? [], selected: viewer.selectedCommentID)
      for (index, marks) in marks {
        for (ordinal, mark) in marks.enumerated().reversed() {
          guard let range = lines.range(for: mark, on: index),
            let url = URL(string: "workspace-comment:\(index)/\(ordinal)")
          else { continue }
          linkIDs[url] = mark.id
          storage.addAttributes(
            [
              .link: url,
              .backgroundColor: NSColor.systemYellow.withAlphaComponent(
                mark.id == viewer.selectedCommentID ? 0.35 : 0.16),
            ], range: range)
        }
      }
      storage.endEditing()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL, let id = linkIDs[url] else { return false }
      viewer?.showComment(id)
      return true
    }

    override func layout() {
      super.layout()
      viewportChanged()
    }

    @objc private func viewportChanged() {
      guard !updatePending else { return }
      updatePending = true
      DispatchQueue.main.async { [weak self] in self?.updateViewport() }
    }

  }

  extension MacSourceScrollView {
    fileprivate func updateViewport() {
      updatePending = false
      guard contentSize.width > 0, contentSize.height > 0 else { return }
      let minimumSize = CGSize(
        width: contentSize.width, height: max(contentSize.height, minimumDocumentHeight))
      if sourceView.minSize != minimumSize { sourceView.minSize = minimumSize }
      revealMarkedLineIfNeeded()
      let origin = sourceView.textContainerOrigin
      var visible = sourceView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
      visible.size.width = max(1, visible.maxX)
      visible.origin.x = 0
      let glyphs = layoutEngine.glyphRange(forBoundingRect: visible, in: container)
      let range = unsafe layoutEngine.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
      guard let start = lines.index(at: range.location),
        let end = lines.index(at: NSMaxRange(range))
      else { return }
      visibleLines = start..<(end + 1)
      if !rowElements.isEmpty { rowElements = rowElements.filter { visibleLines.contains($0.key) } }
      var badges: [SourceGutter.Badge] = []
      var numbers: [(Int, CGRect)] = []
      for index in start...end {
        styleLine(index)
        let rect = lineRect(index)
        if let gutter {
          let converted = gutter.convert(rect, from: sourceView)
          let position = CGRect(
            x: 0, y: converted.minY, width: gutter.ruleThickness, height: converted.height)
          if let entries = comments[UInt64(index + 1)] {
            badges.append(.init(line: index + 1, rect: position, comments: entries))
          } else {
            numbers.append((index + 1, position))
          }
        }
      }
      sourceView.markedRect = marked.flatMap { visibleLines.contains($0) ? lineRect($0) : nil }
      if let scheme { sourceView.markedColor = NSColor(WorkspaceTheme.matchBackground(scheme)) }
      if let gutter {
        gutter.markedRect = sourceView.markedRect.map { gutter.convert($0, from: sourceView) }
        gutter.markedColor = sourceView.markedColor
        gutter.show(numbers, badges: badges)
      }
      sourceView.needsDisplay = true
    }

    private func revealMarkedLineIfNeeded() {
      guard pendingReveal, let marked else { return }
      pendingReveal = false
      // TextKit estimates positions across unlaid paragraphs until a distant jump needs them.
      layoutEngine.ensureLayout(
        forCharacterRange: NSRange(
          location: 0, length: min(storage.length, lines.offsets[marked] + 1)))
      let rect = lineRect(marked)
      let current = contentView.bounds
      let point = CGPoint(x: current.minX, y: rect.midY - current.height / 2)
      contentView.scroll(
        to: contentView.constrainBoundsRect(CGRect(origin: point, size: current.size)).origin)
      reflectScrolledClipView(contentView)
    }

    private func lineRect(_ index: Int) -> CGRect {
      let offset = lines.offsets[index]
      let origin = sourceView.textContainerOrigin
      if offset >= storage.length {
        return layoutEngine.extraLineFragmentRect.offsetBy(dx: origin.x, dy: origin.y)
      }
      let glyph = layoutEngine.glyphIndexForCharacter(at: offset)
      return unsafe layoutEngine.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(
        dx: origin.x, dy: origin.y)
    }

    private func styleLine(_ index: Int) {
      guard let highlighter, let scheme, !styled.contains(index) else { return }
      styled.insert(index)
      let lineRange = lines.range(of: index)
      for span in highlighter.spans(in: String(lines.content(index))) {
        guard span.range.lowerBound >= 0, span.range.upperBound <= lineRange.length else {
          continue
        }
        let range = NSRange(
          location: lineRange.location + span.range.lowerBound, length: span.range.count)
        let color: NSColor
        if let cached = colors[span.token] {
          color = cached
        } else {
          color = NSColor(WorkspaceTheme.tokenColor(span.token, scheme))
          colors[span.token] = color
        }
        layoutEngine.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range)
      }
    }

    fileprivate func accessibleLines() -> [NSAccessibilityElement] {
      visibleLines.compactMap { index in
        let rect = lineRect(index).intersection(sourceView.visibleRect)
        guard !rect.isEmpty else { return nil }
        let element: NSAccessibilityElement
        if let existing = rowElements[index] {
          element = existing
        } else {
          element = NSAccessibilityElement()
          element.setAccessibilityRole(.staticText)
          element.setAccessibilityParent(sourceView)
          element.setAccessibilityIdentifier("workspace.code.line.\(index+1)")
          element.setAccessibilityValue(String(lines.content(index)))
          rowElements[index] = element
        }
        unsafe element.setAccessibilityFrame(
          NSAccessibility.screenRect(fromView: sourceView, rect: rect))
        return element
      }
    }

    func sourceMenu(for event: NSEvent) -> NSMenu? {
      menu(at: sourceView.convert(event.locationInWindow, from: nil))
    }

    private func menu(at point: CGPoint) -> NSMenu? {
      guard let viewer, viewer.review != nil else { return nil }
      let location = sourceView.characterIndexForInsertion(at: point)
      guard let index = lines.index(at: location) else { return nil }
      let rect = lineRect(index)
      guard point.y >= rect.minY, point.y < rect.maxY else { return nil }
      let number = UInt64(index + 1)
      guard let commands = viewer.reviewCommands(for: number) else { return nil }
      let menu = NSMenu()
      if let messages = comments[number], messages.count > 1 {
        let title = String(localized: "Show Comment", locale: locale)
        let choices = NSMenu(title: title)
        for message in messages {
          choices.addItem(WorkspaceMenuItem(title: message.body) { viewer.showComment(message.id) })
        }
        let group = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        group.submenu = choices
        menu.addItem(group)
        menu.addItem(.separator())
      }
      for command in commands.actions {
        let item = WorkspaceMenuItem(
          title: String(localized: command.title, locale: locale),
          symbol: command.symbol, identifier: command.id, perform: command.perform)
        let help = String(localized: command.help, locale: locale)
        item.toolTip = help
        item.setAccessibilityHelp(help)
        menu.addItem(item)
      }
      if !commands.actions.isEmpty { menu.addItem(.separator()) }
      menu.addItem(
        WorkspaceMenuItem(
          title: String(localized: "Copy Line", locale: locale),
          symbol: "doc.on.doc"
        ) { WorkspacePlatform.copy(commands.span.text) })
      return menu
    }

    func showComment(_ id: String) { viewer?.showComment(id) }
  }

  private final class SourceView: NSTextView {
    weak var owner: MacSourceScrollView?
    var markedRect: CGRect?
    var markedColor = NSColor.clear
    override func draw(_ dirtyRect: NSRect) {
      if let markedRect, markedRect.intersects(dirtyRect) {
        markedColor.setFill()
        dirtyRect.intersection(
          CGRect(
            x: dirtyRect.minX, y: markedRect.minY, width: dirtyRect.width, height: markedRect.height
          )
        ).fill()
      }
      super.draw(dirtyRect)
    }
    override func accessibilityChildren() -> [Any] {
      (super.accessibilityChildren() ?? []) + (owner?.accessibleLines() ?? [])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      owner?.sourceMenu(for: event) ?? super.menu(for: event)
    }
  }
#endif
