import AppKit

/// Retains the selectable document as the process appends output or trims its oldest lines.
final class MacLogOutput: NSScrollView {
  let textView: NSTextView
  private let storage = NSTextStorage()
  private let layoutEngine = NSLayoutManager()
  private let font = NSFont.monospacedSystemFont(
    ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
  private weak var log: LocalProcessLog?
  private var firstID: Int?
  private var lineLengths: [Int] = []
  private var headerLength = 0
  private var pendingFollow = false

  override init(frame: NSRect) {
    let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    storage.addLayoutManager(layoutEngine)
    layoutEngine.addTextContainer(container)
    layoutEngine.allowsNonContiguousLayout = true
    container.widthTracksTextView = true
    container.lineFragmentPadding = 0
    textView = NSTextView(frame: .zero, textContainer: container)
    super.init(frame: frame)
    hasVerticalScroller = true
    autohidesScrollers = true
    textView.isEditable = false
    textView.isSelectable = true
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    textView.textContainerInset = NSSize(width: 10, height: 10)
    textView.setAccessibilityLabel(String(localized: "Process output"))
    documentView = textView
  }

  required init?(coder: NSCoder) { nil }

  func update(_ source: LocalProcessLog, follow: Bool) {
    let lines = source.lines
    let newFirst = lines.first?.id
    let removed = min(lineLengths.count, max(0, (newFirst ?? 0) - (firstID ?? 0)))
    let resets = log !== source || lines.isEmpty || removed >= lineLengths.count
    let retained = resets ? 0 : lineLengths.count - removed
    guard log !== source || firstID != newFirst || lines.count != lineLengths.count else { return }

    let selections = textView.selectedRanges.map(\.rangeValue)
    let position = contentView.bounds.origin
    let anchor = !resets && !follow && removed > 0 ? readingAnchor() : nil
    let replacesPrefix = resets || removed > 0
    let oldPrefix =
      resets ? storage.length : headerLength + lineLengths.prefix(removed).reduce(0, +)
    storage.beginEditing()
    if replacesPrefix {
      let header =
        source.droppedLineCount > 0
        ? String(localized: "\(source.droppedLineCount) earlier lines not kept") + "\n" : ""
      let prefix = attributed(header, color: .tertiaryLabelColor)
      storage.replaceCharacters(in: NSRange(location: 0, length: oldPrefix), with: prefix)
      headerLength = prefix.length
      if resets {
        lineLengths.removeAll(keepingCapacity: true)
      } else {
        lineLengths.removeFirst(removed)
      }
    }
    append(lines[retained...])
    storage.endEditing()
    firstID = newFirst
    log = source

    func translate(_ offset: Int) -> Int {
      if resets { return 0 }
      return replacesPrefix ? headerLength + max(0, offset - oldPrefix) : offset
    }
    let adjusted = selections.map { selection in
      let start = translate(selection.location)
      return NSValue(
        range: NSRange(location: start, length: translate(NSMaxRange(selection)) - start))
    }
    if !adjusted.isEmpty, textView.selectedRanges != adjusted { textView.selectedRanges = adjusted }
    setFollowing(follow)
    if !follow, let anchor {
      let top = lineTop(at: translate(anchor.offset))
      contentView.scroll(to: NSPoint(x: position.x, y: top + anchor.inset))
      reflectScrolledClipView(contentView)
    } else if !follow {
      contentView.scroll(to: resets ? .zero : position)
      reflectScrolledClipView(contentView)
    }
  }

  private func append(_ lines: ArraySlice<LocalProcessLog.Line>) {
    var run = ""
    var isEvent = lines.first?.source == .app
    for line in lines {
      let event = line.source == .app
      if event != isEvent {
        storage.append(attributed(run, color: isEvent ? .controlAccentColor : .labelColor))
        run.removeAll(keepingCapacity: true)
        isEvent = event
      }
      let value = line.text.isEmpty ? " " : line.text
      if !lineLengths.isEmpty { run.append("\n") }
      run.append(value)
      // Includes the separator following the line when a future trim removes it.
      lineLengths.append(value.utf16.count + 1)
    }
    if !run.isEmpty {
      storage.append(attributed(run, color: isEvent ? .controlAccentColor : .labelColor))
    }
  }

  func setFollowing(_ follow: Bool) {
    pendingFollow = follow && contentView.bounds.isEmpty
    if follow && !pendingFollow { scrollToEnd() }
  }

  override func layout() {
    super.layout()
    if pendingFollow, !contentView.bounds.isEmpty {
      pendingFollow = false
      scrollToEnd()
    }
  }

  private func scrollToEnd() {
    textView.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
  }

  private func attributed(_ string: String, color: NSColor) -> NSAttributedString {
    NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
  }

  private func readingAnchor() -> (offset: Int, inset: CGFloat)? {
    guard !documentVisibleRect.isEmpty else { return nil }
    let top = documentVisibleRect.minY
    let point = NSPoint(x: textView.textContainerOrigin.x, y: top + 1)
    let offset = textView.characterIndexForInsertion(at: point)
    return (offset, top - lineTop(at: offset))
  }

  private func lineTop(at offset: Int) -> CGFloat {
    guard storage.length > 0 else { return 0 }
    let glyph = layoutEngine.glyphIndexForCharacter(at: min(offset, storage.length - 1))
    return unsafe layoutEngine.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
      + textView.textContainerOrigin.y
  }
}
