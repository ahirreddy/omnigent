import CoreGraphics
import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated struct LinkSpan: Hashable, Sendable {
  var paragraph: Int
  var range: Range<Int>
}

nonisolated enum LinkGeometry {
  static func spans(in text: AttributedString) -> [LinkSpan] {
    var counter = SpanCounter()
    var position = text.startIndex
    for (link, range) in text.runs[\.link] where link != nil {
      counter.count(text.utf16[position..<range.lowerBound], isLinked: false)
      counter.count(text.utf16[range], isLinked: true)
      position = range.upperBound
    }
    return counter.spans
  }

  static func spans(
    in text: AttributedString, imageRuns isImage: (AttributedString.Runs.Run) -> Bool
  ) -> [LinkSpan] {
    var counter = SpanCounter()
    for run in text.runs {
      if isImage(run) {
        counter.countImage(isLinked: run.link != nil)
      } else {
        counter.count(text.utf16[run.range], isLinked: run.link != nil)
      }
    }
    return counter.spans
  }

  struct FileCitation: Hashable {
    let span: LinkSpan
    let path: String
  }

  static func fileCitations(
    in text: AttributedString, imageRuns: (AttributedString.Runs.Run) -> Bool = { _ in false }
  ) -> [FileCitation] {
    guard text.runs.contains(where: { $0[WorkspacePathAttribute.self] != nil }) else { return [] }
    var counter = SpanCounter()
    var result: [FileCitation] = []
    for run in text.runs {
      let path = run[WorkspacePathAttribute.self]
      if imageRuns(run) {
        counter.countImage(isLinked: path != nil)
      } else {
        counter.count(text.utf16[run.range], isLinked: path != nil)
      }
      if let path {
        result.append(contentsOf: counter.spans.map { FileCitation(span: $0, path: path) })
        counter.spans.removeAll(keepingCapacity: true)
      }
    }
    return result
  }

  private struct SpanCounter {
    var spans: [LinkSpan] = []
    private var paragraph = 0
    private var offset = 0
    private var followsReturn = false

    mutating func count(_ units: AttributedString.UTF16View, isLinked: Bool) {
      var start = offset
      for unit in units {
        let isBreak = unit == 0x0A || unit == 0x0D || unit == 0x2029
        if isBreak, !(unit == 0x0A && followsReturn) {
          if isLinked { keep(start..<offset) }
          paragraph += 1
          offset = 0
          start = 0
        } else if !isBreak {
          offset += 1
        }
        followsReturn = unit == 0x0D
      }
      if isLinked { keep(start..<offset) }
    }

    mutating func countImage(isLinked: Bool) {
      if isLinked { keep(offset..<offset + 1) }
      offset += 1
      followsReturn = false
    }

    private mutating func keep(_ range: Range<Int>) {
      guard !range.isEmpty else { return }
      if let last = spans.last, last.paragraph == paragraph,
        last.range.upperBound == range.lowerBound
      {
        spans[spans.count - 1].range = last.range.lowerBound..<range.upperBound
      } else {
        spans.append(LinkSpan(paragraph: paragraph, range: range))
      }
    }
  }

  static func paragraphs<Index: Comparable>(ofLines lines: [ClosedRange<Index>?]) -> [Int] {
    var paragraphs: [Int] = []
    var above: ClosedRange<Index>?
    for (number, line) in lines.enumerated() {
      let goesOn = line.flatMap { line in above.map { line.lowerBound > $0.upperBound } } ?? false
      paragraphs.append(number == 0 ? 0 : paragraphs[number - 1] + (goesOn ? 0 : 1))
      above = line
    }
    return paragraphs
  }

  static func linkedPositions(in characters: [Int], links: [Range<Int>]) -> [Range<Int>] {
    guard let first = characters.first, let last = characters.last else { return [] }
    let span = min(first, last)...max(first, last)
    let near = links.filter { $0.overlaps(span) }
    guard !near.isEmpty else { return [] }
    var found: [Range<Int>] = []
    var start: Int?
    for (position, character) in characters.enumerated() {
      let isLinked = near.contains { $0.contains(character) }
      if isLinked, start == nil { start = position }
      if !isLinked, let begun = start {
        found.append(begun..<position)
        start = nil
      }
    }
    if let begun = start { found.append(begun..<characters.count) }
    return found
  }

  static func joined(_ rects: [CGRect]) -> [CGRect] {
    var joined: [CGRect] = []
    for rect in rects.sorted(by: { $0.minX < $1.minX }) {
      if let last = joined.last, rect.minX - last.maxX < 1 {
        joined[joined.count - 1] = last.union(rect)
      } else {
        joined.append(rect)
      }
    }
    return joined
  }
}

