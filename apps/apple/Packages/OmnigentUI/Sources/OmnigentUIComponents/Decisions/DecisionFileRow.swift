#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A changed path and its line counts, drawn together and read as a single file.
final class DecisionFileRow: DecisionFilesBase {
  private struct Content {
    let file: DecisionFileChange
    let style: DecisionFileStyle
    let name: NSAttributedString
    let directory: NSAttributedString?
    let suffix: [NSAttributedString]
    let symbol: DecisionFileSymbol?
    let symbolSize: CGFloat
    let nameHeight: CGFloat
    let idealWidth: CGFloat
    let directoryHeight: CGFloat
    let suffixSizes: [CGSize]
    let label: String

    init(_ file: DecisionFileChange, style: DecisionFileStyle) {
      self.file = file
      self.style = style
      let path = DecisionPath(file.path)
      name = style.text(
        path.name, font: style.name, color: style.primary, truncation: .byTruncatingMiddle)
      directory = path.directory.map {
        style.text($0, font: style.caption, color: style.secondary, truncation: .byTruncatingHead)
      }
      let kind = FileChangeList.kindLabel(file.kind)
      let added = file.shownAdded.map { "+\($0)" }
      let removed = file.shownRemoved.map { "−\($0)" }
      let details = [(kind, style.secondary), (added, style.added), (removed, style.removed)]
      suffix = details.compactMap { text, color in
        text.map {
          style.text($0, font: style.caption, color: color, truncation: .byTruncatingTail)
        }
      }
      symbol = style.symbol(file.kind)
      symbolSize = ceil(style.caption.pointSize)
      nameHeight = ceil(name.size().height)
      directoryHeight = ceil(directory?.size().height ?? 0)
      suffixSizes = suffix.map {
        CGSize(width: ceil($0.size().width), height: ceil($0.size().height))
      }
      let pathWidth = max(ceil(name.size().width), ceil(directory?.size().width ?? 0))
      idealWidth =
        Theme.Spacing.medium * 2 + symbolSize + Theme.Spacing.small + pathWidth
        + suffixSizes.reduce(0) { $0 + Theme.Spacing.small + $1.width }
      label = [
        file.path, kind, file.shownAdded.map { "\($0) lines added" },
        file.shownRemoved.map { "\($0) removed" },
      ]
      .compactMap(\.self).joined(separator: ", ")
    }
  }

  private struct Layout {
    var width: CGFloat
    var height: CGFloat = 0
    var symbol = CGRect.zero
    var name = CGRect.zero
    var directory = CGRect.zero
    var suffix = [CGRect]()

    init(width: CGFloat, content: Content, divides: Bool) {
      self.width = width
      let inset = Theme.Spacing.medium
      let gap = Theme.Spacing.small
      let top = gap + (divides ? content.style.pixel : 0)
      let trailing = max(inset, width - inset)
      let leading = min(trailing, inset + content.symbolSize + gap)
      func frame(_ offset: CGFloat, _ top: CGFloat, _ size: CGSize) -> CGRect {
        let position = content.style.rtl ? width - offset - size.width : offset
        return CGRect(origin: CGPoint(x: position, y: top), size: size)
      }
      let required = content.suffixSizes.reduce(0) { $0 + $1.width + gap }
      let below = required > 0 && trailing - leading - required < content.style.name.pointSize * 6
      let pathWidth = max(0, trailing - leading - (below ? 0 : required))
      let symbolWidth = min(content.symbolSize, max(0, trailing - inset))
      symbol = frame(inset, top, CGSize(width: symbolWidth, height: symbolWidth))
      name = frame(leading, top, CGSize(width: pathWidth, height: content.nameHeight))
      var bottom = max(name.maxY, symbol.maxY)
      if content.directory != nil {
        directory = frame(
          leading, name.maxY + Theme.Spacing.tiny,
          CGSize(width: pathWidth, height: content.directoryHeight))
        bottom = max(bottom, directory.maxY)
      }
      var offset = below ? leading : leading + pathWidth + gap
      var lineTop = below ? bottom + Theme.Spacing.tiny : top
      for size in content.suffixSizes {
        if below, offset > leading, offset + size.width > trailing {
          offset = leading
          lineTop = bottom + Theme.Spacing.tiny
        }
        let rect = frame(
          offset, lineTop,
          CGSize(width: min(size.width, max(0, trailing - offset)), height: size.height))
        suffix.append(rect)
        bottom = max(bottom, rect.maxY)
        offset += size.width + gap
      }
      height = ceil(bottom + gap)
    }
  }

  private var content: Content?
  private var metrics: Layout?
  private var divides = false

  func update(_ file: DecisionFileChange, style: DecisionFileStyle, divides: Bool) {
    let changed = content?.file != file || content?.style != style
    guard changed || self.divides != divides else { return }
    if changed { content = Content(file, style: style) }
    self.divides = divides
    metrics = nil
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityLabel(content?.label)
      toolTip = file.path
      needsDisplay = true
    #else
      isOpaque = false
      contentMode = .redraw
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      accessibilityLabel = content?.label
      setNeedsDisplay()
    #endif
  }

  private func layout(at width: CGFloat) -> Layout? {
    guard let content else { return nil }
    if let metrics, metrics.width == width { return metrics }
    let layout = Layout(width: width, content: content, divides: divides)
    metrics = layout
    return layout
  }

  var idealWidth: CGFloat { content?.idealWidth ?? 0 }

  func height(at width: CGFloat) -> CGFloat { layout(at: width)?.height ?? 0 }

  #if os(macOS)
    override var isFlipped: Bool { true }
    @objc var drawnText: String {
      guard let content else { return "" }
      return
        ([content.name.string, content.directory?.string].compactMap(\.self)
        + content.suffix.map(\.string))
        .joined(separator: "\n")
    }
  #endif

  override func draw(_ rect: CGRect) {
    guard let content, let layout = layout(at: bounds.width) else { return }
    #if os(macOS)
      let context = NSGraphicsContext.current?.cgContext
    #else
      let context = UIGraphicsGetCurrentContext()
    #endif
    if divides {
      context?.setFillColor(content.style.separator.cgColor)
      context?.fill(CGRect(x: 0, y: 0, width: bounds.width, height: content.style.pixel))
    }
    content.symbol?.draw(in: layout.symbol)
    content.name.draw(in: layout.name)
    content.directory?.draw(in: layout.directory)
    for (text, frame) in zip(content.suffix, layout.suffix) { text.draw(in: frame) }
  }
}

extension DecisionFileChange {
  /// Lines added, when known and not zero.
  var shownAdded: Int? { added.flatMap { $0 == 0 ? nil : $0 } }
  /// Lines removed, when known and not zero.
  var shownRemoved: Int? { removed.flatMap { $0 == 0 ? nil : $0 } }
}

/// A file path read basename first: "SessionRow.swift" in "Omni/iOS".
nonisolated struct DecisionPath: Hashable, Sendable {
  /// The last component.
  let name: String
  /// Everything before it, or `nil` for a bare name.
  let directory: String?

  init(_ path: String) {
    let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
    guard let slash = trimmed.lastIndex(of: "/") else {
      name = trimmed
      directory = nil
      return
    }
    name = String(trimmed[trimmed.index(after: slash)...])
    let parent = String(trimmed[..<slash])
    directory = parent.isEmpty ? "/" : parent
  }
}
