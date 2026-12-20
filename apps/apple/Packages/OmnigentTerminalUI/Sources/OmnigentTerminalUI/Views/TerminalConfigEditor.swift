import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Keep an invalid or unfinished draft out of both the running terminals and UserDefaults.
final class TerminalConfigEditor: NativeView {
  #if os(macOS)
    private let scroll = NSTextView.scrollableTextView()
    private var editor: NSTextView? { scroll.documentView as? NSTextView }
  #else
    private let editor = UITextView()
  #endif

  private lazy var apply = TerminalButton.terminalButton(
    "Apply", target: self, action: #selector(applyDraft))
  private lazy var revert = TerminalButton.terminalButton(
    "Revert", target: self, action: #selector(revertDraft))
  private var saved = ""
  private var enabled = true
  var onApply: ((String) -> Void)?
  var onDraftChanged: (() -> Void)?
  var isDirty: Bool { draft != saved }

  var draft: String {
    get {
      #if os(macOS)
        editor?.string ?? ""
      #else
        editor.text ?? ""
      #endif
    }
    set {
      guard draft != newValue else { return }
      #if os(macOS)
        editor?.string = newValue
      #else
        editor.text = newValue
      #endif
      changed()
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    let name: Notification.Name
    #if os(macOS)
      scroll.borderType = .noBorder
      scroll.wantsLayer = true
      scroll.layer?.cornerRadius = 8
      scroll.layer?.masksToBounds = true
      scroll.layer?.borderWidth = 1
      scroll.layer?.borderColor = NSColor.separatorColor.cgColor
      editor?.textColor = .textColor
      editor?.isRichText = false
      editor?.importsGraphics = false
      editor?.isAutomaticQuoteSubstitutionEnabled = false
      editor?.isAutomaticDashSubstitutionEnabled = false
      editor?.isAutomaticTextReplacementEnabled = false
      editor?.isAutomaticSpellingCorrectionEnabled = false
      editor?.isContinuousSpellCheckingEnabled = false
      editor?.textContainerInset = NSSize(width: 7, height: 9)
      editor?.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
      editor?.setAccessibilityLabel("Ghostty configuration")
      editor?.setAccessibilityIdentifier("settings.terminal-config")
      name = NSText.didChangeNotification
      addSubview(scroll)
    #else
      editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
      editor.layer.cornerRadius = 8
      editor.layer.borderWidth = 1
      editor.layer.borderColor = UIColor.separator.cgColor
      registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
        view.editor.layer.borderColor =
          UIColor.separator.resolvedColor(with: view.traitCollection).cgColor
      }
      editor.backgroundColor = .secondarySystemGroupedBackground
      editor.autocapitalizationType = .none
      editor.autocorrectionType = .no
      editor.smartQuotesType = .no
      editor.smartDashesType = .no
      editor.spellCheckingType = .no
      editor.accessibilityLabel = "Ghostty configuration"
      editor.accessibilityIdentifier = "settings.terminal-config"
      name = UITextView.textDidChangeNotification
      addSubview(editor)
    #endif
    addSubview(apply)
    addSubview(revert)
    NotificationCenter.default.addObserver(
      self, selector: #selector(changed), name: name, object: editor)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func display(_ text: String, enabled: Bool) {
    let preserveDraft = isDirty
    saved = text
    self.enabled = enabled
    if !preserveDraft { draft = text }
    #if os(macOS)
      editor?.isEditable = enabled
    #else
      editor.isEditable = enabled
    #endif
    updateButtons()
  }

  @objc private func applyDraft() {
    guard enabled, isDirty else { return }
    onApply?(draft)
  }

  @objc private func revertDraft() { draft = saved }

  @objc private func changed() {
    updateButtons()
    onDraftChanged?()
  }

  private func updateButtons() {
    apply.isEnabled = enabled && isDirty
    revert.isEnabled = apply.isEnabled
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      effectiveAppearance.performAsCurrentDrawingAppearance {
        scroll.layer?.borderColor = NSColor.separatorColor.cgColor
      }
    }

    override func layout() {
      super.layout()
      arrange()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange()
    }
  #endif

  var height: CGFloat { 156 + max(44, apply.intrinsicContentSize.height) }

  private func arrange() {
    let editorFrame = CGRect(x: 0, y: 0, width: bounds.width, height: 150)
    #if os(macOS)
      scroll.frame = editorFrame
    #else
      editor.frame = editorFrame
    #endif
    let width = min(bounds.width / 2 - 6, max(80, apply.intrinsicContentSize.width))
    apply.frame = CGRect(x: bounds.width - width, y: 156, width: width, height: height - 156)
    revert.frame = apply.frame.offsetBy(dx: -width - 8, dy: 0)
  }
}
