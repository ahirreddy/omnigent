import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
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
          let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { _, _ in
            MainActor.assumeIsolated { turnEnded() }
          }
          CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
          observer = obs
        } else {
          if let observer { CFRunLoopObserverInvalidate(observer) }
          observer = nil
        }
      }
    }
    func restingLocation(in window: NSWindow?) -> NSPoint? {
      NSEvent.pressedMouseButtons == 0 && window?.isKeyWindow == true ? window?.mouseLocationOutsideOfEventStream : nil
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
      return MsgDoc.links(in: attributedStringValue).map { FieldLink(url: $0.url, range: $0.range, field: field, parent: self) }
    }
  }
  private nonisolated final class FieldLink: NSAccessibilityElement {
    private let url: URL
    private let range: NSRange
    private weak var field: MacMarkdownLinkField?
    @MainActor init(url: URL, range: NSRange, field: MacMarkdownLinkField, parent: NSTextFieldCell) {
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
          MsgDoc.links(in: field.attributedStringValue).contains(where: { $0.range == rng && $0.url == url })
        else { return false }
        openURL(url)
        return true
      }
    }
  }
#else
  import UIKit
  enum FileCitationMenu {
    static func action(_ copy: @escaping @MainActor () -> Void) -> UIAction { UIAction(title: "Copy Path", image: .sym("doc.on.doc")) { _ in copy() } }
    static func selection(_ range: NSRange, in citations: [(range: NSRange, path: String)], copy: @escaping @MainActor (String) -> Void, suggestions: [UIMenuElement]) -> UIMenu? {
      guard range.length > 0, let path = citations.first(where: { NSIntersectionRange($0.range, range) == range })?.path else { return nil }
      return UIMenu.insertingInline([action { copy(path) }], into: suggestions)
    }
  }
#endif
