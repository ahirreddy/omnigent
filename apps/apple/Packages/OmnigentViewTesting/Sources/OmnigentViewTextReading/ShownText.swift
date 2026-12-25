#if os(macOS)
  public import AppKit
  import Foundation
  public import OmnigentViewTesting

  extension OffscreenWindow {
    /// The visible text in native labels, buttons, drawings and read-only TextKit views.
    public func shownText() throws -> [String] {
      try text(under: [window.contentView, window.attachedSheet?.contentView].compactMap(\.self))
    }
    /// The text the window's toolbar items draw now, outside the content view.
    public func toolbarText() throws -> [String] {
      try text(under: window.toolbar?.items.compactMap(\.view) ?? [])
    }
    /// The text drawn under one view of the window, such as one table row.
    public func shownText(under view: NSView) throws -> [String] { try text(under: [view]) }
    private func text(under roots: [NSView]) throws -> [String] {
      var (found, pending): ([String], [NSView]) = ([], roots)
      while let view = pending.popLast() {
        guard !view.isHidden, view.alphaValue > 0, view.layer?.opacity != 0 else { continue }
        if let label = view as? NSTextField, !label.isEditable, !label.isHiddenOrHasHiddenAncestor,
          !label.visibleRect.isEmpty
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
    public func shows(_ text: String) throws -> Bool {
      try shownText().contains { $0.contains(text) }
    }
  }
  enum TextKitTextReader {
    static let drawnTextKey = "drawnText"
    @MainActor static func text(of view: NSView) -> String? {
      if let textView = view as? NSTextView {
        return !textView.isEditable && !textView.isFieldEditor ? textView.string : nil
      }
      if view.responds(to: NSSelectorFromString(drawnTextKey)) {
        return view.value(forKey: drawnTextKey) as? String
      }
      guard view.responds(to: NSSelectorFromString("textLayoutManager")),
        let layout = view.value(forKey: "textLayoutManager") as? NSTextLayoutManager,
        let storage = layout.textContentManager as? NSTextContentStorage
      else { return nil }
      return storage.attributedString?.string
    }
    static func pieces(of text: String) -> [String] {
      text.split { $0.isNewline || $0 == "\t" }
        .map { $0.replacing("\u{FFFC}", with: "").trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    }
  }
#endif
