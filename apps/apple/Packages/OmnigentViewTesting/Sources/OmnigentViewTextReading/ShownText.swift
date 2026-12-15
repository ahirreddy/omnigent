#if os(macOS)
  public import AppKit
  import Foundation
  public import OmnigentViewTesting

  extension OffscreenWindow {
    /// The visible text in native labels, buttons, drawings and read-only TextKit views.
    /// - Returns: The strings; they are not in layout order.
    public func shownText() throws -> [String] {
      try text(under: [window.contentView, window.attachedSheet?.contentView].compactMap(\.self))
    }

    /// The text the window's toolbar items draw now, which `shownText()` leaves out: a toolbar's
    /// views sit in the titlebar, outside the content view.
    /// - Returns: The strings; they are not in layout order.
    public func toolbarText() throws -> [String] {
      try text(under: window.toolbar?.items.compactMap(\.view) ?? [])
    }

    /// The text drawn under one view of the window, such as one table row.
    /// - Parameter view: A view in this window.
    /// - Returns: The strings; they are not in layout order.
    /// - Throws: Propagates failures while reading the view hierarchy.
    public func shownText(under view: NSView) throws -> [String] {
      try text(under: [view])
    }

    private func text(under roots: [NSView]) throws -> [String] {
      var found: [String] = []
      var pending = roots
      while let view = pending.popLast() {
        guard !view.isHidden, view.alphaValue > 0, view.layer?.opacity != 0 else { continue }
        if let label = view as? NSTextField, !label.isEditable,
          !label.isHiddenOrHasHiddenAncestor, !label.visibleRect.isEmpty
        {
          found += TextKitTextReader.pieces(of: label.stringValue)
        } else if let button = view as? NSButton, !button.isHiddenOrHasHiddenAncestor,
          !button.visibleRect.isEmpty, !button.title.isEmpty
        {
          found.append(button.title)
        } else if let text = TextKitTextReader.text(of: view) {
          found += TextKitTextReader.pieces(of: text)
        }
        pending.append(contentsOf: view.subviews)
      }
      return found
    }

    /// Whether any drawn text contains `text`.
    /// - Parameter text: The text to look for.
    /// - Returns: Whether it is drawn.
    /// - Throws: Propagates failures from `shownText()`.
    public func shows(_ text: String) throws -> Bool {
      try shownText().contains { $0.contains(text) }
    }
  }

  /// Read-only text views and drawings that expose their laid-out text.
  enum TextKitTextReader {
    /// The property a view showing a drawing of laid-out text reads its text from.
    static let drawnTextKey = "drawnText"

    @MainActor static func text(of view: NSView) -> String? {
      if let textView = view as? NSTextView {
        guard !textView.isEditable, !textView.isFieldEditor else { return nil }
        return textView.string
      }
      if view.responds(to: NSSelectorFromString(drawnTextKey)) {
        return view.value(forKey: drawnTextKey) as? String
      }
      let selector = NSSelectorFromString("textLayoutManager")
      guard view.responds(to: selector),
        let layout = view.value(forKey: "textLayoutManager") as? NSTextLayoutManager,
        let storage = layout.textContentManager as? NSTextContentStorage
      else { return nil }
      return storage.attributedString?.string
    }

    /// `text` split at line breaks and tabs, without attachment characters, blank pieces or the
    /// spaces around them.
    static func pieces(of text: String) -> [String] {
      text.split { $0.isNewline || $0 == "\t" }
        .map { $0.replacing("\u{FFFC}", with: "").trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    }
  }
#endif
