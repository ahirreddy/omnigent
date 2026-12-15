import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A plain-text multiline field for a design request or a pasted list of addresses.
final class BrowserTextEditor: NativeLayoutView {
  private let placeholder = BrowserLabel.browserLabel("", secondary: true)
  var changed: ((String) -> Void)?
  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === placeholder ? editor : hit
    }
    let editor = NSTextView()
    private let scroll = NSScrollView()
    var text: String {
      get { editor.string }
      set {
        editor.string = newValue
        placeholder.isHidden = !newValue.isEmpty
      }
    }
  #else
    let editor = UITextView()
    var text: String {
      get { editor.text }
      set {
        editor.text = newValue
        placeholder.isHidden = !newValue.isEmpty
      }
    }
  #endif

  init(_ title: String, identifier: String) {
    super.init(frame: .zero)
    placeholder.browserText = title
    editor.browserID(identifier)
    editor.font = .preferredFont(forTextStyle: .body)
    editor.delegate = self
    #if os(macOS)
      scroll.documentView = editor
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.borderType = .bezelBorder
      editor.textContainerInset = CGSize(width: 2, height: 6)
      editor.isRichText = false
      editor.allowsUndo = true
      editor.autoresizingMask = [.width]
      editor.isVerticallyResizable = true
      editor.isHorizontallyResizable = false
      editor.textContainer?.widthTracksTextView = true
      editor.setAccessibilityLabel(title)
      placeholder.setAccessibilityElement(false)
      addSubview(scroll)
    #else
      editor.adjustsFontForContentSizeCategory = true
      editor.accessibilityLabel = title
      editor.backgroundColor = .secondarySystemBackground
      editor.layer.cornerRadius = 8
      placeholder.isAccessibilityElement = false
      addSubview(editor)
    #endif
    addSubview(placeholder)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      scroll.place(in: rect)
      editor.minSize = scroll.contentSize
      editor.maxSize = CGSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      if editor.frame.width != scroll.contentSize.width
        || editor.frame.height < scroll.contentSize.height
      {
        editor.setFrameSize(
          CGSize(
            width: scroll.contentSize.width,
            height: max(editor.frame.height, scroll.contentSize.height)))
      }
    #else
      editor.place(in: rect)
    #endif
    placeholder.frame = CGRect(
      x: 8, y: 8, width: max(0, rect.width - 16), height: placeholder.intrinsicContentSize.height)
  }

  private func update() {
    placeholder.isHidden = !text.isEmpty
    changed?(text)
  }
}

#if os(macOS)
  extension BrowserTextEditor: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) { update() }
  }
#else
  extension BrowserTextEditor: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { update() }
  }
#endif
