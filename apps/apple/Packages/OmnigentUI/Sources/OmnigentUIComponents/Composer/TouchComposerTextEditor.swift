#if os(iOS)
  import AVFoundation
  import Observation
  import OmnigentPlatform
  import Speech
  import UIKit

  struct TouchComposerTextEditor: NativeControlConfiguration {
    @NativeValue var text: String
    let source: ComposerTokenSource
    let style: ComposerDraftStyle
    let placeholder: String
    let minLines: Int
    let maxLines: Int
    @NativeValue var focus: Bool
    let shortcut: (ShortcutKey, ShortcutModifiers, Bool, UndoManager?) -> ShortcutResult
    var accent = NativeColor.systemAccent

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    typealias Control = Input
    func makeControl(context: Context) -> Input {
      let input = Input()
      input.backgroundColor = .clear
      input.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
      input.textContainer.lineFragmentPadding = ComposerDraftStyle.horizontalPadding
      input.allowsEditingTextAttributes = false
      input.accessibilityIdentifier = "composer-input"
      input.accessibilityLabel = String(localized: "Message")
      input.installPlaceholder()
      input.delegate = context.coordinator
      input.owner = context.coordinator
      return input
    }

    func measure(_ proposal: ControlSizeLimit, control input: Input, context: Context)
      -> CGSize?
    {
      let draft = input.composing ? input.text ?? text : text
      let size = input.measurement.size(
        of: draft, proposedWidth: proposal.width, style: style, minLines: minLines,
        maxLines: maxLines)
      return CGSize(
        width: size.width,
        height: size.height + input.textContainerInset.top + input.textContainerInset.bottom)
    }

    func refresh(_ input: Input, context: Context) {
      let size = context.environment.dynamicTypeSize.category
      if input.traitCollection.preferredContentSizeCategory != size {
        input.traitOverrides.preferredContentSizeCategory = size
      }
      context.coordinator.parent = self
      context.coordinator.parent.accent = context.environment.controlAccent
      context.coordinator.update(input, enabled: context.environment.isEnabled)
    }

    static func releaseControl(_ input: Input, coordinator: Coordinator) {
      input.delegate = nil
      input.owner = nil
    }

    final class Coordinator: NSObject, UITextViewDelegate {
      var parent: TouchComposerTextEditor
      private var lastModel: String?
      private var updating = false
      private var focusScheduled = false
      private var lastStyle: ComposerDraftStyle?
      private var lastSource: ComposerTokenSource?
      private var lastAccent: NativeColor?
      private var styledText: String?
      private var hadTokens = false

      init(_ parent: TouchComposerTextEditor) { self.parent = parent }

      func update(_ input: Input, enabled: Bool) {
        if input.isEditable != enabled { input.isEditable = enabled }
        syncDraft(input)
        input.setPlaceholder(parent.placeholder, style: parent.style)
        syncFocus(input)
      }

      private func syncDraft(_ input: Input) {
        let draft = parent.text
        defer { applyStyle(input, draft: draft) }
        guard !input.composing, draft != lastModel else { return }
        lastModel = draft
        guard input.text != draft else { return }
        updating = true
        input.text = draft
        input.selectedRange = NSRange(location: draft.utf16.count, length: 0)
        input.undoManager?.removeAllActions()
        input.invalidateIntrinsicContentSize()
        lastStyle = nil
        styledText = nil
        updating = false
      }

      func textViewDidChange(_ textView: UITextView) {
        guard let input = textView as? Input else { return }
        input.updatePlaceholderVisibility()
        guard !updating, !input.composing else { return }
        if let lastModel, parent.text != lastModel {
          // A send, recall or completion changed the model during composition.
          syncDraft(input)
          return
        }
        let draft = ComposerDraft.editorText(input.text ?? "")
        if draft != parent.text {
          lastModel = draft
          parent.text = draft
          input.invalidateIntrinsicContentSize()
        }
        applyStyle(input, draft: draft)
      }

      func textViewDidBeginEditing(_ textView: UITextView) {
        if !parent.focus { parent.focus = true }
      }

      func textViewDidEndEditing(_ textView: UITextView) {
        if parent.focus { parent.focus = false }
      }

      func syncFocus(_ input: Input) {
        guard !focusScheduled, input.isFirstResponder != parent.focus else { return }
        focusScheduled = true
        MainRunLoop.perform { [weak self, weak input] in
          MainActor.assumeIsolated {
            guard let self else { return }
            self.focusScheduled = false
            guard let input, input.owner === self, input.window != nil else { return }
            if self.parent.focus, input.isEditable {
              input.becomeFirstResponder()
            } else if input.isFirstResponder {
              input.resignFirstResponder()
            }
          }
        }
      }

      private func applyStyle(_ input: Input, draft: String) {
        guard !input.composing, !updating else { return }
        let style = parent.style
        let typographyChanged = lastStyle != style
        let styleChanged =
          typographyChanged || lastSource != parent.source || lastAccent != parent.accent
        guard styleChanged || styledText != draft else { return }
        updating = true
        defer { updating = false }
        let base = style.cli?.text.platformColor ?? UIColor.label
        if typographyChanged {
          let font = style.nativeFont
          let paragraph = NSMutableParagraphStyle()
          paragraph.lineSpacing = style.leading
          input.font = font
          input.textColor = base
          let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: base, .paragraphStyle: paragraph,
          ]
          let storage = input.textStorage
          storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
          input.typingAttributes = attributes
        }
        let tokens = ComposerTokens(draft: draft, source: parent.source).tokens
        if hadTokens || !tokens.isEmpty || styleChanged {
          ComposerTextTint.apply(
            tokens, to: input.textStorage, accent: parent.accent, base: base)
        }
        hadTokens = !tokens.isEmpty
        lastSource = parent.source
        lastAccent = parent.accent
        lastStyle = style
        styledText = draft
      }
    }
  }

  extension TouchComposerTextEditor {
    final class Input: UITextView {
      weak var owner: Coordinator?
      let measurement = ComposerDraftMeasurement()
      private let placeholderLabel = UILabel()
      private var placeholderStyle: ComposerDraftStyle?
      private var marking = false
      private var handled: Set<UIKeyboardHIDUsage> = []

      var composing: Bool { marking || markedTextRange != nil }

      func installPlaceholder() {
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)
      }

      func setPlaceholder(_ text: String, style: ComposerDraftStyle) {
        if placeholderLabel.text != text || placeholderStyle != style {
          placeholderStyle = style
          let paragraph = NSMutableParagraphStyle()
          paragraph.lineSpacing = style.leading
          placeholderLabel.attributedText = NSAttributedString(
            string: text,
            attributes: [
              .font: style.nativeFont,
              .foregroundColor: style.cli?.placeholder.platformColor ?? UIColor.secondaryLabel,
              .paragraphStyle: paragraph,
            ])
          setNeedsLayout()
        }
        updatePlaceholderVisibility()
      }

      func updatePlaceholderVisibility() {
        let hidden = textStorage.length > 0
        guard placeholderLabel.isHidden != hidden else { return }
        placeholderLabel.isHidden = hidden
        if !hidden { setNeedsLayout() }
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        guard !placeholderLabel.isHidden else { return }
        let inset = textContainerInset
        let margin = textContainer.lineFragmentPadding
        let width = max(0, bounds.width - inset.left - inset.right - 2 * margin)
        let alignment: NSTextAlignment =
          effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        if placeholderLabel.textAlignment != alignment {
          placeholderLabel.textAlignment = alignment
        }
        let size = placeholderLabel.sizeThatFits(
          CGSize(width: width, height: .greatestFiniteMagnitude))
        placeholderLabel.frame = CGRect(
          x: inset.left + margin, y: inset.top, width: width, height: size.height)
      }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { owner?.syncFocus(self) }
      }

      @discardableResult
      override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { handled.removeAll() }
        return resigned
      }

      override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        marking = true
        super.setMarkedText(markedText, selectedRange: selectedRange)
        marking = false
        updatePlaceholderVisibility()
        invalidateIntrinsicContentSize()
        if !composing { owner?.textViewDidChange(self) }
      }

      override func unmarkText() {
        super.unmarkText()
        owner?.textViewDidChange(self)
      }

      func handle(_ code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags) -> Bool {
        guard isEditable, !composing, let owner, let key = Self.keys[code] else { return false }
        var modifiers: ShortcutModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.alternate) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        let edge = key == .upArrow ? 0 : textStorage.length
        let atBoundary = selectedRange.length == 0 && selectedRange.location == edge
        return owner.parent.shortcut(key, modifiers, atBoundary, undoManager) == .handled
      }

      private static let keys: [UIKeyboardHIDUsage: ShortcutKey] = [
        .keyboardReturnOrEnter: .return, .keypadEnter: .return, .keyboardTab: .tab,
        .keyboardUpArrow: .upArrow, .keyboardDownArrow: .downArrow,
        .keyboardDeleteOrBackspace: .delete, .keyboardEscape: .escape,
      ]

      override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = presses.filter { press in
          guard let key = press.key else { return true }
          if handled.contains(key.keyCode) { return false }
          guard handle(key.keyCode, flags: key.modifierFlags) else { return true }
          handled.insert(key.keyCode)
          return false
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
      }

      override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = finish(presses)
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
      }

      override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = finish(presses)
        if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
      }

      private func finish(_ presses: Set<UIPress>) -> Set<UIPress> {
        presses.filter { press in
          guard let code = press.key?.keyCode else { return true }
          return handled.remove(code) == nil
        }
      }
    }
  }

  /// Dictation into the composer on iPhone and iPad, where apps cannot start the keyboard's own:
  /// the microphone through on-device speech recognition, the words appended to the draft as
  /// they are recognized. Mic (or ⌥⌘V) starts it and again stops it.
  @Observable
  final class SpeechDictation {
    /// The app's one dictation: there is one microphone.
    static let shared = SpeechDictation()

    /// Listening now.
    private(set) var isListening = false
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?

    // coverage:off the microphone and speech recognizer, by consent; iOS flow backlog: dictate
    /// Starts listening, or stops when already listening.
    /// - Parameter update: Receives the words recognized so far.
    /// - Returns: Why dictation could not start, or `nil`.
    func toggle(update: @escaping @MainActor (String) -> Void) async -> String? {
      if isListening {
        stop()
        return nil
      }
      guard await Self.authorized() else {
        return "Allow Omnigent to use the microphone and speech recognition in Settings to dictate."
      }
      guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
        return "Dictation is unavailable right now."
      }
      do {
        try start(recognizer, update: update)
        return nil
      } catch {
        stop()
        return "Dictation could not start: \(error.localizedDescription)"
      }
    }

    private func start(
      _ recognizer: SFSpeechRecognizer, update: @escaping @MainActor (String) -> Void
    ) throws {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .measurement, options: .duckOthers)
      try session.setActive(true, options: .notifyOthersOnDeactivation)
      let engine = AVAudioEngine()
      let request = SFSpeechAudioBufferRecognitionRequest()
      request.shouldReportPartialResults = true
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(request))
      engine.prepare()
      try engine.start()
      self.engine = engine
      self.request = request
      isListening = true
      task = recognizer.recognitionTask(with: request) { [weak self] result, error in
        let text = result?.bestTranscription.formattedString
        let finished = error != nil || result?.isFinal == true
        Task { @MainActor in
          if let text { update(text) }
          if finished { self?.stop() }
        }
      }
    }
    // coverage:on

    /// Stops listening and releases the microphone.
    func stop() {
      engine?.stop()
      engine?.inputNode.removeTap(onBus: 0)
      request?.endAudio()
      task?.finish()
      engine = nil
      request = nil
      task = nil
      if isListening { isListening = false }
      do {
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      } catch {
        // coverage:off another app holding the audio session, on a device that is playing
        // Another app's audio keeps the session; nothing to undo here.
        return
        // coverage:on
      }
    }

    /// `words` after the draft that was there when dictation started.
    static func appending(_ words: String, to base: String) -> String {
      guard !base.isEmpty, base.last?.isWhitespace == false else { return base + words }
      return base + " " + words
    }

    // coverage:off the audio thread's tap and consent prompts; iOS flow backlog: dictate
    /// The microphone tap, which runs on the audio thread, so it must not be main-actor
    /// isolated.
    nonisolated private static func tap(
      _ request: SFSpeechAudioBufferRecognitionRequest
    ) -> AVAudioNodeTapBlock {
      { buffer, _ in request.append(buffer) }
    }

    private static func authorized() async -> Bool {
      let speech = await withCheckedContinuation { continuation in
        // The system answers on a queue of its own.
        SFSpeechRecognizer.requestAuthorization { @Sendable status in
          continuation.resume(returning: status)
        }
      }
      guard speech == .authorized else { return false }
      return await AVAudioApplication.requestRecordPermission()
    }
    // coverage:on
  }
#endif
