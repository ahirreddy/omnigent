internal import AppKit

/// The page owns the available space. A long host error scrolls inside it without resizing the pane.
final class WebViewStatusOverlay: NSView {
  private let webView: WebView
  private let symbol = NSImageView()
  private let spinner = NSProgressIndicator()
  private let title = NSTextField(wrappingLabelWithString: "")
  private let detail = NSTextField(wrappingLabelWithString: "")
  private let scroller = NSScrollView()
  private let retry = NSButton(title: "Reload", target: nil, action: nil)
  override var isFlipped: Bool { true }

  init(webView: WebView) {
    self.webView = webView
    super.init(frame: .zero)
    autoresizingMask = [.width, .height]
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    spinner.style = .spinning
    spinner.controlSize = .regular
    spinner.setAccessibilityLabel("Starting Chromium…")
    symbol.image = NSImage(
      systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 32, weight: .regular))
    symbol.contentTintColor = .secondaryLabelColor
    symbol.setAccessibilityElement(false)
    title.alignment = .center
    detail.textColor = .secondaryLabelColor
    detail.isSelectable = true
    detail.alignment = .center
    scroller.documentView = detail
    scroller.drawsBackground = false
    scroller.hasVerticalScroller = true
    scroller.autohidesScrollers = true
    retry.bezelStyle = .rounded
    retry.bezelColor = .controlAccentColor
    retry.target = self
    retry.action = #selector(reload)
    retry.setAccessibilityIdentifier("weblayer.reload")
    for control in [spinner, symbol, title, scroller, retry] as [NSView] { addSubview(control) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func refresh() {
    let failed: Bool
    if case .unavailable(let error) = webView.status {
      failed = true
      detail.stringValue = error.localizedDescription
      scroller.contentView.scroll(to: .zero)
    } else {
      failed = false
    }
    setAccessibilityIdentifier(failed ? "weblayer.unavailable" : "weblayer.starting")
    title.stringValue = failed ? "This page stopped" : "Starting Chromium…"
    title.font =
      failed ? .preferredFont(forTextStyle: .title2) : .preferredFont(forTextStyle: .body)
    title.textColor = failed ? .labelColor : .secondaryLabelColor
    title.setAccessibilityElement(failed)
    spinner.isHidden = failed
    for control in [symbol, scroller, retry] as [NSView] { control.isHidden = !failed }
    updateSpinner()
    needsLayout = true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateSpinner()
  }

  private func updateSpinner() {
    if hostWindow != nil && !spinner.isHidden {
      spinner.startAnimation(nil)
    } else {
      spinner.stopAnimation(nil)
    }
  }

  @objc private func reload() { webView.reload() }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    dirtyRect.fill()
  }

  override func layout() {
    super.layout()
    let width = max(1, min(460, bounds.width - 24))
    let area = CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
    let labelHeight = ceil(title.cell?.cellSize(forBounds: area).height ?? 0)
    let leading = floor((bounds.width - width) / 2)
    let failed = !retry.isHidden
    let iconSize: CGFloat = failed ? 40 : 24
    let buttonHeight = ceil(retry.intrinsicContentSize.height)
    let chrome = iconSize + 8 + labelHeight + (failed ? 24 + buttonHeight : 0)
    let message = failed ? ceil(detail.cell?.cellSize(forBounds: area).height ?? 0) : 0
    let visible = min(message, max(0, bounds.height - chrome - 16))
    let top = floor((bounds.height - chrome - visible) / 2)
    let icon: NSView = failed ? symbol : spinner
    icon.frame = CGRect(
      x: floor((bounds.width - iconSize) / 2), y: top, width: iconSize, height: iconSize)
    title.frame = CGRect(x: leading, y: icon.frame.maxY + 8, width: width, height: labelHeight)
    guard failed else { return }
    scroller.frame = CGRect(x: leading, y: title.frame.maxY + 8, width: width, height: visible)
    let textWidth = max(1, scroller.contentSize.width)
    let textBounds = CGRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)
    detail.frame = CGRect(
      x: 0, y: 0, width: textWidth,
      height: ceil(detail.cell?.cellSize(forBounds: textBounds).height ?? 0))
    retry.frame = CGRect(
      x: floor((bounds.width - 96) / 2), y: scroller.frame.maxY + 16, width: 96,
      height: buttonHeight)
  }
}