#if os(macOS)
  enum FileCitationMenu {
    static func menu(_ copy: @escaping @MainActor () -> Void) -> NSMenu {
      NativeMenu.makeNSMenu([
        NativeMenuItem(title: "Copy Path", symbol: "doc.on.doc", perform: copy)
      ])
    }
  }

  final class LinkHandTurns {
    private var observer: CFRunLoopObserver?
    private let turnEnded: @MainActor () -> Void

    init(_ turnEnded: @escaping @MainActor () -> Void) { self.turnEnded = turnEnded }

    var isWatching = false {
      didSet {
        guard isWatching != oldValue else { return }
        if isWatching { start() } else { stop() }
      }
    }

    private func start() {
      let turnEnded = turnEnded
      let observer = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max
      ) { _, _ in MainActor.assumeIsolated { turnEnded() } }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      self.observer = observer
    }

    func endTurn() { if isWatching { turnEnded() } }

    private func stop() {
      if let observer { CFRunLoopObserverInvalidate(observer) }
      observer = nil
    }

    func restingLocation(in window: NSWindow?, given location: (() -> NSPoint)?) -> NSPoint? {
      guard NSEvent.pressedMouseButtons == 0, let window, window.isKeyWindow else { return nil }
      return location?() ?? window.mouseLocationOutsideOfEventStream
    }
  }

  protocol MacMarkdownLinkOwner: AnyObject { var openURL: ((URL) -> Void)? { get } }

  class MacMarkdownLinkField: NSTextField, NSTextViewDelegate {
    override static var cellClass: AnyClass? {
      get { MacMarkdownLinkFieldCell.self }
      set { super.cellClass = newValue }
    }

    weak var linkOwner: (any MacMarkdownLinkOwner)?
    fileprivate var openURL: ((URL) -> Void)? { linkOwner?.openURL }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL else { return false }
      openURL?(url)
      return true
    }
  }

  private final class MacMarkdownLinkFieldCell: NSTextFieldCell {
    override func accessibilityChildren() -> [Any] {
      guard let field = unsafe controlView as? MacMarkdownLinkField else { return [] }
      return MessageTextDocument.links(in: attributedStringValue).map {
        FieldLink(url: $0.url, range: $0.range, field: field, parent: self)
      }
    }
  }

  private nonisolated final class FieldLink: NSAccessibilityElement {
    private let url: URL
    private let range: NSRange
    private weak var field: MacMarkdownLinkField?

    @MainActor init(url: URL, range: NSRange, field: MacMarkdownLinkField, parent: NSTextFieldCell)
    {
      self.url = url
      self.range = range
      self.field = field
      super.init()
      setAccessibilityRole(.link)
      setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: "AXTextLink"))
      setAccessibilityLabel(field.attributedStringValue.attributedSubstring(from: range).string)
      setAccessibilityURL(url)
      setAccessibilityParent(parent)
    }

    override func accessibilityFrame() -> NSRect {
      let field = field
      let range = range
      return MainActor.assumeIsolated {
        guard let field, NSMaxRange(range) <= field.attributedStringValue.length else {
          return .zero
        }
        return field.cell?.accessibilityFrame(for: range) ?? .zero
      }
    }

    override func accessibilityPerformPress() -> Bool {
      let field = field
      let url = url
      let range = range
      return MainActor.assumeIsolated {
        guard let field, unsafe field.window != nil, let openURL = field.openURL,
          MessageTextDocument.links(in: field.attributedStringValue).contains(where: {
            $0.range == range && $0.url == url
          })
        else { return false }
        openURL(url)
        return true
      }
    }
  }
#else
  enum FileCitationMenu {
    static func action(_ copy: @escaping @MainActor () -> Void) -> UIAction {
      UIAction(title: "Copy Path", image: UIImage(systemName: "doc.on.doc")) { _ in copy() }
    }

    static func selection(
      _ range: NSRange, in citations: [(range: NSRange, path: String)],
      copy: @escaping @MainActor (String) -> Void, suggestions: [UIMenuElement]
    ) -> UIMenu? {
      guard range.length > 0,
        let path = citations.first(where: { NSIntersectionRange($0.range, range) == range })?.path
      else { return nil }
      var children = Array(suggestions.prefix(1))
      children.append(UIMenu(options: .displayInline, children: [action { copy(path) }]))
      children += suggestions.dropFirst()
      return UIMenu(children: children)
    }
  }
#endif
