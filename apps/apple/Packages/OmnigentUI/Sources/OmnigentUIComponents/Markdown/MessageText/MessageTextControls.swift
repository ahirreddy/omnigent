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
    private let code: String
    private let language: String?
    private let palette: MessageTextPalette
    private var reset: Task<Void, Never>?
    /// Wrap was turned on or off.
    var wrapChanged: ((Bool) -> Void)?

    /// Whether long lines wrap; otherwise they scroll sideways.
    var wrapsLines: Bool {
      get { wrapButton.state == .on }
      set {
        wrapButton.state = newValue ? .on : .off
        showWrap()
      }
    }

    init(language: String?, code: String, palette: MessageTextPalette) {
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
      for button in [copyButton, downloadButton, wrapButton] {
        // Copy is as wide as its icon, the gap and its title, unrounded, as SwiftUI lays it out.
        let content =
          button === copyButton
          ? (button.image?.size.width ?? 0) + Theme.Spacing.extraSmall
            + button.attributedTitle.size().width : 0
        let width = max(target, content)
        button.frame = CGRect(x: trailing - width, y: top, width: width, height: target)
        trailing -= width + Theme.Spacing.small
      }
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

  /// A table's controls in a row under it: the SwiftUI table's own row
  /// (``MarkdownTableControlsRow``), Copy and Download menus and Expand, which shows the table on
  /// its own in a sheet.
  final class MessageTableControlsView: NSView {
    let hosting: NSHostingView<AnyView>

    init(table: MarkdownTable, palette: MessageTextPalette) {
      let style = palette.style
      hosting = NSHostingView(
        rootView: AnyView(
          MarkdownTableControlsRow(table: table)
            .environment(\.typeRamp, style.ramp)
            .environment(\.colorScheme, style.isDark ? .dark : .light)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)))
      // Its frame is the controls' band, set in layout: it makes no constraints for the
      // window's constraint pass.
      hosting.sizingOptions = []
      hosting.safeAreaRegions = []
      super.init(frame: .zero)
      addSubview(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      if hosting.frame != bounds { hosting.frame = bounds }
    }
  }
#endif
