public import AppKit
import Observation

/// The native confirmation before this Mac hosts agents for another server. It is a sheet on the key
/// window (an app-modal alert when there is none), and Cancel is the default button, because
/// host mode lets the server run agents that execute commands and change files as this user.
public enum HostModeConfirmation {
  /// The alert's text, for tests and screenshots.
  /// - Parameter serverURL: The server.
  /// - Returns: Title and message.
  public static func text(serverURL: URL) -> (title: String, message: String) {
    let server = serverURL.host(percentEncoded: false) ?? serverURL.absoluteString
    return (
      "Allow agents to run on this Mac?",
      """
      Host mode connects this Mac to \(server) so its sessions can \
      run agents here. Agents run commands, read and change files, and use the network with \
      your account's permissions.

      Only host for a server you trust. Stop hosting at any time from the Server menu or the \
      menu bar.
      """
    )
  }

  /// Asks the user.
  /// - Parameter serverURL: The server to host for.
  /// - Returns: Whether the user chose Start Hosting.
  public static func confirm(serverURL: URL) async -> Bool {
    let alert = NSAlert()
    alert.alertStyle = .warning
    let text = text(serverURL: serverURL)
    alert.messageText = text.title
    alert.informativeText = text.message
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Start Hosting")
    return await DesktopAlert.present(alert) == .alertSecondButtonReturn
  }
}

/// Offers to open a window on a local server the user just started.
public enum LocalServerReadyAlert {
  /// Asks the user.
  /// - Parameter endpoint: The ready server.
  /// - Returns: Whether the user chose Open Window.
  public static func confirm(_ endpoint: LocalServerEndpoint) async -> Bool {
    let alert = NSAlert()
    alert.messageText = "The local server is ready"
    alert.informativeText =
      "Omnigent is running on this Mac at \(endpoint.url.absoluteString). Open a window on it?"
    alert.addButton(withTitle: "Open Window")
    alert.addButton(withTitle: "Not Now")
    return await DesktopAlert.present(alert) == .alertFirstButtonReturn
  }
}

/// Presents alerts as a sheet on the main window, or app-modally when none is open (for example
/// when the request came from the menu bar extra, whose panel cannot hold a sheet).
/// Runs a modal loop for a task. A loop run from inside the task's own job holds the main queue,
/// so every other main-actor task (server streams, the transcript) waits for its answer. Started
/// from the run loop instead, those tasks carry on underneath it.
public enum ModalLoop {
  /// - Parameter body: Runs the modal loop.
  /// - Returns: What `body` returns.
  public static func run<Result: Sendable>(
    _ body: @escaping @MainActor @Sendable () -> Result
  ) async -> Result {
    await withCheckedContinuation { continuation in
      RunLoop.main.perform(inModes: [.common]) {
        MainActor.assumeIsolated { continuation.resume(returning: body()) }
      }
    }
  }
}

enum DesktopAlert {
  static func present(_ alert: NSAlert) async -> NSApplication.ModalResponse {
    await present(alert, on: NSApplication.shared.mainWindow)
  }

  static func present(
    _ alert: NSAlert, on mainWindow: NSWindow?
  ) async -> NSApplication.ModalResponse {
    NSApplication.shared.activate()
    guard let window = mainWindow, window.isVisible, window.attachedSheet == nil
    else {
      return await ModalLoop.run { alert.runModal() }
    }
    return await withCheckedContinuation { continuation in
      alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
    }
  }
}

/// The menu bar and Local Server pane use the same process colors.
enum LocalServiceTone {
  case off, busy, good, bad

  var color: NSColor {
    switch self {
    case .off: .secondaryLabelColor.withAlphaComponent(0.5)
    case .busy: .systemOrange
    case .good: .systemGreen
    case .bad: .systemRed
    }
  }
}

extension LocalServerStatus {
  var tone: LocalServiceTone {
    switch self {
    case .unavailable, .stopped: .off
    case .checking, .starting, .stopping: .busy
    case .running: .good
    case .crashed, .failed: .bad
    }
  }
}

extension LocalHostStatus {
  var tone: LocalServiceTone {
    switch self {
    case .unavailable, .stopped: .off
    case .awaitingConfirmation, .connecting, .stopping: .busy
    case .connected: .good
    case .crashed, .failed: .bad
    }
  }
}

