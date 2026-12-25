public import AppKit
import Observation
public import OmnigentPlatform

/// Native confirmation alert before this Mac hosts agents for another server.
public enum HostModeConfirmation {
  /// Confirmation title and message text for display and tests.
  public static func text(serverURL: URL) -> (title: String, message: String) {
    (
      "Allow agents to run on this Mac?",
      "Host mode connects this Mac to \(serverURL.displayHost) so its sessions can run agents "
        + "here. Agents run commands, read and change files, and use the network with your "
        + "account's permissions.\n\nOnly host for a server you trust. Stop hosting at any time "
        + "from the Server menu or the menu bar."
    )
  }
  /// Presents the confirmation alert and returns `true` when the user accepts.
  public static func confirm(serverURL: URL) async -> Bool {
    let copy = text(serverURL: serverURL)
    return await DesktopAlert.present(
      title: copy.title, message: copy.message, style: .warning,
      buttons: ["Cancel", "Start Hosting"]
    ) == .alertSecondButtonReturn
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
    await withCheckedContinuation { cont in
      RunLoop.main.perform(inModes: [.common]) {
        MainActor.assumeIsolated { cont.resume(returning: body()) }
      }
    }
  }
}
enum DesktopAlert {
  static func make(
    title: String, message: String, style: NSAlert.Style = .informational, buttons: [String]
  ) -> NSAlert {
    let alert = NSAlert()
    (alert.alertStyle, alert.messageText, alert.informativeText) = (style, title, message)
    for title in buttons { alert.addButton(withTitle: title) }
    return alert
  }
  static func present(
    title: String, message: String, style: NSAlert.Style = .informational, buttons: [String],
    on mainWindow: NSWindow? = NSApplication.shared.mainWindow
  ) async -> NSApplication.ModalResponse {
    let alert = make(title: title, message: message, style: style, buttons: buttons)
    NSApplication.shared.activate()
    guard let win = mainWindow, win.isVisible, win.attachedSheet == nil else {
      return await ModalLoop.run { alert.runModal() }
    }
    return await withCheckedContinuation { cont in
      alert.beginSheetModal(for: win) { cont.resume(returning: $0) }
    }
  }
}
extension LocalServerStatus {
  var toneColor: NSColor {
    switch self {
    case .unavailable, .stopped: .secondaryLabel.withAlphaComponent(0.5)
    case .checking, .starting, .stopping: .systemOrange
    case .running: .systemGreen
    case .crashed, .failed: .systemRed
    }
  }
}
extension LocalHostStatus {
  var toneColor: NSColor {
    switch self {
    case .unavailable, .stopped: .secondaryLabel.withAlphaComponent(0.5)
    case .awaitingConfirmation, .connecting, .stopping: .systemOrange
    case .connected: .systemGreen
    case .crashed, .failed: .systemRed
    }
  }
}
@MainActor enum LocalServerActions {
  static func startServer(_ mgr: LocalServerManager) {
    Task { await mgr.startServer(trigger: .user) }
  }
  static func stopServer(_ mgr: LocalServerManager) { Task { await mgr.stopServer() } }
  static func startHost(_ mgr: LocalServerManager, fallback: URL?) {
    Task { await mgr.startHost(serverURL: mgr.server.endpoint?.url ?? fallback) }
  }
  static func stopHost(_ mgr: LocalServerManager) { Task { await mgr.stopHost() } }
  static func revealLogFolder(_ mgr: LocalServerManager) -> String? {
    let folder = mgr.serverLogDirectory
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
    let box = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    storage.addLayoutManager(layoutEngine)
    layoutEngine.addTextContainer(box)
    (layoutEngine.allowsNonContiguousLayout, box.widthTracksTextView, box.lineFragmentPadding) =
      (true, true, 0)
    textView = NSTextView(frame: .zero, textContainer: box)
    super.init(frame: frame)
    (hasVerticalScroller, autohidesScrollers, documentView) = (true, true, textView)
    (textView.isEditable, textView.isSelectable, textView.isVerticallyResizable) = (
      false, true, true
    )
    (textView.isHorizontallyResizable, textView.autoresizingMask) = (false, [.width])
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    textView.textContainerInset = NSSize(width: 10, height: 10)
    textView.configureAccessibility(label: loc("Process output"))
  }
  required init?(coder: NSCoder) { nil }
  func update(_ source: LocalProcessLog, follow: Bool) {
    let (lines, newFirst) = (source.lines, source.lines.first?.id)
    let removed = min(lineLengths.count, max(0, (newFirst ?? 0) - (firstID ?? 0)))
    let resets = log !== source || lines.isEmpty || removed >= lineLengths.count
    let retained = resets ? 0 : lineLengths.count - removed
    guard log !== source || firstID != newFirst || lines.count != lineLengths.count else { return }
    let (selections, pos) = (textView.selectedRanges.map(\.rangeValue), contentView.bounds.origin)
    let anchor = !resets && !follow && removed > 0 ? readingAnchor() : nil
    let replacesPrefix = resets || removed > 0
    let oldPrefix =
      resets ? storage.length : headerLength + lineLengths.prefix(removed).reduce(0, +)
    storage.beginEditing()
    if replacesPrefix {
      let header =
        source.droppedLineCount > 0
        ? loc("\(source.droppedLineCount) earlier lines not kept") + "\n"
        : ""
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
    (firstID, log) = (newFirst, source)
    let translate: (Int) -> Int = {
      resets ? 0 : (replacesPrefix ? self.headerLength + max(0, $0 - oldPrefix) : $0)
    }
    let adjusted = selections.map { sel in
      let start = translate(sel.location)
      return NSValue(range: NSRange(location: start, length: translate(NSMaxRange(sel)) - start))
    }
    if !adjusted.isEmpty, textView.selectedRanges != adjusted { textView.selectedRanges = adjusted }
    setFollowing(follow)
    guard !follow else { return }
    let dest =
      anchor.map { NSPoint(x: pos.x, y: lineTop(at: translate($0.offset)) + $0.inset) }
      ?? (resets ? .zero : pos)
    contentView.scroll(to: dest)
    reflectScrolledClipView(contentView)
  }
  private func append(_ lines: ArraySlice<LocalProcessLog.Line>) {
    var (run, isEvent) = ("", lines.first?.source == .app)
    for line in lines {
      let event = line.source == .app
      if event != isEvent {
        storage.append(attributed(run, color: isEvent ? .controlAccent : .primaryLabel))
        (run, isEvent) = ("", event)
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
    let offset = textView.characterIndexForInsertion(
      at: NSPoint(x: textView.textContainerOrigin.x, y: top + 1))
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
  @Observable fileprivate final class Selection { var showsHost = false }
  private let manager: LocalServerManager
  private let selection = Selection()
  private let observation = NativeObservation()
  private let column = NativeStack(.vertical)
  private let output = MacLogOutput(frame: .zero)
  private let picker = NativeSegments(label: loc("Process"))
  private let follow = NSButton(checkboxWithTitle: loc("Follow"), target: nil, action: nil)
  private let copyButton = NativeButton(loc("Copy"))
  private let clearButton = NativeButton(loc("Clear"))
  private let summary = NativeLabel.styled("", .callout, secondary: true, lines: 1)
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
    picker.show([loc("Server"), loc("Host")], selected: 0)
    (picker.controlSize, picker.onSelect) = (
      .small, { [weak self] in self?.selection.showsHost = $0 == 1 }
    )
    (follow.state, follow.target, follow.action) = (.on, self, #selector(changeFollow))
    let folder = NativeButton(loc("Open Log Folder")) { [weak self] in
      guard let self else { return }
      folderMessage = LocalServerActions.revealLogFolder(manager)
      updateStatus()
    }
    copyButton.onPress = { [weak self] in if let self { Pasteboard.copy(log.text) } }
    clearButton.onPress = { [weak self] in self?.log.clear() }
    for btn in [follow, copyButton, clearButton, folder] { btn.controlSize = .small }
    let header = NativeStack(
      .horizontal, spacing: 12, insets: .init(horizontal: 12, vertical: 8), alignment: .center,
      views: [picker])
    header.appendSpace()
    header.append(follow)
    let footer = NativeStack(
      .horizontal, spacing: 8, insets: .init(horizontal: 12, vertical: 8), alignment: .center)
    footer.append(dot, fixed: 8)
    footer.append(summary, share: 1)
    for btn in [copyButton, clearButton, folder] { footer.append(btn) }
    for item in [header, NativeRule()] as [NativeView] { column.append(item) }
    column.append(output, share: 1)
    for item in [NativeRule(), footer] as [NativeView] { column.append(item) }
    addSubview(column)
  }
  private func refresh() {
    output.update(log, follow: follow.state == .on)
    let empty = log.lines.isEmpty
    if copyButton.isEnabled == empty { copyButton.isEnabled = !empty }
    if clearButton.isEnabled == empty { clearButton.isEnabled = !empty }
    if empty {
      let proc = selection.showsHost ? "host" : "server"
      showPlaceholder(
        "No Output Yet", symbol: "text.alignleft",
        detail: loc("Output appears here once the \(proc) starts."), within: output)
    } else {
      placeholder?.removeFromSuperview()
      (placeholder, placeholderHost) = (nil, nil)
    }
    updateStatus()
  }
  private func updateStatus() {
    summary.value =
      folderMessage ?? (selection.showsHost ? manager.host.summary : manager.server.summary)
    let color = selection.showsHost ? manager.host.toneColor : manager.server.toneColor
    if dot.contentTintColor != color { dot.contentTintColor = color }
  }
  private func showPlaceholder(
    _ title: LocalizedStringResource, symbol: String, detail: String, within view: NativeView
  ) {
    (descriptionLabel.value, placeholderHost) = (detail, view)
    guard placeholder == nil else {
      requestLayout()
      return
    }
    descriptionLabel.align(.center)
    let stack = NativeStack(
      .vertical, spacing: 6, alignment: .center,
      views: [
        NativeIcon(symbol: symbol, pointSize: 36, tintColor: .tertiaryLabel),
        NativeLabel.styled(String(localized: title), .title2, lines: 1), descriptionLabel,
      ])
    addSubview(stack)
    placeholder = stack
    requestLayout()
  }
  public override func arrange(in rect: CGRect) {
    if !column.isHidden, column.parentView === self { column.place(in: rect) }
    guard let placeholder, let host = placeholderHost else { return }
    let area = host === self ? rect : convert(host.bounds, from: host)
    let size = placeholder.contentSizeThatFits(width: max(1, area.width - 24))
    placeholder.place(
      x: area.minX + floor((area.width - size.width) / 2),
      y: area.minY + floor((area.height - size.height) / 2), width: size.width, height: size.height)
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
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  public override func loadWindow() {
    let win = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 520),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    (win.isReleasedWhenClosed, win.isRestorable, win.tabbingMode) = (false, false, .disallowed)
    (win.identifier, win.title) = (NSUserInterfaceItemIdentifier(Self.id), loc("Server Logs"))
    (win.contentView, win.contentMinSize) =
      (LocalServerLogsView(manager: manager), NSSize(width: 520, height: 280))
    win.center()
    if win.setFrameAutosaveName(Self.id) { _ = win.setFrameUsingName(Self.id) }
    (self.window, win.delegate) = (win, self)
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
