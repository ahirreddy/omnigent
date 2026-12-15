import OmnigentPlatform

#if os(macOS)
  import AppKit

  final class MacSidebarTitleField: NSTextField, NSTextFieldDelegate {
    let sessionID: String
    private var rename: InlineRename?

    init(sessionID: String, rename: InlineRename) {
      self.sessionID = sessionID
      self.rename = rename
      super.init(frame: .zero)
      isBordered = false
      drawsBackground = false
      focusRingType = .none
      usesSingleLineMode = true
      font = .preferredFont(forTextStyle: .callout)
      placeholderString = "Title"
      stringValue = rename.text.wrappedValue
      setAccessibilityElement(true)
      setAccessibilityLabel("Title")
      setAccessibilityIdentifier("session-row-rename-field")
      delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ value: InlineRename) {
      guard rename != nil else { return }
      rename = value
      if currentEditor() == nil, stringValue != value.text.wrappedValue {
        stringValue = value.text.wrappedValue
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard unsafe window != nil else { return }
      // Finish the table's double-click tracking before transferring keyboard focus.
      RunLoop.main.perform(inModes: [.default]) { [weak self] in
        MainActor.assumeIsolated {
          // Refocusing an active field editor ends the rename before the user can save.
          guard let self, self.rename != nil, self.currentEditor() == nil,
            let window = unsafe self.window
          else { return }
          window.makeFirstResponder(self)
        }
      }
    }

    func retire() {
      rename = nil
      delegate = nil
      removeFromSuperview()
    }

    func controlTextDidChange(_ notification: Notification) {
      rename?.text.wrappedValue = stringValue
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      finish(text: stringValue, cancel: false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      let cancel = selector == #selector(NSResponder.cancelOperation(_:))
      guard !textView.hasMarkedText(),
        cancel || selector == #selector(NSResponder.insertNewline(_:))
      else {
        return false
      }
      finish(text: textView.string, cancel: cancel)
      var parent = unsafe superview
      while let view = parent {
        if let table = view as? NSTableView {
          unsafe window?.makeFirstResponder(table)
          break
        }
        parent = unsafe view.superview
      }
      return true
    }

    private func finish(text: String, cancel: Bool) {
      guard let value = rename else { return }
      rename = nil
      if cancel {
        value.cancel()
      } else {
        value.text.wrappedValue = text
        value.commit()
      }
    }
  }
#endif
