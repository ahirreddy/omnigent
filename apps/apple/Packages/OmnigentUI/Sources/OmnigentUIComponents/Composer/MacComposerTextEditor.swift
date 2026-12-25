#if os(macOS)
  import AppKit
  public import OmnigentPlatform
  struct MacComposerTextEditor: NativeControlConfiguration {
    @NativeValue var text: String
    let source: ComposerTokenSource
    let style: ComposerDraftStyle
    let placeholder: String
    var compactPlaceholder: String?
    let minLines, maxLines: Int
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
      (scroll.drawsBackground, scroll.borderType) = (false, .noBorder)
      (scroll.hasHorizontalScroller, scroll.autohidesScrollers) = (false, true)
      (input.drawsBackground, input.isRichText) = (false, false)
      (input.importsGraphics, input.allowsUndo, input.textContainerInset) = (false, true, .zero)
      unsafe input.textContainer?.lineFragmentPadding = ComposerDraftStyle.horizontalPadding
      input.identify("composer-input", label: "Message")
      context.coordinator.attach(input)
      return scroll
    }
    func measure(_ limit: ControlSizeLimit, control view: NSScrollView, context: Context) -> CGSize?
    {
      (view.documentView as? Input)?.measurement.size(
        of: text, proposedWidth: limit.width, style: style, minLines: minLines, maxLines: maxLines)
    }
    func refresh(_ scroll: NSScrollView, context: Context) {
      if let input = scroll.documentView as? Input {
        let env = context.environment
        var binding = env.isActiveTabPane ? env.workspaceComposerFocus : nil
        binding?.owner = env.workspaceComposerOwner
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
      private let (shortcuts, styler) = (MacComposerShortcuts(), ComposerTextStyler())
      private var lastModel: String?
      private var (replacing, focusScheduled, lastFocus) = (false, false, false)
      init(_ parent: MacComposerTextEditor) { self.parent = parent }
      private static let undoNames: [Notification.Name] = [
        .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
      ]
      func attach(_ input: Input) {
        (self.input, input.delegate, input.owner) = (input, self, self)
        for name in Self.undoNames {
          NotificationCenter.default.addObserver(
            self, selector: #selector(undoChanged), name: name, object: undo)
        }
      }
      func detach() {
        for name in Self.undoNames {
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
            styler.invalidateText()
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
        _ textView: NSTextView, shouldChangeTypingAttributes old: [String: Any],
        toAttributes next: [NSAttributedString.Key: Any]
      ) -> [NSAttributedString.Key: Any] {
        guard let baseColor = styler.baseColor,
          next[.backgroundColor] != nil || next[.foregroundColor] as? NSColor != baseColor
        else { return next }
        var attrs = next
        attrs[.foregroundColor] = baseColor
        attrs.removeValue(forKey: .backgroundColor)
        return attrs
      }
      func edited(isUndoOrRedo: Bool = false) {
        guard !replacing, let input, !input.hasMarkedText() else { return }
        let draft = ComposerDraft.editorText(input.string)
        lastModel = draft
        let undoing = isUndoOrRedo || undo.isUndoing || undo.isRedoing
        parent.references?.edited(draft, isUndoOrRedo: undoing)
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
      private func style(_ input: Input, draft: String) {
        guard !input.hasMarkedText() else { return }
        let style = parent.style
        if styler.typographyChanged(for: style) || input.placeholder?.string != parent.placeholder
          || input.compactPlaceholder?.string != parent.compactPlaceholder
        {
          input.setAccessibilityPlaceholderValue(parent.placeholder)
          let attrs = style.placeholderAttributes
          input.placeholder = NSAttributedString(string: parent.placeholder, attributes: attrs)
          input.compactPlaceholder = parent.compactPlaceholder.map {
            NSAttributedString(string: $0, attributes: attrs)
          }
          if draft.isEmpty { input.needsDisplay = true }
        }
        guard let storage = unsafe input.textStorage else { return }
        styler.apply(
          draft: draft, style: style, source: parent.source, accent: parent.accent, storage: storage
        ) { font, color, para in
          (input.font, input.textColor, input.defaultParagraphStyle) = (font, color, para)
          input.typingAttributes = [.font: font, .foregroundColor: color, .paragraphStyle: para]
          if storage.length > 0 {
            let full = NSRange(location: 0, length: storage.length)
            storage.addAttribute(.paragraphStyle, value: para, range: full)
          }
        }
      }
      func handle(_ event: NSEvent) -> Bool {
        guard let input else { return false }
        let accepts = input.isEditable && !input.hasMarkedText()
        return shortcuts.handle(
          code: event.keyCode, flags: event.modifierFlags, isRepeat: event.isARepeat,
          acceptsCommands: accepts
        ) { key, mods in
          let sel = input.selectedRange()
          let boundary =
            (key == .upArrow || key == .downArrow) && sel.length == 0
            && sel.location == (key == .upArrow ? 0 : input.string.utf16.count)
          return parent.shortcut(key, mods, boundary, undo)
        }
      }
    }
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
        width < hintWidth ? (compactPlaceholder ?? placeholder) : placeholder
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
        let base = super.accessibilityCustomActions() ?? []
        guard let expansion = owner?.parent.expansion else { return base }
        let name = expansion.wrappedValue ? "Collapse Editor" : "Expand Editor"
        let action = NSAccessibilityCustomAction(name: name) { [weak self] in
          MainActor.assumeIsolated {
            guard let cur = self?.owner?.parent.expansion else { return false }
            cur.wrappedValue.toggle()
            return true
          }
        }
        return base + [action]
      }
      override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable, owner?.parent.references != nil,
          let types = NSPasteboard.general.types,
          types.contains(.fileURL) || types.contains(.tiff) || types.contains(.png)
        {
          return true
        }
        return super.validateMenuItem(item)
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
        let active = unsafe window?.firstResponder === self
        if active, event.modifierFlags.contains(.command), owner?.handle(event) == true {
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
  final class MacComposerShortcuts {
    private static let keys: [UInt16: ShortcutKey] = [
      36: .return, 76: .return, 48: .tab, 51: .delete, 53: .escape, 125: .downArrow, 126: .upArrow,
    ]
    private static let modifierMap: [(NSEvent.ModifierFlags, ShortcutModifiers)] = [
      (.shift, .shift), (.option, .option), (.command, .command), (.control, .control),
    ]
    private var handledKey: UInt16?
    func handle(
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
      let mods = Self.modifierMap.reduce(into: ShortcutModifiers()) { out, pair in
        if flags.contains(pair.0) { out.insert(pair.1) }
      }
      guard perform(key, mods) == .handled else { return false }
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
        (self.input, self.window, self.owner, self.host) = (input, window, owner, host)
        (self.tab, text, ranges) = (tab, input.string, input.selectedRanges)
      }
    }
  }
  private final class MacComposerHost { var disappeared = false }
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
    func restore(_ input: NSTextView, in window: NSWindow) -> Bool {
      guard let saved = focus.saved, saved.host !== host, saved.host.disappeared,
        saved.window === window, let owner
      else { return false }
      guard saved.tab == tab else {
        focus.saved = nil
        return false
      }
      guard saved.owner === owner else {
        if !saved.awaitingOtherPanes {
          saved.awaitingOtherPanes = true
          // Sibling editors already mounting in this pass may still claim the selection.
          RunLoop.main.perform(inModes: [.common]) { [weak focus, weak saved] in
            MainActor.assumeIsolated {
              if let saved, focus?.saved === saved { focus?.saved = nil }
            }
          }
        }
        return false
      }
      focus.saved = nil
      let resp = window.firstResponder
      let canClaim =
        resp == nil || resp === window || resp === window.contentView
        || resp === saved.input || resp === input
      guard input.isEditable, !input.hasMarkedText(), window.attachedSheet == nil, canClaim,
        input.string.utf16.elementsEqual(saved.text.utf16), window.makeFirstResponder(input)
      else { return false }
      input.selectedRanges = saved.ranges
      input.scrollRangeToVisible(input.selectedRange())
      return true
    }
  }
  extension NativeViewContext {
    private enum WorkspaceFocusTag {}
    private enum WorkspaceOwnerTag {}
    var workspaceComposerFocus: MacComposerFocusBinding? {
      get { self[NilContextKey<WorkspaceFocusTag, MacComposerFocusBinding>.self] }
      set { self[NilContextKey<WorkspaceFocusTag, MacComposerFocusBinding>.self] = newValue }
    }
    /// Identifies the live conversation whose native composer is displayed.
    public var workspaceComposerOwner: AnyObject? {
      get { self[NilContextKey<WorkspaceOwnerTag, AnyObject>.self] }
      set { self[NilContextKey<WorkspaceOwnerTag, AnyObject>.self] = newValue }
    }
  }
  /// A single mounted workspace. Its editor may be replaced without replacing the window.
  @MainActor public final class MacWorkspaceComposerHost {
    private let (focus, host): (MacWorkspaceComposerFocus, MacComposerHost)
    /// Uses the selection retained by the owning workspace.
    public init(_ focus: MacWorkspaceComposerFocus) {
      (self.focus, host) = (focus, MacComposerHost())
    }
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
