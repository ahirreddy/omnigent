#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacComposerTextEditor: NativeControlConfiguration {
    @NativeValue var text: String
    let source: ComposerTokenSource
    let style: ComposerDraftStyle
    let placeholder: String
    var compactPlaceholder: String?
    let minLines: Int
    let maxLines: Int
    @NativeValue var focus: Bool
    let expansion: NativeValue<Bool>?
    let paste: (NSPasteboard) -> Bool
    let shortcut: (ShortcutKey, ShortcutModifiers, Bool, UndoManager?) -> ShortcutResult

    var accent = NativeColor.systemAccent
    var references: ComposerPasteReferences?
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView {
      let scroll = Input.scrollableTextView()
      guard let input = scroll.documentView as? Input else { return scroll }
      scroll.drawsBackground = false
      scroll.borderType = .noBorder
      scroll.hasHorizontalScroller = false
      scroll.autohidesScrollers = true
      input.drawsBackground = false
      input.isRichText = false
      input.importsGraphics = false
      input.allowsUndo = true
      input.textContainerInset = .zero
      unsafe input.textContainer?.lineFragmentPadding = ComposerDraftStyle.horizontalPadding
      input.setAccessibilityIdentifier("composer-input")
      input.setAccessibilityLabel("Message")
      context.coordinator.attach(input)
      return scroll
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: NSScrollView, context: Context)
      -> CGSize?
    {
      guard let input = nsView.documentView as? Input else { return nil }
      return input.measurement.size(
        of: text, proposedWidth: proposal.width, style: style,
        minLines: minLines, maxLines: maxLines)
    }

    func refresh(_ scroll: NSScrollView, context: Context) {
      if let input = scroll.documentView as? Input {
        var binding =
          context.environment.isActiveTabPane ? context.environment.workspaceComposerFocus : nil
        binding?.owner = context.environment.workspaceComposerOwner
        input.focusBinding = binding
        references?.editor = input
      }
      context.coordinator.parent = self
      context.coordinator.parent.accent = context.environment.controlAccent
      context.coordinator.update(enabled: context.environment.isEnabled)
    }

    static func releaseControl(_ scroll: NSScrollView, coordinator: Coordinator) {
      coordinator.detach()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
      var parent: MacComposerTextEditor
      private weak var input: Input?
      private let undo = UndoManager()
      private var lastModel: String?
      private var replacing = false
      private var focusScheduled = false
      private var shortcuts = MacComposerShortcuts()
      private var lastFocus = false
      private var lastStyle: ComposerDraftStyle?
      private var baseColor: NSColor?
      private var source: ComposerTokenSource?
      private var accent: NativeColor?
      private var hadTokens = false
      private var lastStyledText: String?

      init(_ parent: MacComposerTextEditor) { self.parent = parent }

      func attach(_ input: Input) {
        self.input = input
        input.delegate = self
        input.owner = self
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
          NotificationCenter.default.addObserver(
            self, selector: #selector(undoChanged), name: name, object: undo)
        }
      }

      func detach() {
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
          NotificationCenter.default.removeObserver(self, name: name, object: undo)
        }
        input?.delegate = nil
        input?.owner = nil
        input = nil
      }

      func undoManager(for view: NSTextView) -> UndoManager? { undo }

      @objc private func undoChanged() { edited(isUndoOrRedo: true) }

      func update(enabled: Bool) {
        guard let input else { return }
        if input.isEditable != enabled { input.isEditable = enabled }
        let draft = parent.text
        if lastModel != draft {
          lastModel = draft
          if input.string != draft {
            replacing = true
            if input.hasMarkedText() { input.unmarkText() }
            input.breakUndoCoalescing()
            input.string = draft
            undo.removeAllActions()
            let caret = NSRange(location: draft.utf16.count, length: 0)
            input.setSelectedRange(caret)
            input.scrollRangeToVisible(caret)
            replacing = false
            lastStyledText = nil
          }
        }
        style(input, draft: draft)
        if lastFocus != parent.focus {
          lastFocus = parent.focus
          scheduleFocus()
        }
      }

      func textDidChange(_ notification: Notification) { edited() }

      func textView(
        _ textView: NSTextView,
        shouldChangeTypingAttributes oldTypingAttributes: [String: Any],
        toAttributes newTypingAttributes: [NSAttributedString.Key: Any]
      ) -> [NSAttributedString.Key: Any] {
        guard let baseColor else { return newTypingAttributes }
        guard
          newTypingAttributes[.backgroundColor] != nil
            || newTypingAttributes[.foregroundColor] as? NSColor != baseColor
        else { return newTypingAttributes }
        var attributes = newTypingAttributes
        attributes[.foregroundColor] = baseColor
        attributes.removeValue(forKey: .backgroundColor)
        return attributes
      }

      func edited(isUndoOrRedo: Bool = false) {
        guard !replacing, let input, !input.hasMarkedText() else { return }
        let draft = ComposerDraft.editorText(input.string)
        lastModel = draft
        parent.references?.edited(
          draft, isUndoOrRedo: isUndoOrRedo || undo.isUndoing || undo.isRedoing)
        if parent.text != draft { parent.text = draft }
        style(input, draft: draft)
      }

      func setFocus(_ focused: Bool) {
        lastFocus = focused
        if parent.focus != focused { parent.focus = focused }
      }

      func scheduleFocus() {
        guard !focusScheduled else { return }
        focusScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
          MainActor.assumeIsolated {
            guard let self else { return }
            self.focusScheduled = false
            guard let input = self.input, let window = unsafe input.window else { return }
            if input.focusBinding?.restore(input, in: window) == true { return }
            if self.parent.focus && input.isEditable {
              if window.firstResponder !== input { window.makeFirstResponder(input) }
            } else if window.firstResponder === input {
              window.makeFirstResponder(nil)
            }
          }
        }
      }

      private func updatePlaceholder(_ input: Input, typographyChanged: Bool, empty: Bool) {
        if typographyChanged || input.placeholder?.string != parent.placeholder
          || input.compactPlaceholder?.string != parent.compactPlaceholder
        {
          let style = parent.style
          let paragraph = NSMutableParagraphStyle()
          paragraph.lineSpacing = style.leading
          input.setAccessibilityPlaceholderValue(parent.placeholder)
          let attributes: [NSAttributedString.Key: Any] = [
            .font: style.nativeFont, .paragraphStyle: paragraph,
            .foregroundColor: style.cli?.placeholder.platformColor ?? NSColor.secondaryLabelColor,
          ]
          input.placeholder = NSAttributedString(string: parent.placeholder, attributes: attributes)
          input.compactPlaceholder = parent.compactPlaceholder.map {
            NSAttributedString(string: $0, attributes: attributes)
          }
          if empty { input.needsDisplay = true }
        }
      }

      private func style(_ input: Input, draft: String) {
        guard !input.hasMarkedText() else { return }
        let style = parent.style
        let typographyChanged = lastStyle != style
        let styleChanged = typographyChanged || source != parent.source || accent != parent.accent
        updatePlaceholder(input, typographyChanged: typographyChanged, empty: draft.isEmpty)
        guard styleChanged || lastStyledText != draft, let storage = unsafe input.textStorage else {
          return
        }
        if typographyChanged {
          let paragraph = NSMutableParagraphStyle()
          paragraph.lineSpacing = style.leading
          let font = style.nativeFont
          let color = style.cli?.text.platformColor ?? NSColor.textColor
          baseColor = color
          input.font = font
          input.textColor = color
          input.defaultParagraphStyle = paragraph
          input.typingAttributes = [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
          ]
          if storage.length > 0 {
            storage.addAttribute(
              .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: storage.length)
            )
          }
          lastStyle = style
        }
        let tokens = ComposerTokens(draft: draft, source: parent.source).tokens
        if hadTokens || !tokens.isEmpty || styleChanged {
          ComposerTextTint.apply(
            tokens, to: storage, accent: parent.accent, base: baseColor ?? .textColor)
        }
        hadTokens = !tokens.isEmpty
        source = parent.source
        accent = parent.accent
        lastStyledText = draft
      }

      func handle(_ event: NSEvent) -> Bool {
        guard let input else { return false }
        return shortcuts.handle(
          code: event.keyCode, flags: event.modifierFlags, isRepeat: event.isARepeat,
          acceptsCommands: input.isEditable && !input.hasMarkedText()
        ) { key, modifiers in
          let atBoundary: Bool
          if key == .upArrow || key == .downArrow {
            let selection = input.selectedRange()
            let edge = key == .upArrow ? 0 : input.string.utf16.count
            atBoundary = selection.length == 0 && selection.location == edge
          } else {
            atBoundary = false
          }
          return parent.shortcut(key, modifiers, atBoundary, undo)
        }
      }
    }
  }
#endif