/// Actions shared by the Server menu, Settings and the menu bar extra.
@MainActor
enum LocalServerActions {
  static func startServer(_ manager: LocalServerManager) {
    Task { await manager.startServer(trigger: .user) }
  }

  static func stopServer(_ manager: LocalServerManager) {
    Task { await manager.stopServer() }
  }

  /// Hosts for the local server when it runs, else for `fallback` (the key window's server).
  static func startHost(_ manager: LocalServerManager, fallback: URL?) {
    let target = manager.server.endpoint?.url ?? fallback
    Task { await manager.startHost(serverURL: target) }
  }

  static func stopHost(_ manager: LocalServerManager) {
    Task { await manager.stopHost() }
  }

  /// Opens the CLI's log folder in Finder, creating nothing.
  static func revealLogFolder(_ manager: LocalServerManager) -> String? {
    let folder = manager.serverLogDirectory
    guard FileManager.default.fileExists(atPath: folder.path) else {
      return "\(folder.path) does not exist yet. The server creates it when it first starts."
    }
    NSWorkspace.shared.activateFileViewerSelecting([folder])
    return nil
  }
}

extension DesktopController {
  /// Shows the logs when AppKit already owns the workspace window opener.
  public func showServerLogs() {
    serverLogs.present()
  }

  func showServerLogs(openServerWindow: @escaping (ServerWindowID) -> Void) {
    router.attachWindowOpener(openServerWindow)
    showServerLogs()
  }
}

