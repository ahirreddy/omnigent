public import AppKit
import Observation

/// The server and host logs, including selection, copy, clear and follow controls.
public final class LocalServerLogsView: NSView {
  @Observable fileprivate final class Selection {
    var showsHost = false
  }

  private let manager: LocalServerManager
  private let selection = Selection()
  private let output = MacLogOutput(frame: .zero)
  private let picker = NSSegmentedControl(
    labels: [String(localized: "Server"), String(localized: "Host")], trackingMode: .selectOne,
    target: nil, action: nil)
  private let follow = NSButton(
    checkboxWithTitle: String(localized: "Follow"), target: nil, action: nil)
  private let copyButton = NSButton(title: String(localized: "Copy"), target: nil, action: nil)
  private let clearButton = NSButton(title: String(localized: "Clear"), target: nil, action: nil)
  private let summary = NSTextField(labelWithString: "")
  private let dot = NSImageView()
  private let descriptionLabel = NSTextField(wrappingLabelWithString: "")
  private var placeholder: NSStackView?
  private var folderMessage: String?

  /// Shows server and host logs or explains why local logs are unavailable.
  public init(manager: LocalServerManager) {
    self.manager = manager
    super.init(frame: .zero)
    if case .unavailable(let reason) = manager.capability {
      showPlaceholder(
        "No Local Server", symbol: "lock.shield", detail: reason.explanation, within: self)
    } else {
      installControls()
      observe()
    }
  }

  required init?(coder: NSCoder) { nil }

  private var log: LocalProcessLog { selection.showsHost ? manager.hostLog : manager.serverLog }

  private func installControls() {
    picker.selectedSegment = 0
    picker.target = self
    picker.action = #selector(changeProcess)
    picker.controlSize = .small
    picker.setAccessibilityLabel(String(localized: "Process"))
    follow.state = .on
    follow.target = self
    follow.action = #selector(changeFollow)
    let folder = NSButton(
      title: String(localized: "Open Log Folder"), target: self, action: #selector(openFolder))
    copyButton.target = self
    copyButton.action = #selector(copyOutput)
    clearButton.target = self
    clearButton.action = #selector(clearOutput)
    for button in [follow, copyButton, clearButton, folder] { button.controlSize = .small }
    summary.font = .preferredFont(forTextStyle: .callout)
    summary.textColor = .secondaryLabelColor
    summary.lineBreakMode = .byTruncatingTail
    summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
    dot.imageScaling = .scaleProportionallyUpOrDown
    dot.setAccessibilityElement(false)
    let header = bar(leading: [picker], trailing: [follow])
    let footer = bar(leading: [dot, summary], trailing: [copyButton, clearButton, folder])
    let topDivider = NSBox()
    let bottomDivider = NSBox()
    for divider in [topDivider, bottomDivider] { divider.boxType = .separator }
    let column = NSStackView(views: [header, topDivider, output, bottomDivider, footer])
    column.orientation = .vertical
    column.alignment = .centerX
    column.spacing = 0
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    for view in column.arrangedSubviews {
      view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    }
    NSLayoutConstraint.activate([
      column.leadingAnchor.constraint(equalTo: leadingAnchor),
      column.trailingAnchor.constraint(equalTo: trailingAnchor),
      column.topAnchor.constraint(equalTo: topAnchor),
      column.bottomAnchor.constraint(equalTo: bottomAnchor),
      dot.widthAnchor.constraint(equalToConstant: 8),
      dot.heightAnchor.constraint(equalToConstant: 8),
    ])
  }

  private func bar(leading: [NSView], trailing: [NSView]) -> NSStackView {
    let stack = NSStackView()
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 12
    stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
    stack.setViews(leading, in: .leading)
    stack.setViews(trailing, in: .trailing)
    stack.setHuggingPriority(.required, for: .vertical)
    return stack
  }

  private func observe() {
    withObservationTracking {
      output.update(log, follow: follow.state == .on)
      let empty = log.lines.isEmpty
      if copyButton.isEnabled == empty { copyButton.isEnabled = !empty }
      if clearButton.isEnabled == empty { clearButton.isEnabled = !empty }
      if empty {
        let process = selection.showsHost ? "host" : "server"
        showPlaceholder(
          "No Output Yet", symbol: "text.alignleft",
          detail: String(localized: "Output appears here once the \(process) starts."),
          within: output)
      } else {
        placeholder?.removeFromSuperview()
        placeholder = nil
      }
      updateStatus()
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
  }

  private func updateStatus() {
    let text =
      folderMessage ?? (selection.showsHost ? manager.host.summary : manager.server.summary)
    if summary.stringValue != text { summary.stringValue = text }
    let color = (selection.showsHost ? manager.host.tone : manager.server.tone).color
    if dot.contentTintColor != color { dot.contentTintColor = color }
  }

  private func showPlaceholder(
    _ title: LocalizedStringResource, symbol: String, detail: String, within view: NSView
  ) {
    if descriptionLabel.stringValue != detail { descriptionLabel.stringValue = detail }
    guard placeholder == nil else { return }
    let icon = NSImageView(
      image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
    icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 36, weight: .regular)
    icon.contentTintColor = .tertiaryLabelColor
    icon.setAccessibilityElement(false)
    let heading = NSTextField(labelWithString: String(localized: title))
    heading.font = .preferredFont(forTextStyle: .title2)
    descriptionLabel.alignment = .center
    descriptionLabel.textColor = .secondaryLabelColor
    let stack = NSStackView(views: [icon, heading, descriptionLabel])
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.translatesAutoresizingMaskIntoConstraints = false
    // The placeholder is a sibling so it stays centered above the scrolling document.
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      stack.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24),
    ])
    placeholder = stack
  }

  @objc private func changeProcess() { selection.showsHost = picker.selectedSegment == 1 }
  @objc private func changeFollow() { output.setFollowing(follow.state == .on) }
  @objc private func copyOutput() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(log.text, forType: .string)
  }
  @objc private func clearOutput() { log.clear() }
  @objc private func openFolder() {
    folderMessage = LocalServerActions.revealLogFolder(manager)
    updateStatus()
  }
}
