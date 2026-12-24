#if os(macOS)
  import AppKit
  public import OmnigentPlatform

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

  extension MacComposerTextEditor {
    final class Input: NSTextView {
      let measurement = ComposerDraftMeasurement()
      private var hintWidth: CGFloat = 0
      var placeholder: NSAttributedString? {
        didSet { hintWidth = ceil(placeholder?.size().width ?? 0) }
      }
      var compactPlaceholder: NSAttributedString?
      weak var owner: Coordinator?
      var focusBinding: MacComposerFocusBinding?

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { focusBinding?.save(self) }
        super.viewWillMove(toWindow: newWindow)
      }

      func prompt(fitting width: CGFloat) -> NSAttributedString? {
        if width < hintWidth, let compactPlaceholder { return compactPlaceholder }
        return placeholder
      }

      override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let rect = bounds.insetBy(dx: ComposerDraftStyle.horizontalPadding, dy: 0)
        prompt(fitting: rect.width)?.draw(
          with: rect,
          options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
      }

      override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        owner?.setFocus(true)
        return true
      }

      override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        owner?.setFocus(false)
        return true
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        owner?.scheduleFocus()
      }

      override func accessibilityCustomActions() -> [NSAccessibilityCustomAction] {
        guard let expansion = owner?.parent.expansion else {
          return super.accessibilityCustomActions() ?? []
        }
        let title = expansion.wrappedValue ? "Collapse Editor" : "Expand Editor"
        let action = NSAccessibilityCustomAction(name: title) { [weak self] in
          MainActor.assumeIsolated {
            guard let current = self?.owner?.parent.expansion else { return false }
            current.wrappedValue.toggle()
            return true
          }
        }
        return (super.accessibilityCustomActions() ?? []) + [action]
      }

      override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)), isEditable, owner?.parent.references != nil,
          let types = NSPasteboard.general.types,
          types.contains(.fileURL) || types.contains(.tiff) || types.contains(.png)
        {
          return true
        }
        return super.validateMenuItem(menuItem)
      }

      override func deleteBackward(_ sender: Any?) {
        if isEditable, !hasMarkedText(), owner?.parent.references?.backspace() == true { return }
        super.deleteBackward(sender)
      }

      override func paste(_ sender: Any?) {
        if isEditable, owner?.parent.paste(.general) == true { return }
        super.paste(sender)
      }

      override func keyDown(with event: NSEvent) {
        if owner?.handle(event) != true { super.keyDown(with: event) }
      }

      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if unsafe window?.firstResponder === self, event.modifierFlags.contains(.command),
          owner?.handle(event) == true
        {
          return true
        }
        return super.performKeyEquivalent(with: event)
      }

      override func unmarkText() {
        super.unmarkText()
        owner?.edited()
      }
    }
  }

  /// Routes the first key-down for a composer command and consumes its subsequent repeats.
  struct MacComposerShortcuts {
    private static let keys: [UInt16: ShortcutKey] = [
      36: .return, 76: .return, 48: .tab, 51: .delete, 53: .escape,
      125: .downArrow, 126: .upArrow,
    ]
    private var handledKey: UInt16?

    mutating func handle(
      code: UInt16, flags: NSEvent.ModifierFlags, isRepeat: Bool, acceptsCommands: Bool,
      perform: (ShortcutKey, ShortcutModifiers) -> ShortcutResult
    ) -> Bool {
      guard acceptsCommands else {
        handledKey = nil
        return false
      }
      if isRepeat { return handledKey == code }
      handledKey = nil
      guard let key = Self.keys[code] else { return false }
      var modifiers: ShortcutModifiers = []
      if flags.contains(.shift) { modifiers.insert(.shift) }
      if flags.contains(.option) { modifiers.insert(.option) }
      if flags.contains(.command) { modifiers.insert(.command) }
      if flags.contains(.control) { modifiers.insert(.control) }
      guard perform(key, modifiers) == .handled else { return false }
      handledKey = code
      return true
    }
  }

  /// The editor that was active when a server window's content host was removed.
  public final class MacWorkspaceComposerFocus {
    fileprivate var saved: Selection?
    /// Starts with no pending editor for this window.
    public init() {}

    fileprivate final class Selection {
      weak var input: NSTextView?
      weak var window: NSWindow?
      weak var owner: AnyObject?
      let host: MacComposerHost
      let tab: String?
      let text: String
      let ranges: [NSValue]
      var awaitingOtherPanes = false

      init(
        _ input: NSTextView, window: NSWindow, owner: AnyObject, host: MacComposerHost, tab: String?
      ) {
        self.input = input
        self.window = window
        self.owner = owner
        self.host = host
        self.tab = tab
        text = input.string
        ranges = input.selectedRanges
      }
    }
  }

  private final class MacComposerHost {
    var disappeared = false
  }

  struct MacComposerFocusBinding {
    let focus: MacWorkspaceComposerFocus
    fileprivate let host: MacComposerHost
    let tab: String?
    var owner: AnyObject?

    func save(_ input: NSTextView) {
      guard let owner, let window = unsafe input.window, window.firstResponder === input,
        input.isEditable, !input.hasMarkedText()
      else { return }
      let saved = MacWorkspaceComposerFocus.Selection(
        input, window: window, owner: owner, host: host, tab: tab)
      focus.saved = saved
      // An ordinary editor removal inside the same host must not leave a restoration request.
      RunLoop.main.perform(inModes: [.common]) { [weak focus, weak saved] in
        MainActor.assumeIsolated {
          if let saved, !saved.host.disappeared, focus?.saved === saved { focus?.saved = nil }
        }
      }
    }

    private func finishOffering(_ saved: MacWorkspaceComposerFocus.Selection) {
      guard !saved.awaitingOtherPanes else { return }
      saved.awaitingOtherPanes = true
      // Sibling editors already mounting in this pass may still claim the selection.
      RunLoop.main.perform(inModes: [.common]) { [weak focus, weak saved] in
        MainActor.assumeIsolated {
          if let saved, focus?.saved === saved { focus?.saved = nil }
        }
      }
    }

    func restore(_ input: NSTextView, in window: NSWindow) -> Bool {
      guard let saved = focus.saved, saved.host !== host, saved.host.disappeared,
        saved.window === window, let owner
      else { return false }
      guard saved.tab == tab else {
        focus.saved = nil
        return false
      }
      guard saved.owner === owner else {
        finishOffering(saved)
        return false
      }
      focus.saved = nil
      let responder = window.firstResponder
      guard input.isEditable, !input.hasMarkedText(),
        window.attachedSheet == nil,
        responder == nil || responder === window || responder === window.contentView
          || responder === saved.input || responder === input,
        input.string.utf16.elementsEqual(saved.text.utf16),
        window.makeFirstResponder(input)
      else { return false }
      input.selectedRanges = saved.ranges
      input.scrollRangeToVisible(input.selectedRange())
      return true
    }
  }

  extension NativeViewContext {
    var workspaceComposerFocus: MacComposerFocusBinding? {
      get { self[WorkspaceComposerFocusOption.self] }
      set { self[WorkspaceComposerFocusOption.self] = newValue }
    }

    private enum WorkspaceComposerFocusOption: NativeContextKey {
      static let defaultValue: MacComposerFocusBinding? = nil
    }
    /// Identifies the live conversation whose native composer is displayed.
    public var workspaceComposerOwner: AnyObject? {
      get { self[WorkspaceComposerOwnerOption.self] }
      set { self[WorkspaceComposerOwnerOption.self] = newValue }
    }

    private enum WorkspaceComposerOwnerOption: NativeContextKey {
      static let defaultValue: AnyObject? = nil
    }
  }

  /// A single mounted workspace. Its editor may be replaced without replacing the window.
  @MainActor public final class MacWorkspaceComposerHost {
    private let focus: MacWorkspaceComposerFocus
    private let host = MacComposerHost()

    /// Uses the selection retained by the owning workspace.
    public init(_ focus: MacWorkspaceComposerFocus) { self.focus = focus }

    /// Marks editor removals during a whole-workspace replacement.
    public func attached(_ attached: Bool) { host.disappeared = !attached }

    /// Supplies this mount's identity to a pane, invalidating a previous tab's saved draft.
    public func update(_ context: inout NativeViewContext, selectedTab: String?) {
      if let saved = focus.saved, saved.tab != selectedTab { focus.saved = nil }
      context.workspaceComposerFocus = MacComposerFocusBinding(
        focus: focus, host: host, tab: selectedTab)
    }
  }
#endif
