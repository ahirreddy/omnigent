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
  struct FileCitation: Hashable {
    let span: LinkSpan
    let path: String
  }
  static func spans(in text: AStr) -> [LinkSpan] {
    var (counter, pos) = (SpanCounter(), text.startIndex)
    for (link, range) in text.runs[\.link] where link != nil {
      counter.count(text.utf16[pos..<range.lowerBound], isLinked: false)
      counter.count(text.utf16[range], isLinked: true)
      pos = range.upperBound
    }
    return counter.spans
  }
  static func fileCitations(
    in text: AStr, imageRuns: (AStr.Runs.Run) -> Bool = { _ in false }
  ) -> [FileCitation] {
    guard text.runs.contains(where: { $0[WorkspacePathAttribute.self] != nil }) else { return [] }
    var (counter, res) = (SpanCounter(), [] as [FileCitation])
    for run in text.runs {
      let path = run[WorkspacePathAttribute.self]
      if imageRuns(run) {
        counter.countImage(isLinked: path != nil)
      } else {
        counter.count(text.utf16[run.range], isLinked: path != nil)
      }
      if let path {
        res += counter.spans.map { FileCitation(span: $0, path: path) }
        counter.spans.removeAll(keepingCapacity: true)
      }
    }
    return res
  }
  private struct SpanCounter {
    var spans: [LinkSpan] = []
    private var (paragraph, offset, followsReturn) = (0, 0, false)
    mutating func count(_ units: AStr.UTF16View, isLinked: Bool) {
      var start = offset
      for unit in units {
        let isBreak = unit == 0x0A || unit == 0x0D || unit == 0x2029
        if isBreak, !(unit == 0x0A && followsReturn) {
          if isLinked { keep(start..<offset) }
          (paragraph, offset, start) = (paragraph + 1, 0, 0)
        } else if !isBreak {
          offset += 1
        }
        followsReturn = unit == 0x0D
      }
      if isLinked { keep(start..<offset) }
    }
    mutating func countImage(isLinked: Bool) {
      if isLinked { keep(offset..<offset + 1) }
      (offset, followsReturn) = (offset + 1, false)
    }
    private mutating func keep(_ range: Range<Int>) {
      guard !range.isEmpty else { return }
      if let last = spans.last, last.paragraph == paragraph,
        last.range.upperBound == range.lowerBound
      {
        spans[spans.count - 1].range = last.range.lowerBound..<range.upperBound
      } else {
        spans.append(.init(paragraph: paragraph, range: range))
      }
    }
  }
  static func linkedPositions(in characters: [Int], links: [Range<Int>]) -> [Range<Int>] {
    guard let first = characters.first, let last = characters.last else { return [] }
    let near = links.filter { $0.overlaps(min(first, last)...max(first, last)) }
    guard !near.isEmpty else { return [] }
    var (found, start) = ([] as [Range<Int>], nil as Int?)
    for (pos, char) in characters.enumerated() {
      let linked = near.contains { $0.contains(char) }
      if linked, start == nil { start = pos }
      if !linked, let begun = start {
        found.append(begun..<pos)
        start = nil
      }
    }
    if let begun = start { found.append(begun..<characters.count) }
    return found
  }
}
#if os(macOS)
  enum FileCitationMenu {
    static func menu(_ copy: @escaping @MainActor () -> Void) -> NSMenu {
      NativeMenu.makeNSMenu([.init(title: "Copy Path", symbol: "doc.on.doc", perform: copy)])
    }
  }
  final class LinkHandTurns {
    private var observer: CFRunLoopObserver?
    private let turnEnded: @MainActor () -> Void
    init(_ turnEnded: @escaping @MainActor () -> Void) { self.turnEnded = turnEnded }
    var isWatching = false {
      didSet {
        guard isWatching != oldValue else { return }
        if isWatching {
          let turnEnded = turnEnded
          let obs = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max
          ) { _, _ in MainActor.assumeIsolated { turnEnded() } }
          CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
          observer = obs
        } else {
          if let observer { CFRunLoopObserverInvalidate(observer) }
          observer = nil
        }
      }
    }
    func restingLocation(in window: NSWindow?) -> NSPoint? {
      NSEvent.pressedMouseButtons == 0 && window?.isKeyWindow == true
        ? window?.mouseLocationOutsideOfEventStream : nil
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
      return MsgDoc.links(in: attributedStringValue).map {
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
      (self.url, self.range, self.field) = (url, range, field)
      super.init()
      setAccessibilityRole(.link)
      setAccessibilitySubrole(.init(rawValue: "AXTextLink"))
      setAccessibilityLabel(field.attributedStringValue.attributedSubstring(from: range).string)
      setAccessibilityURL(url)
      setAccessibilityParent(parent)
    }
    override func accessibilityFrame() -> NSRect {
      let (field, rng) = (field, range)
      return MainActor.assumeIsolated {
        guard let field, NSMaxRange(rng) <= field.attributedStringValue.length else { return .zero }
        return field.cell?.accessibilityFrame(for: rng) ?? .zero
      }
    }
    override func accessibilityPerformPress() -> Bool {
      let (field, url, rng) = (field, url, range)
      return MainActor.assumeIsolated {
        guard let field, unsafe field.window != nil, let openURL = field.openURL,
          MsgDoc.links(in: field.attributedStringValue).contains(where: {
            $0.range == rng && $0.url == url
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
      UIAction(title: "Copy Path", image: .sym("doc.on.doc")) { _ in copy() }
    }
    static func selection(
      _ range: NSRange, in citations: [(range: NSRange, path: String)],
      copy: @escaping @MainActor (String) -> Void, suggestions: [UIMenuElement]
    ) -> UIMenu? {
      guard range.length > 0,
        let path = citations.first(where: { NSIntersectionRange($0.range, range) == range })?.path
      else { return nil }
      return UIMenu.insertingInline([action { copy(path) }], into: suggestions)
    }
  }
#endif
