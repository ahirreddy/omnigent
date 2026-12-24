public import AppKit
import Observation
public import OmnigentPlatform

/// Native confirmation alert before this Mac hosts agents for another server.
public enum HostModeConfirmation {
  /// Confirmation title and message text for display and tests.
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

  /// Presents the confirmation alert and returns `true` when the user accepts.
  public static func confirm(serverURL: URL) async -> Bool {
    let text = text(serverURL: serverURL)
    return await DesktopAlert.present(
      title: text.title, message: text.message, style: .warning,
      buttons: ["Cancel", "Start Hosting"]) == .alertSecondButtonReturn
  }
}

/// Alert offering to open a window on a local server the user just started.
public enum LocalServerReadyAlert {
  /// Presents the ready prompt and returns `true` when the user chooses Open Window.
  public static func confirm(_ endpoint: LocalServerEndpoint) async -> Bool {
    await DesktopAlert.present(
      title: "The local server is ready",
      message:
        "Omnigent is running on this Mac at \(endpoint.url.absoluteString). Open a window on it?",
      buttons: ["Open Window", "Not Now"]) == .alertFirstButtonReturn
  }
}

/// Runs a modal loop from the main run loop so other main-actor tasks continue underneath it.
public enum ModalLoop {
  /// Schedules `body` on the main run loop and awaits its result.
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
  static func present(
    title: String, message: String, style: NSAlert.Style = .informational, buttons: [String]
  ) async -> NSApplication.ModalResponse {
    let alert = NSAlert()
    alert.alertStyle = style
    alert.messageText = title
    alert.informativeText = message
    for title in buttons { alert.addButton(withTitle: title) }
    return await present(alert)
  }

  static func present(_ alert: NSAlert) async -> NSApplication.ModalResponse {
    await present(alert, on: NSApplication.shared.mainWindow)
  }

  static func present(
    _ alert: NSAlert, on mainWindow: NSWindow?
  ) async -> NSApplication.ModalResponse {
    NSApplication.shared.activate()
    guard let window = mainWindow, window.isVisible, window.attachedSheet == nil else {
      return await ModalLoop.run { alert.runModal() }
    }
    return await withCheckedContinuation { continuation in
      alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
    }
  }
}

/// Shared process status colors for the menu bar and Local Server settings.
enum LocalServiceTone {
  case off, busy, good, bad

