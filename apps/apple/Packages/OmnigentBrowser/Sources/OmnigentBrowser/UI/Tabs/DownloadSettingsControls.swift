#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class DownloadSettingsControls: NSView {
    private let folder = NSTextField(labelWithString: "")
    private let change = NSButton(title: "", target: nil, action: nil)
    private let ask: NSControl
    private let switchRow: BrowsingControlRow?
    private var settings: BrowserDownloadSettings?
    private var locale: Locale?
    private var rtl = false
    override var isFlipped: Bool { true }

    init(inForm: Bool) {
      if inForm {
        ask = NSSwitch()
        switchRow = BrowsingControlRow(control: ask)
      } else {
        let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        checkbox.cell?.wraps = true
        checkbox.lineBreakMode = .byWordWrapping
        ask = checkbox
        switchRow = nil
      }
      super.init(frame: .zero)
      folder.lineBreakMode = .byTruncatingTail
      change.target = self
      change.action = #selector(chooseFolder)
      ask.target = self
      ask.action = #selector(toggleAsk)
      ask.setAccessibilityIdentifier("browser.downloads.ask")
      addSubview(folder)
      addSubview(change)
      addSubview(switchRow ?? ask)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ settings: BrowserDownloadSettings, in environment: NativeViewContext) {
      self.settings = settings
      let locale = environment.locale
      rtl = environment.isRightToLeft
      let font = NSFont.preferredFont(forTextStyle: .callout)
      if self.locale != locale || folder.font != font {
        self.locale = locale
        folder.font = font
        change.title = String(localized: "Change…", locale: locale)
        change.font = font
        let label = String(localized: "Ask where to save each download", locale: locale)
        switchRow?.label(label, font: font)
        if let checkbox = ask as? NSButton {
          checkbox.title = label
          checkbox.font = font
        }
      }
      folder.alignment = rtl ? .right : .left
      let destination = String(
        localized: "Save to \(settings.directory.lastPathComponent)", locale: locale)
      if folder.stringValue != destination { folder.stringValue = destination }
      change.isEnabled = environment.isEnabled
      ask.isEnabled = environment.isEnabled
      switchRow?.setOn(settings.askBeforeDownload)
      if let checkbox = ask as? NSButton {
        checkbox.state = settings.askBeforeDownload ? .on : .off
      }
      needsLayout = true
    }

    @objc private func toggleAsk() {
      settings?.askBeforeDownload = ask.integerValue != 0
    }

    @objc private func chooseFolder() {
      guard let settings else { return }
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.directoryURL = settings.directory
      if panel.runModal() == .OK, let url = panel.url { settings.directory = url }
    }

    private var folderHeight: CGFloat {
      max(folder.intrinsicContentSize.height, change.intrinsicContentSize.height)
    }

    private func askSize(at width: CGFloat) -> CGSize {
      if let switchRow { return CGSize(width: width, height: switchRow.height(at: width)) }
      let size = ask.intrinsicContentSize
      guard width < size.width else { return size }
      let rect = CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
      return CGSize(
        width: rect.width, height: ask.cell?.cellSize(forBounds: rect).height ?? size.height)
    }

    func height(at width: CGFloat) -> CGFloat {
      folderHeight + 6 + askSize(at: width).height
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      let buttonSize = change.intrinsicContentSize
      let labelWidth = min(folder.intrinsicContentSize.width, max(1, width - buttonSize.width - 8))
      let top = folderHeight
      folder.frame = CGRect(
        x: rtl ? width - labelWidth : 0, y: floor((top - folder.intrinsicContentSize.height) / 2),
        width: labelWidth, height: folder.intrinsicContentSize.height)
      let left = labelWidth + 8
      change.frame = CGRect(
        x: rtl ? width - left - buttonSize.width : left, y: floor((top - buttonSize.height) / 2),
        width: buttonSize.width, height: buttonSize.height)
      let size = askSize(at: width)
      let row: NSView = switchRow ?? ask
      row.frame = CGRect(origin: CGPoint(x: rtl ? width - size.width : 0, y: top + 6), size: size)
      switchRow?.place(rtl: rtl)
    }
  }
#else
  import OmnigentPlatform
  import UIKit

  final class DownloadSettingsControls: NativeLayoutView {
    private let folder = BrowserLabel.browserLabel("")
    private let label = BrowserLabel.browserLabel("Ask where to save each download", lines: 0)
    private let ask = UISwitch()
    private var settings: BrowserDownloadSettings?

    init(inForm: Bool) {
      super.init(frame: .zero)
      folder.font = .preferredFont(forTextStyle: .callout)
      label.font = .preferredFont(forTextStyle: .callout)
      ask.accessibilityLabel = label.text
      ask.accessibilityIdentifier = "browser.downloads.ask"
      ask.addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          settings?.askBeforeDownload = ask.isOn
        }, for: .valueChanged)
      for child in [folder, label, ask] as [UIView] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ settings: BrowserDownloadSettings, in context: NativeViewContext) {
      self.settings = settings
      folder.text = String(
        localized: "Save to \(settings.directory.lastPathComponent)", locale: context.locale)
      ask.isEnabled = context.isEnabled
      ask.isOn = settings.askBeforeDownload
      requestLayout()
    }

    func height(at width: CGFloat) -> CGFloat {
      let textWidth = max(1, width - ask.intrinsicContentSize.width - 8)
      return ceil(folder.intrinsicContentSize.height)
        + max(44, label.contentSizeThatFits(width: textWidth).height) + 6
    }

    override func arrange(in rect: CGRect) {
      folder.frame = CGRect(
        x: 0, y: 0, width: rect.width, height: ceil(folder.intrinsicContentSize.height))
      let top = folder.frame.maxY + 6
      let size = ask.intrinsicContentSize
      let height = max(0, rect.maxY - top)
      ask.frame = CGRect(
        x: isLayoutRightToLeft ? 0 : rect.width - size.width, y: top + (height - size.height) / 2,
        width: size.width, height: size.height)
      label.frame = CGRect(
        x: isLayoutRightToLeft ? size.width + 8 : 0, y: top,
        width: max(1, rect.width - size.width - 8), height: height)
    }
  }
#endif