/// Retains the selectable document as the process appends output or trims its oldest lines.
final class MacLogOutput: NSScrollView {
  let textView: NSTextView
  private let storage = NSTextStorage()
  private let layoutEngine = NSLayoutManager()
  private let font = NSFont.monospacedSystemFont(
    ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
  private weak var log: LocalProcessLog?
  private var firstID: Int?
  private var lineLengths: [Int] = []
  private var headerLength = 0
  private var pendingFollow = false

  override init(frame: NSRect) {
    let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    storage.addLayoutManager(layoutEngine)
    layoutEngine.addTextContainer(container)
    layoutEngine.allowsNonContiguousLayout = true
    container.widthTracksTextView = true
    container.lineFragmentPadding = 0
    textView = NSTextView(frame: .zero, textContainer: container)
    super.init(frame: frame)
    hasVerticalScroller = true
    autohidesScrollers = true
    textView.isEditable = false
    textView.isSelectable = true
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    textView.textContainerInset = NSSize(width: 10, height: 10)
    textView.setAccessibilityLabel(String(localized: "Process output"))
    documentView = textView
  }

  required init?(coder: NSCoder) { nil }

  func update(_ source: LocalProcessLog, follow: Bool) {
    let lines = source.lines
    let newFirst = lines.first?.id
    let removed = min(lineLengths.count, max(0, (newFirst ?? 0) - (firstID ?? 0)))
    let resets = log !== source || lines.isEmpty || removed >= lineLengths.count
    let retained = resets ? 0 : lineLengths.count - removed
    guard log !== source || firstID != newFirst || lines.count != lineLengths.count else { return }

    let selections = textView.selectedRanges.map(\.rangeValue)
    let position = contentView.bounds.origin
    let anchor = !resets && !follow && removed > 0 ? readingAnchor() : nil
    let replacesPrefix = resets || removed > 0
    let oldPrefix =
      resets ? storage.length : headerLength + lineLengths.prefix(removed).reduce(0, +)
    storage.beginEditing()
    if replacesPrefix {
      let header =
        source.droppedLineCount > 0
        ? String(localized: "\(source.droppedLineCount) earlier lines not kept") + "\n" : ""
      let prefix = attributed(header, color: .tertiaryLabelColor)
      storage.replaceCharacters(in: NSRange(location: 0, length: oldPrefix), with: prefix)
      headerLength = prefix.length
      if resets {
        lineLengths.removeAll(keepingCapacity: true)
      } else {
        lineLengths.removeFirst(removed)
      }
    }
    append(lines[retained...])
    storage.endEditing()
    firstID = newFirst
    log = source

    func translate(_ offset: Int) -> Int {
      if resets { return 0 }
      return replacesPrefix ? headerLength + max(0, offset - oldPrefix) : offset
    }
    let adjusted = selections.map { selection in
      let start = translate(selection.location)
      return NSValue(
        range: NSRange(location: start, length: translate(NSMaxRange(selection)) - start))
    }
    if !adjusted.isEmpty, textView.selectedRanges != adjusted { textView.selectedRanges = adjusted }
    setFollowing(follow)
    if !follow, let anchor {
      let top = lineTop(at: translate(anchor.offset))
      contentView.scroll(to: NSPoint(x: position.x, y: top + anchor.inset))
      reflectScrolledClipView(contentView)
    } else if !follow {
      contentView.scroll(to: resets ? .zero : position)
      reflectScrolledClipView(contentView)
    }
  }

  private func append(_ lines: ArraySlice<LocalProcessLog.Line>) {
    var run = ""
    var isEvent = lines.first?.source == .app
    for line in lines {
      let event = line.source == .app
      if event != isEvent {
        storage.append(attributed(run, color: isEvent ? .controlAccentColor : .labelColor))
        run.removeAll(keepingCapacity: true)
        isEvent = event
      }
      let value = line.text.isEmpty ? " " : line.text
      if !lineLengths.isEmpty { run.append("\n") }
      run.append(value)
      // Includes the separator following the line when a future trim removes it.
      lineLengths.append(value.utf16.count + 1)
    }
    if !run.isEmpty {
      storage.append(attributed(run, color: isEvent ? .controlAccentColor : .labelColor))
    }
  }

  func setFollowing(_ follow: Bool) {
    pendingFollow = follow && contentView.bounds.isEmpty
    if follow && !pendingFollow { scrollToEnd() }
  }

  override func layout() {
    super.layout()
    if pendingFollow, !contentView.bounds.isEmpty {
      pendingFollow = false
      scrollToEnd()
    }
  }

  private func scrollToEnd() {
    textView.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
  }

  private func attributed(_ string: String, color: NSColor) -> NSAttributedString {
    NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
  }

  private func readingAnchor() -> (offset: Int, inset: CGFloat)? {
    guard !documentVisibleRect.isEmpty else { return nil }
    let top = documentVisibleRect.minY
    let point = NSPoint(x: textView.textContainerOrigin.x, y: top + 1)
    let offset = textView.characterIndexForInsertion(at: point)
    return (offset, top - lineTop(at: offset))
  }

  private func lineTop(at offset: Int) -> CGFloat {
    guard storage.length > 0 else { return 0 }
    let glyph = layoutEngine.glyphIndexForCharacter(at: min(offset, storage.length - 1))
    return unsafe layoutEngine.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
      + textView.textContainerOrigin.y
  }
}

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

/// The singleton logs window, loaded only when requested.
public final class LocalServerLogsWindow: NSWindowController, NSWindowDelegate {
  /// The window identifier and key for saving its frame.
  public static let id = "omnigent.local-server.logs"
  private let manager: LocalServerManager

  /// Creates a logs controller for the local server and optionally connects window routing.
  public init(
    manager: LocalServerManager, router: DesktopRouter? = nil,
    openServerWindow: ((ServerWindowID) -> Void)? = nil
  ) {
    self.manager = manager
    if let openServerWindow { router?.attachWindowOpener(openServerWindow) }
    super.init(window: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  public override func loadWindow() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 520),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.tabbingMode = .disallowed
    window.identifier = NSUserInterfaceItemIdentifier(Self.id)
    window.title = String(localized: "Server Logs")
    window.contentView = LocalServerLogsView(manager: manager)
    window.contentMinSize = NSSize(width: 520, height: 280)
    window.center()
    if window.setFrameAutosaveName(Self.id) {
      _ = window.setFrameUsingName(Self.id)
    }
    self.window = window
    window.delegate = self
  }

  /// Opens the logs window or brings it and its sheets forward.
  public func present() {
    if window == nil { loadWindow() }
    window?.presentWithSheets()
  }

  /// Releases the closed logs window so the next presentation loads fresh content.
  public func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === window { window = nil }
  }
}
