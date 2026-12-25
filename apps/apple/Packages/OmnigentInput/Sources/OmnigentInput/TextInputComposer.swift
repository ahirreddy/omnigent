#if os(macOS)
  public import AppKit

  /// Destination for composed text and plain key events.
  public protocol TextInputSink: AnyObject {
    /// Forwards a plain key event with no IME involvement.
    func forwardKeyEvent(_ event: NSEvent)
    /// Inserts committed text.
    func commitText(_ text: String, replacementRange: NSRange)
    /// Shows or updates active IME composition text.
    func setComposition(_ text: String, selectedRange: NSRange, replacementRange: NSRange)
    /// Commits the current composition as-is.
    func finishComposing(keepSelection: Bool)
    /// Discards the current composition.
    func cancelComposition()
  }

  /// IME composition state machine for `NSTextInputClient` views.
  public final class TextInputComposer {
    /// Receiver for forwarded key and IME events.
    public weak var sink: (any TextInputSink)?
    /// Current uncommitted marked text.
    public private(set) var markedText = ""
    /// Whether marked text is currently active.
    public private(set) var hasMarkedText = false
    private var markedSelection = NSRange(location: 0, length: 0)
    private var markedReplacement = NSRange(location: NSNotFound, length: 0)
    private var handlingKeyDown = false
    private var insertedText = ""
    private var insertedReplacement = NSRange(location: NSNotFound, length: 0)
    private var unmarkCalled = false

    /// Creates a composer forwarding events to `sink`.
    public init(sink: (any TextInputSink)? = nil) { self.sink = sink }

    /// Processes a key-down through `context` and dispatches resulting actions to ``sink``.
    public func keyDown(_ event: NSEvent, context: NSTextInputContext?) {
      let hadMarkedText = hasMarkedText
      handlingKeyDown = true
      insertedText = ""
      insertedReplacement = NSRange(location: NSNotFound, length: 0)
      unmarkCalled = false
      _ = context?.handleEvent(event)
      handlingKeyDown = false
      guard let sink else { return }
      if !hasMarkedText, !hadMarkedText {
        if insertedText.utf16.count <= 1 {
          sink.forwardKeyEvent(event)
        } else {
          sink.commitText(insertedText, replacementRange: insertedReplacement)
        }
        return
      }
      if !insertedText.isEmpty {
        sink.commitText(insertedText, replacementRange: insertedReplacement)
      }
      if hasMarkedText, !markedText.isEmpty {
        sink.setComposition(
          markedText, selectedRange: markedSelection, replacementRange: markedReplacement)
      } else if hadMarkedText, !hasMarkedText, insertedText.isEmpty {
        if unmarkCalled {
          sink.finishComposing(keepSelection: false)
        } else {
          sink.cancelComposition()
        }
      }
    }

    /// Handles `NSTextInputClient.insertText(_:replacementRange:)`.
    public func insertText(_ string: Any, replacementRange: NSRange) {
      let text = Self.plainText(string)
      (hasMarkedText, markedText) = (false, "")
      if handlingKeyDown {
        insertedText += text
        insertedReplacement = replacementRange
      } else {
        sink?.commitText(text, replacementRange: replacementRange)
      }
    }

    /// Handles `NSTextInputClient.setMarkedText(_:selectedRange:replacementRange:)`.
    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
      let text = Self.plainText(string)
      (markedText, markedSelection, markedReplacement, hasMarkedText) = (
        text, selectedRange, replacementRange, !text.isEmpty
      )
      guard !handlingKeyDown else { return }
      if text.isEmpty {
        sink?.cancelComposition()
      } else {
        sink?.setComposition(text, selectedRange: selectedRange, replacementRange: replacementRange)
      }
    }

    /// Handles `NSTextInputClient.unmarkText()`.
    public func unmarkText() {
      (hasMarkedText, markedText, unmarkCalled) = (false, "", true)
      if !handlingKeyDown { sink?.finishComposing(keepSelection: false) }
    }

    /// Current marked text range for `NSTextInputClient.markedRange()`.
    public var markedRange: NSRange {
      hasMarkedText
        ? NSRange(location: 0, length: markedText.utf16.count)
        : NSRange(location: NSNotFound, length: 0)
    }

    /// Supported marked-text attributes for `NSTextInputClient.validAttributesForMarkedText()`.
    public static let validAttributesForMarkedText: [NSAttributedString.Key] = [
      .underlineStyle, .underlineColor, .backgroundColor,
    ]

    private static func plainText(_ string: Any) -> String {
      (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }
  }
#endif
