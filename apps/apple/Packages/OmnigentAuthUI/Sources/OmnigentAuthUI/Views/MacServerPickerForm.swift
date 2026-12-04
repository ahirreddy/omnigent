#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacServerPickerForm: NSViewRepresentable {
    let directory: ServerDirectory
    let prefill: String
    let banner: AuthBanner?
    let validator: ServerURLValidator
    let actions: AuthActions
    let back: (() -> Void)?
    let join: (String) -> Void
    let startLocalIfNeeded: (String, ServerReachability?) -> Bool

    func makeNSView(context: Context) -> Form { Form(frame: .zero) }

    func updateNSView(_ view: Form, context: Context) {
      view.update(self, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Form, context: Context) -> CGSize? {
      let width = min(AuthMetrics.cardWidth, max(0, proposal.width ?? AuthMetrics.cardWidth))
      return CGSize(width: width, height: nsView.height(for: width))
    }

  }

  extension MacServerPickerForm {
    final class Form: NSView, NSTextFieldDelegate {
      private let header = MacServerPickerHeader(frame: .zero)
      private let label = NSTextField(labelWithString: String(localized: "Server URL"))
      private let field = NSTextField()
      private let hint = NSTextField(wrappingLabelWithString: "")
      private let hintIcon = NSImageView()
      private let servers = MacServerPickerDirectory(frame: .zero)
      private let back = NSButton(title: String(localized: "Back"), target: nil, action: nil)
      private let connect = NSButton(title: String(localized: "Connect"), target: nil, action: nil)
      private var input: MacServerPickerForm?
      private var pendingPrefill: String?
      private var hintShowsError = false
      private var revealed = false
      private var compact = false
      private var enabled = true

      override var isFlipped: Bool { true }
      override var intrinsicContentSize: NSSize {
        NSSize(
          width: NSView.noIntrinsicMetric,
          height: height(for: bounds.width > 0 ? bounds.width : AuthMetrics.cardWidth))
      }

      override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
        label.setAccessibilityElement(false)
        field.bezelStyle = .roundedBezel
        field.placeholderString = "https://omnigent.example.com"
        field.contentType = .URL
        field.usesSingleLineMode = true
        field.delegate = self
        field.setAccessibilityLabel(label.stringValue)
        field.setAccessibilityIdentifier("auth.server-url")
        field.cell?.setAccessibilityIdentifier("auth.server-url")
        hint.font = .preferredFont(forTextStyle: .caption1)
        hintIcon.setAccessibilityElement(false)
        for (button, identifier, action, key) in [
          (back, "auth.back", #selector(goBack), "\u{1b}"),
          (connect, "auth.connect", #selector(submit), "\r"),
        ] {
          button.bezelStyle = .rounded
          button.controlSize = .large
          button.target = self
          button.action = action
          button.keyEquivalent = key
          button.keyEquivalentModifierMask = []
          button.setAccessibilityIdentifier(identifier)
          button.cell?.setAccessibilityIdentifier(identifier)
        }
        for child in [header, label, field, hint, hintIcon, servers, back, connect] as [NSView] {
          addSubview(child)
        }
        hint.isHidden = true
        hintIcon.isHidden = true
        servers.choose = { [weak self] url, status in self?.choose(url, status: status) }
        servers.forget = { [weak self] url in self?.input?.actions.forgetServer(url) }
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window = unsafe window, window.firstResponder === window {
          window.makeFirstResponder(field)
        }
      }

      func update(_ current: MacServerPickerForm, environment: EnvironmentValues) {
        let replacesDraft = input?.prefill != current.prefill
        let newCompact = environment.horizontalSizeClass == .compact
        let newDirection: NSUserInterfaceLayoutDirection =
          environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        let layoutChanged =
          input?.banner != current.banner || input?.directory != current.directory
          || compact != newCompact
          || back.isHidden != (current.back == nil) || userInterfaceLayoutDirection != newDirection
        header.update(
          banner: current.banner, retry: current.actions.retry, environment: environment)
        input = current
        enabled = environment.isEnabled
        field.isEnabled = enabled
        back.isHidden = current.back == nil
        back.isEnabled = enabled
        compact = newCompact
        userInterfaceLayoutDirection = newDirection
        if replacesDraft {
          if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
            pendingPrefill = current.prefill
          } else {
            replaceDraft(current.prefill)
          }
        }
        servers.update(
          current.directory, check: current.actions.checkServer, enabled: enabled,
          direction: userInterfaceLayoutDirection)
        validate()
        if layoutChanged {
          invalidateIntrinsicContentSize()
          needsLayout = true
        }
      }

      private var text: String { field.currentEditor()?.string ?? field.stringValue }

      private func replaceDraft(_ string: String) {
        pendingPrefill = nil
        revealed = false
        guard text != string else { return }
        field.stringValue = string
        if let editor = field.currentEditor() {
          editor.string = string
          editor.selectedRange = NSRange(location: string.utf16.count, length: 0)
        }
      }

      func controlTextDidBeginEditing(_ notification: Notification) {
        if let editor = field.currentEditor() as? NSTextView {
          editor.isAutomaticSpellingCorrectionEnabled = false
          editor.isAutomaticTextReplacementEnabled = false
        }
      }

      func controlTextDidChange(_ notification: Notification) {
        if let pendingPrefill, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
          replaceDraft(pendingPrefill)
        }
        revealed = false
        validate()
      }

      func controlTextDidEndEditing(_ notification: Notification) {
        if let pendingPrefill { replaceDraft(pendingPrefill) }
        revealed = true
        validate()
      }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)
        -> Bool
      {
        guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
          return false
        }
        submit()
        return true
      }

      @discardableResult private func validate() -> ServerURLCheck {
        let raw = text
        let check = input?.validator.check(raw) ?? .empty
        connect.isEnabled = enabled && check.canConnect
        let message = check.hint(for: raw, revealed: revealed)
        if hint.stringValue != (message?.text ?? "") || hint.isHidden != (message == nil) {
          let width = bounds.width > 0 ? bounds.width : AuthMetrics.cardWidth
          let oldHeight = hint.isHidden ? 0 : hintHeight(width) + AuthMetrics.fieldSpacing
          hint.stringValue = message?.text ?? ""
          hint.isHidden = message == nil
          hintIcon.isHidden = hint.isHidden
          let error = message?.isError == true
          if hintIcon.image == nil || hintShowsError != error {
            hintShowsError = error
            let color: NSColor = error ? .systemRed : .secondaryLabelColor
            hint.textColor = color
            hintIcon.contentTintColor = color
            hintIcon.image = NSImage(
              systemSymbolName: error ? "exclamationmark.circle.fill" : "arrow.right.circle",
              accessibilityDescription: nil)
            let identifier = error ? "auth.url-error" : "auth.url-hint"
            hint.setAccessibilityIdentifier(identifier)
            hint.cell?.setAccessibilityIdentifier(identifier)
          }
          let newHeight = hint.isHidden ? 0 : hintHeight(width) + AuthMetrics.fieldSpacing
          if oldHeight != newHeight {
            invalidateIntrinsicContentSize()
            needsLayout = true
          }
        }
        return check
      }

      @objc private func goBack() { input?.back?() }

      @objc private func submit() {
        guard enabled, let input, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
        else { return }
        revealed = true
        guard case .valid(let url) = validate() else { return }
        input.join(url)
      }

      private func choose(_ url: String, status: ServerReachability?) {
        guard enabled, let input else { return }
        if !input.startLocalIfNeeded(url, status) {
          replaceDraft(url)
          submit()
        }
      }

      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !back.isHidden, back.isEnabled, event.charactersIgnoringModifiers == ".",
          event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        {
          back.performClick(nil)
          return true
        }
        return super.performKeyEquivalent(with: event)
      }

      private func directoryTop(width: CGFloat) -> CGFloat {
        var top =
          header.height(for: width) + AuthMetrics.sectionSpacing + label.intrinsicContentSize.height
          + AuthMetrics.fieldSpacing
          + field.intrinsicContentSize.height
        if !hint.isHidden {
          top += AuthMetrics.fieldSpacing + hintHeight(width)
        }
        return top
      }

      private func hintHeight(_ width: CGFloat) -> CGFloat {
        let rect = CGRect(x: 0, y: 0, width: max(1, width - 18), height: .greatestFiniteMagnitude)
        return ceil(hint.cell?.cellSize(forBounds: rect).height ?? hint.intrinsicContentSize.height)
      }

      func height(for width: CGFloat) -> CGFloat {
        directoryTop(width: width) + servers.contentHeight + AuthMetrics.sectionSpacing
          + connect.intrinsicContentSize.height
          + (compact && !back.isHidden ? 10 + back.intrinsicContentSize.height : 0)
      }

      override func layout() {
        super.layout()
        let width = bounds.width
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        header.frame = CGRect(x: 0, y: 0, width: width, height: header.height(for: width))
        label.frame = CGRect(
          x: 0, y: header.frame.maxY + AuthMetrics.sectionSpacing, width: width,
          height: label.intrinsicContentSize.height)
        label.alignment = rtl ? .right : .left
        field.frame = CGRect(
          x: 0, y: label.frame.maxY + AuthMetrics.fieldSpacing, width: width,
          height: field.intrinsicContentSize.height)
        let hintY = field.frame.maxY + AuthMetrics.fieldSpacing
        hintIcon.frame = CGRect(x: rtl ? width - 14 : 0, y: hintY, width: 14, height: 14)
        hint.frame = CGRect(
          x: rtl ? 0 : 18, y: hintY, width: max(0, width - 18),
          height: hint.isHidden ? 0 : hintHeight(width))
        servers.frame = CGRect(
          x: 0, y: directoryTop(width: width), width: width, height: servers.contentHeight)
        let top = servers.frame.maxY + AuthMetrics.sectionSpacing
        let primary = connect.intrinsicContentSize
        let cancel = back.intrinsicContentSize
        let primaryWidth = compact ? width : min(width, primary.width + 12)
        connect.frame = CGRect(
          x: rtl ? 0 : width - primaryWidth, y: top, width: primaryWidth, height: primary.height)
        let backWidth = compact ? width : min(max(0, width - primaryWidth - 10), cancel.width + 12)
        let backX =
          compact ? 0 : (rtl ? connect.frame.maxX + 10 : connect.frame.minX - 10 - backWidth)
        back.frame = CGRect(
          x: backX, y: compact ? connect.frame.maxY + 10 : top, width: backWidth,
          height: cancel.height)
      }
    }
  }
#endif
