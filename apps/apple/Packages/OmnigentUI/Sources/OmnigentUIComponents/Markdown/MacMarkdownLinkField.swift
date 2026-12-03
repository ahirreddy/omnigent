#if os(macOS)
  import AppKit

  protocol MacMarkdownLinkOwner: AnyObject {
    var openURL: ((URL) -> Void)? { get }
  }

  /// The selectable label is also the delegate of its shared field editor.
  final class MacMarkdownLinkField: NSTextField, NSTextViewDelegate {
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
      let text = attributedStringValue
      return MessageTextDocument.links(in: text).map { link in
        FieldLink(url: link.url, range: link.range, field: field, parent: self)
      }
    }
  }

  /// A link in the static text cell opens in the same transcript as a field-editor click.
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
#endif
