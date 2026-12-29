#if os(iOS)
  import AVFoundation
  import Foundation
  import Observation
  import OmnigentPlatform
  import Speech
  import UIKit
  struct TouchComposerTextEditor: NativeControlConfiguration {
    @NativeValue var text: String
    let source: ComposerTokenSource
    let style: ComposerDraftStyle
    let placeholder: String
    let minLines, maxLines: Int
    @NativeValue var focus: Bool
    let shortcut: (ShortcutKey, ShortcutModifiers, Bool, UndoManager?) -> ShortcutResult
    var accent = NativeColor.systemAccent
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    typealias Control = Input
    func makeControl(context: Context) -> Input {
      let input = Input()
      (input.backgroundColor, input.allowsEditingTextAttributes) = (.clear, false)
      input.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
      input.textContainer.lineFragmentPadding = ComposerDraftStyle.horizontalPadding
      input.identify("composer-input", label: sloc("Message"))
      input.installPlaceholder()
      (input.delegate, input.owner) = (context.coordinator, context.coordinator)
      return input
    }
    func measure(_ proposal: ControlSizeLimit, control input: Input, context: Context) -> CGSize? {
      let draft = input.composing ? input.text ?? text : text
      let size = input.measurement.size(
        of: draft, proposedWidth: proposal.width, style: style, minLines: minLines,
        maxLines: maxLines)
      let vert = input.textContainerInset.top + input.textContainerInset.bottom
      return CGSize(width: size.width, height: size.height + vert)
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
      (input.delegate, input.owner) = (nil, nil)
    }
    final class Coordinator: NSObject, UITextViewDelegate {
      var parent: TouchComposerTextEditor
      private var lastModel: String?
      private var (updating, focusScheduled) = (false, false)
      private let styler = ComposerTextStyler()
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
        (input.text, input.selectedRange) = (draft, NSRange(location: draft.utf16.count, length: 0))
        input.undoManager?.removeAllActions()
        input.invalidateIntrinsicContentSize()
        styler.invalidateAll()
        updating = false
      }
      func textViewDidChange(_ textView: UITextView) {
        guard let input = textView as? Input else { return }
        input.updatePlaceholderVisibility()
        guard !updating, !input.composing else { return }
        if let lastModel, parent.text != lastModel {
          syncDraft(input)
          return
        }
        let draft = ComposerDraft.editorText(input.text ?? "")
        if draft != parent.text {
          (lastModel, parent.text) = (draft, draft)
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
        MainRunLoop.onMain { [weak self, weak input] in
          guard let self else { return }
          focusScheduled = false
          guard let input, input.owner === self, input.window != nil else { return }
          if parent.focus, input.isEditable {
            input.becomeFirstResponder()
          } else if input.isFirstResponder {
            input.resignFirstResponder()
          }
        }
      }
      private func applyStyle(_ input: Input, draft: String) {
        guard !input.composing, !updating else { return }
        updating = true
        defer { updating = false }
        let storage = input.textStorage
        styler.apply(
          draft: draft, style: parent.style, source: parent.source, accent: parent.accent,
          storage: storage
        ) { font, base, para in
          (input.font, input.textColor) = (font, base)
          let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: base, .paragraphStyle: para,
          ]
          storage.addAttributes(attrs, range: NSRange(location: 0, length: storage.length))
          input.typingAttributes = attrs
        }
      }
    }
    final class Input: UITextView {
      weak var owner: Coordinator?
      let measurement = ComposerDraftMeasurement()
      private let placeholderLabel = UILabel()
      private var (placeholderStyle, marking): (ComposerDraftStyle?, Bool) = (nil, false)
      private var handled: Set<UIKeyboardHIDUsage> = []
      var composing: Bool { marking || markedTextRange != nil }
      func installPlaceholder() {
        (placeholderLabel.numberOfLines, placeholderLabel.isAccessibilityElement) = (0, false)
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)
      }
      func setPlaceholder(_ text: String, style: ComposerDraftStyle) {
        if placeholderLabel.text != text || placeholderStyle != style {
          placeholderStyle = style
          placeholderLabel.attributedText = NSAttributedString(
            string: text, attributes: style.placeholderAttributes)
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
        let (inset, margin) = (textContainerInset, textContainer.lineFragmentPadding)
        let width = max(0, bounds.width - inset.left - inset.right - 2 * margin)
        let align: NSTextAlignment =
          effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        if placeholderLabel.textAlignment != align { placeholderLabel.textAlignment = align }
        let box = CGSize(width: width, height: .greatestFiniteMagnitude)
        let size = placeholderLabel.sizeThatFits(box)
        placeholderLabel.frame = CGRect(
          x: inset.left + margin, y: inset.top, width: width, height: size.height)
      }
      override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { owner?.syncFocus(self) }
      }
      @discardableResult override func resignFirstResponder() -> Bool {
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
      private static let modifierMap: [(UIKeyModifierFlags, ShortcutModifiers)] = [
        (.shift, .shift), (.alternate, .option), (.command, .command), (.control, .control),
      ]
      func handle(_ code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags) -> Bool {
        guard isEditable, !composing, let owner, let key = Self.keys[code] else { return false }
        let mods = Self.modifierMap.reduce(into: ShortcutModifiers()) { out, pair in
          if flags.contains(pair.0) { out.insert(pair.1) }
        }
        let atBoundary =
          selectedRange.length == 0
          && selectedRange.location == (key == .upArrow ? 0 : textStorage.length)
        return owner.parent.shortcut(key, mods, atBoundary, undoManager) == .handled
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
        presses.filter { $0.key.map { handled.remove($0.keyCode) == nil } ?? true }
      }
    }
  }
  @Observable final class SpeechDictation {
    static let shared = SpeechDictation()
    private(set) var isListening = false
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var dictationSessionID: UUID?
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var hasActiveAudioSession = false
    nonisolated private enum StartError: LocalizedError {
      case noAudioInput
      var errorDescription: String? {
        switch self {
        case .noAudioInput: "No audio input is available right now."
        }
      }
    }
    // coverage:off the microphone and speech recognizer, by consent; iOS flow backlog: dictate
    func toggle(update: @escaping @MainActor (String) -> Void) async -> String? {
      if isListening || isStarting {
        stop()
        return nil
      }
      let token = UUID()
      (dictationSessionID, isStarting) = (token, true)
      defer { if dictationSessionID == token { isStarting = false } }
      let granted = await Self.authorized()
      guard dictationSessionID == token else { return nil }
      guard granted else {
        dictationSessionID = nil
        return "Allow Omnigent to use the microphone and speech recognition in Settings to dictate."
      }
      guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
        dictationSessionID = nil
        return "Dictation is unavailable right now."
      }
      do {
        try start(recognizer, token: token, update: update)
        return nil
      } catch {
        stop()
        return "Dictation could not start: \(error.localizedDescription)"
      }
    }
    private func start(
      _ recognizer: SFSpeechRecognizer, token: UUID, update: @escaping @MainActor (String) -> Void
    ) throws {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .measurement, options: .duckOthers)
      try session.setActive(true, options: .notifyOthersOnDeactivation)
      hasActiveAudioSession = true
      let (engine, request) = (AVAudioEngine(), SFSpeechAudioBufferRecognitionRequest())
      request.shouldReportPartialResults = true
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      guard format.sampleRate > 0, format.channelCount > 0 else { throw StartError.noAudioInput }
      (self.engine, self.request) = (engine, request)
      input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tap(request))
      engine.prepare()
      try engine.start()
      isListening = true
      task = recognizer.recognitionTask(with: request) { [weak self] result, error in
        let text = result?.bestTranscription.formattedString
        let finished = error != nil || result?.isFinal == true
        Task { @MainActor in
          guard let self, self.dictationSessionID == token else { return }
          if let text { update(text) }
          if finished { self.stop() }
        }
      }
    }
    // coverage:on
    func stop() {
      (dictationSessionID, isStarting) = (nil, false)
      engine?.stop()
      engine?.inputNode.removeTap(onBus: 0)
      request?.endAudio()
      task?.finish()
      (engine, request, task) = (nil, nil, nil)
      if isListening { isListening = false }
      guard hasActiveAudioSession else { return }
      hasActiveAudioSession = false
      do {
        try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      } catch {
        // coverage:off another app holding the audio session, on a device that is playing
        return  // coverage:on
      }
    }
    static func appending(_ words: String, to base: String) -> String {
      guard !base.isEmpty, base.last?.isWhitespace == false else { return base + words }
      return base + " " + words
    }
    // coverage:off the audio thread's tap and consent prompts; iOS flow backlog: dictate
    nonisolated private static func tap(_ request: SFSpeechAudioBufferRecognitionRequest)
      -> AVAudioNodeTapBlock
    { { buffer, _ in request.append(buffer) } }
    private static func authorized() async -> Bool {
      let speech = await withCheckedContinuation { cont in
        SFSpeechRecognizer.requestAuthorization { @Sendable status in cont.resume(returning: status)
        }
      }
      guard speech == .authorized else { return false }
      return await AVAudioApplication.requestRecordPermission()
    }  // coverage:on
  }
#endif
