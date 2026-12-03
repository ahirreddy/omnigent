#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import SwiftUI

  /// A code block's controls, as ``CodeBlockView`` draws them: Wrap, Download and a Copy button
  /// that says "Copied" for a moment. The text draws the language beside them.
  final class MessageCodeHeaderView: NSView {
    private let labelFont: NSFont
    let wrapButton: NSButton
    let downloadButton: NSButton
    let copyButton: MessageHoverButton
    private var code: String
    private var language: String?
    private let languageLabel: NSTextField?
    private let palette: MessageTextPalette
    private var reset: Task<Void, Never>?
    /// Wrap was turned on or off.
    var wrapChanged: ((Bool) -> Void)?
    var rightToLeft = false {
      didSet {
        guard oldValue != rightToLeft else { return }
        languageLabel?.alignment = rightToLeft ? .right : .left
        needsLayout = true
      }
    }

    /// Whether long lines wrap; otherwise they scroll sideways.
    var wrapsLines: Bool {
      get { wrapButton.state == .on }
      set {
        wrapButton.state = newValue ? .on : .off
        showWrap()
      }
    }

    init(language: String?, code: String, palette: MessageTextPalette, showsLanguage: Bool = false)
    {
      languageLabel =
        showsLanguage ? NSTextField(labelWithString: CodeLanguageName.label(for: language)) : nil
      self.code = code
      self.language = language
      self.palette = palette
      labelFont = palette.sectionFont
      let symbolSize = palette.style.ramp.body
      wrapButton = Self.iconButton(
        "text.word.spacing", label: "Wrap code lines", size: symbolSize)
      downloadButton = Self.iconButton(
        "arrow.down.circle", label: "Download code", size: symbolSize)
      copyButton = MessageHoverButton(highlight: palette.hover)
      super.init(frame: .zero)
      wrapButton.setButtonType(.pushOnPushOff)
      wrapButton.state = .on
      wrapButton.setAccessibilityLabel("Wrap code lines")
      wrapButton.target = self
      wrapButton.action = #selector(toggleWrap)
      downloadButton.toolTip = "Download code"
      downloadButton.setAccessibilityLabel("Download code")
      downloadButton.setAccessibilityIdentifier("markdown.code.download")
      downloadButton.target = self
      downloadButton.action = #selector(download)
      copyButton.isBordered = false
      copyButton.imagePosition = .imageLeading
      copyButton.imageHugsTitle = true
      copyButton.font = palette.sectionFont
      copyButton.contentTintColor = palette.secondary
      copyButton.toolTip = "Copy code"
      copyButton.target = self
      copyButton.action = #selector(copyCode)
      for button in [wrapButton, downloadButton] { button.contentTintColor = palette.secondary }
      showWrap()
      showCopied(false)
      if let languageLabel {
        languageLabel.font = labelFont
        languageLabel.textColor = palette.secondary
        languageLabel.lineBreakMode = .byTruncatingTail
        languageLabel.maximumNumberOfLines = 1
        addSubview(languageLabel)
      }
      addSubview(wrapButton)
      addSubview(downloadButton)
      addSubview(copyButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// A borderless button showing one symbol, which names it to accessibility.
    private static func iconButton(_ name: String, label: String, size: CGFloat) -> NSButton {
      let button = NSButton(title: "", target: nil, action: nil)
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.setAccessibilityLabel(label)
      button.image = NSImage(systemSymbolName: name, accessibilityDescription: label)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular))
      return button
    }

    override func layout() {
      super.layout()
      let target = Theme.Control.target
      let top = ((bounds.height - target) / 2).rounded()
      var trailing = bounds.maxX - Theme.Spacing.medium
      if let languageLabel {
        let remaining =
          bounds.width - 2 * Theme.Spacing.medium - 2 * target - 3 * Theme.Spacing.small
        let compact = remaining < languageLabel.intrinsicContentSize.width + copyWidth
        let position: NSControl.ImagePosition = compact ? .imageOnly : .imageLeading
        if copyButton.imagePosition != position { copyButton.imagePosition = position }
      }
      for button in [copyButton, downloadButton, wrapButton] {
        // Copy is as wide as its icon, the gap and its title, unrounded, as SwiftUI lays it out.
        let content =
          button === copyButton && button.imagePosition != .imageOnly
          ? copyWidth : 0
        let width = max(target, content)
        button.frame = CGRect(
          x: rightToLeft ? bounds.maxX - trailing : trailing - width, y: top, width: width,
          height: target)
        trailing -= width + Theme.Spacing.small
      }
      if let languageLabel {
        let height = languageLabel.intrinsicContentSize.height
        let width = max(0, trailing - Theme.Spacing.medium)
        languageLabel.frame = CGRect(
          x: rightToLeft ? bounds.maxX - Theme.Spacing.medium - width : Theme.Spacing.medium,
          y: palette.codeHeaderBaseline - languageLabel.firstBaselineOffsetFromTop,
          width: width, height: height)
      }
    }

    private var copyWidth: CGFloat {
      (copyButton.image?.size.width ?? 0) + Theme.Spacing.extraSmall
        + copyButton.attributedTitle.size().width
    }

    var preferredWidth: CGFloat {
      2 * Theme.Spacing.medium + 5 * Theme.Spacing.small + 2 * Theme.Control.target
        + (languageLabel?.intrinsicContentSize.width ?? 0) + max(Theme.Control.target, copyWidth)
    }

    /// Reused and streaming blocks keep their controls and copy the current source.
    func setContent(code: String, language: String?) {
      guard self.code != code || self.language != language else { return }
      self.code = code
      self.language = language
      languageLabel?.stringValue = CodeLanguageName.label(for: language)
      reset?.cancel()
      showCopied(false)
    }

    @objc private func toggleWrap() {
      showWrap()
      wrapChanged?(wrapsLines)
    }

    private func showWrap() {
      wrapButton.toolTip = wrapsLines ? "Scroll long lines" : "Wrap long lines"
    }

    @objc private func download() {
      MessageTextExport.save(
        code, name: "snippet.\(CodeFileExtension.for(language))", from: self)
    }

    @objc private func copyCode() {
      Pasteboard.copy(code)
      showCopied(true)
      reset?.cancel()
      reset = Task { [weak self] in
        do {
          try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5)))
        } catch {
          // A newer copy or the view going away cancelled it; that one shows its own state.
          return
        }
        self?.showCopied(false)
      }
    }

    private func showCopied(_ copied: Bool) {
      copyButton.title = copied ? "Copied" : "Copy code"
      copyButton.image = NSImage(
        systemSymbolName: copied ? "checkmark" : "doc.on.doc",
        accessibilityDescription: copied ? "Copied" : "Copy code")?
        .withSymbolConfiguration(
          NSImage.SymbolConfiguration(pointSize: labelFont.pointSize, weight: .medium))
      copyButton.setAccessibilityLabel(copied ? "Copied" : "Copy code")
      needsLayout = true
    }
  }

#endif
