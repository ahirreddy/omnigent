#if os(macOS)
  import AppKit

  struct MacCredentialField {
    let label: NSTextField
    let field: NSTextField

    init(_ title: String, identifier: String, contentType: NSTextContentType) {
      label = NSTextField(labelWithString: title)
      label.font = .systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
      label.setAccessibilityElement(false)
      label.cell?.setAccessibilityElement(false)
      field =
        contentType == .password || contentType == .newPassword
        ? NSSecureTextField() : NSTextField()
      field.contentType = contentType
      field.bezelStyle = .roundedBezel
      field.usesSingleLineMode = true
      field.placeholderString = title
      field.setAccessibilityLabel(title)
      field.cell?.setAccessibilityLabel(title)
      field.setAccessibilityIdentifier(identifier)
      field.cell?.setAccessibilityIdentifier(identifier)
    }

    func install(in view: NSView, delegate: any NSTextFieldDelegate) {
      field.delegate = delegate
      view.addSubview(label)
      view.addSubview(field)
    }

    var text: String { field.currentEditor()?.string ?? field.stringValue }

    func replace(_ value: String, selection: NSRange? = nil) {
      if let editor = field.currentEditor() {
        if let textView = editor as? NSTextView, textView.hasMarkedText() { textView.unmarkText() }
        editor.string = value
        editor.selectedRange = selection ?? NSRange(location: value.utf16.count, length: 0)
      }
      field.stringValue = value
    }

    func focusInitially(in window: NSWindow?) {
      guard let window, field.isEnabled, window.firstResponder === window else { return }
      window.initialFirstResponder = field
      if window.isKeyWindow { window.makeFirstResponder(field) }
    }

    var height: CGFloat {
      label.intrinsicContentSize.height + AuthMetrics.fieldSpacing
        + field.intrinsicContentSize.height
    }

    func place(top: CGFloat, width: CGFloat, direction: NSUserInterfaceLayoutDirection) {
      label.alignment = direction == .rightToLeft ? .right : .left
      label.frame = CGRect(x: 0, y: top, width: width, height: label.intrinsicContentSize.height)
      field.frame = CGRect(
        x: 0, y: label.frame.maxY + AuthMetrics.fieldSpacing,
        width: width, height: field.intrinsicContentSize.height)
    }
  }

  final class MacCredentialFooter: NSView {
    let primary: NSButton
    private let cancel: NSButton
    private let readyTitle: String
    private let busyTitle: String
    private var progress: NSProgressIndicator?
    private var compact = false
    var submit: (() -> Void)?
    var leave: (() -> Void)?

    override var isFlipped: Bool { true }
    var height: CGFloat {
      primary.intrinsicContentSize.height + (compact ? 10 + cancel.intrinsicContentSize.height : 0)
    }

    init(
      primary title: String, busyTitle: String, primaryID: String, cancel cancelTitle: String,
      cancelID: String
    ) {
      readyTitle = title
      self.busyTitle = busyTitle
      primary = NSButton(title: title, target: nil, action: nil)
      cancel = NSButton(title: cancelTitle, target: nil, action: nil)
      super.init(frame: .zero)
      for (button, identifier, key, action) in [
        (primary, primaryID, "\r", #selector(pressPrimary)),
        (cancel, cancelID, "\u{1b}", #selector(pressCancel)),
      ] {
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = key
        button.keyEquivalentModifierMask = []
        button.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityIdentifier(identifier)
        addSubview(button)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(busy: Bool, enabled: Bool, compact: Bool, direction: NSUserInterfaceLayoutDirection)
    {
      cancel.isEnabled = enabled
      if self.compact != compact || userInterfaceLayoutDirection != direction {
        self.compact = compact
        userInterfaceLayoutDirection = direction
        needsLayout = true
      }
      guard (progress != nil) != busy else { return }
      primary.title = busy ? busyTitle : readyTitle
      if busy {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.setAccessibilityElement(false)
        addSubview(spinner)
        spinner.startAnimation(nil)
        progress = spinner
      } else {
        progress?.stopAnimation(nil)
        progress?.removeFromSuperview()
        progress = nil
      }
      needsLayout = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if cancel.isEnabled, event.charactersIgnoringModifiers == ".",
        event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
      {
        pressCancel()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }

    @objc private func pressPrimary() { submit?() }
    @objc private func pressCancel() { leave?() }

    override func layout() {
      super.layout()
      let width = bounds.width
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func rect(_ offset: CGFloat, _ top: CGFloat, _ itemWidth: CGFloat, _ itemHeight: CGFloat)
        -> CGRect
      {
        CGRect(
          x: rtl ? width - offset - itemWidth : offset, y: top, width: itemWidth, height: itemHeight
        )
      }
      let size = primary.intrinsicContentSize
      let secondary = cancel.intrinsicContentSize
      let primaryWidth = compact ? width : min(width, size.width + 12 + (progress == nil ? 0 : 20))
      let cancelWidth =
        compact ? width : min(max(0, width - primaryWidth - 10), secondary.width + 12)
      primary.frame = rect(width - primaryWidth, 0, primaryWidth, size.height)
      cancel.frame = rect(
        compact ? 0 : width - primaryWidth - 10 - cancelWidth, compact ? size.height + 10 : 0,
        cancelWidth, secondary.height)
      progress?.frame = rect(
        width - primaryWidth / 2 - size.width / 2 - 8, (size.height - 12) / 2, 12, 12)
    }
  }
#endif