  var color: NSColor {
    switch self {
    case .off: .secondaryLabel.withAlphaComponent(0.5)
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

/// Actions shared by the Server menu, Settings, and the menu bar extra.
@MainActor
enum LocalServerActions {
  static func startServer(_ manager: LocalServerManager) {
    Task { await manager.startServer(trigger: .user) }
  }

  static func stopServer(_ manager: LocalServerManager) {
    Task { await manager.stopServer() }
  }

  /// Hosts for the local server when running, else for `fallback`.
  static func startHost(_ manager: LocalServerManager, fallback: URL?) {
    let target = manager.server.endpoint?.url ?? fallback
    Task { await manager.startHost(serverURL: target) }
  }

  static func stopHost(_ manager: LocalServerManager) {
    Task { await manager.stopHost() }
  }

  /// Opens the CLI's log folder in Finder without creating it.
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
  /// Shows the server logs window.
  public func showServerLogs() { serverLogs.present() }

  func showServerLogs(openServerWindow: @escaping (ServerWindowID) -> Void) {
    router.attachWindowOpener(openServerWindow)
    showServerLogs()
  }
}

/// Retains selectable process output as lines append or oldest lines trim.
final class MacLogOutput: NSScrollView {
  let textView: NSTextView
  private let storage = NSTextStorage()
  private let layoutEngine = NSLayoutManager()
  private let font = NativeFont.monospaced(
    size: NativeFont.preferredFont(forTextStyle: .callout).pointSize)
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
    textView.configureAccessibility(label: String(localized: "Process output"))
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
      let prefix = attributed(header, color: .tertiaryLabel)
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
        storage.append(attributed(run, color: isEvent ? .controlAccent : .primaryLabel))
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
      storage.append(attributed(run, color: isEvent ? .controlAccent : .primaryLabel))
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

/// Server and host logs view with copy, clear, follow, and log-folder controls.
public final class LocalServerLogsView: NativeLayoutView {
  @Observable fileprivate final class Selection {
    var showsHost = false
  }

  private let manager: LocalServerManager
  private let selection = Selection()
  private let observation = NativeObservation()
  private let column = NativeStack(.vertical)
  private let output = MacLogOutput(frame: .zero)
  private let picker = NativeSegments(label: String(localized: "Process"))
  private let follow = NSButton(
    checkboxWithTitle: String(localized: "Follow"), target: nil, action: nil)
  private let copyButton = NativeButton(String(localized: "Copy"))
  private let clearButton = NativeButton(String(localized: "Clear"))
  private let summary = NativeLabel(
    "", font: .preferredFont(forTextStyle: .callout), secondary: true, lines: 1)
  private let dot = NativeIcon(symbol: "circle.fill")
  private let descriptionLabel = NativeLabel("", secondary: true)
  private var placeholder: NativeStack?
  private var placeholderHost: NativeView?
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
      observation.observe { [weak self] in self?.refresh() }
    }
  }

  private var log: LocalProcessLog { selection.showsHost ? manager.hostLog : manager.serverLog }

  private func installControls() {
    picker.show([String(localized: "Server"), String(localized: "Host")], selected: 0)
    picker.controlSize = .small
    picker.onSelect = { [weak self] index in self?.selection.showsHost = index == 1 }
    follow.state = .on
    follow.target = self
    follow.action = #selector(changeFollow)
    let folder = NativeButton(String(localized: "Open Log Folder")) { [weak self] in
      guard let self else { return }
      self.folderMessage = LocalServerActions.revealLogFolder(self.manager)
      self.updateStatus()
    }
    copyButton.onPress = { [weak self] in
      guard let self else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(self.log.text, forType: .string)
    }
    clearButton.onPress = { [weak self] in self?.log.clear() }
    for button in [follow, copyButton, clearButton, folder] { button.controlSize = .small }

    let header = NativeStack(
      .horizontal, spacing: 12, insets: .init(horizontal: 12, vertical: 8), alignment: .center)
    header.append(picker)
    header.appendSpace()
    header.append(follow)

    let footer = NativeStack(
      .horizontal, spacing: 8, insets: .init(horizontal: 12, vertical: 8), alignment: .center)
    footer.append(dot, fixed: 8)
    footer.append(summary, share: 1)
    footer.append(copyButton)
    footer.append(clearButton)
    footer.append(folder)

    column.append(header)
    column.append(NativeRule())
    column.append(output, share: 1)
    column.append(NativeRule())
    column.append(footer)
    addSubview(column)
  }

  private func refresh() {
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
      placeholderHost = nil
    }
    updateStatus()
  }

  private func updateStatus() {
    let text =
      folderMessage ?? (selection.showsHost ? manager.host.summary : manager.server.summary)
    summary.value = text
    let color = (selection.showsHost ? manager.host.tone : manager.server.tone).color
    if dot.contentTintColor != color { dot.contentTintColor = color }
  }

  private func showPlaceholder(
    _ title: LocalizedStringResource, symbol: String, detail: String, within view: NativeView
  ) {
    descriptionLabel.value = detail
    placeholderHost = view
    guard placeholder == nil else {
      requestLayout()
      return
    }
    let icon = NativeIcon(symbol: symbol, pointSize: 36, tintColor: .tertiaryLabel)
    let heading = NativeLabel(
      String(localized: title), font: .preferredFont(forTextStyle: .title2), lines: 1)
    descriptionLabel.align(.center)
    let stack = NativeStack(.vertical, spacing: 6, alignment: .center)
    stack.append(icon)
    stack.append(heading)
    stack.append(descriptionLabel)
    addSubview(stack)
    placeholder = stack
    requestLayout()
  }

  public override func arrange(in rect: CGRect) {
    if !column.isHidden, unsafe column.superview === self { column.place(in: rect) }
    guard let placeholder, let host = placeholderHost else { return }
    let area = host === self ? rect : convert(host.bounds, from: host)
    let maxWidth = max(1, area.width - 24)
    let size = placeholder.contentSizeThatFits(width: maxWidth)
    placeholder.place(
      x: area.minX + floor((area.width - size.width) / 2),
      y: area.minY + floor((area.height - size.height) / 2),
      width: size.width, height: size.height)
  }

  @objc private func changeFollow() { output.setFollowing(follow.state == .on) }
}

/// Singleton logs window loaded lazily on first presentation.
public final class LocalServerLogsWindow: NSWindowController, NSWindowDelegate {
  /// Window identifier and autosave frame key.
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
