// Owns one libghostty surface driven by a remote `TerminalConnection`.
//
// Surface creation, sizing and the clipboard/action plumbing follow Ghostty's macOS app
// (`macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift` and `SurfaceView_UIKit.swift`),
// MIT License, Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors. The manual I/O mode
// (`GHOSTTY_SURFACE_IO_MANUAL_MIRROR`, `io_write_cb`, `ghostty_surface_process_output`) is from the
// manaflow-ai/ghostty fork (MIT). See THIRD_PARTY_NOTICES.md.

import CoreGraphics
public import Foundation
public import Observation
import OmnigentGhosttyKit
import OmnigentPlatform

#if os(macOS)
  import AppKit
  import OSLog
  import Synchronization
  typealias TerminalSurfaceView = TerminalSurfaceNSView
#else
  import UIKit
  typealias TerminalSurfaceView = TerminalSurfaceUIView
#endif

private nonisolated final class SurfaceInputSink: Sendable {
  let continuation: AsyncStream<[UInt8]>.Continuation

  init(continuation: AsyncStream<[UInt8]>.Continuation) {
    self.continuation = continuation
  }
}

private nonisolated func ghosttyIOWrite(
  _ userdata: UnsafeMutableRawPointer?, _ data: UnsafePointer<CChar>?, _ length: UInt
) {
  guard let userdata = unsafe userdata, let data = unsafe data, length > 0 else { return }
  let sink = unsafe Unmanaged<SurfaceInputSink>.fromOpaque(userdata).takeUnretainedValue()
  let buffer = unsafe UnsafeRawBufferPointer(start: data, count: Int(length))
  sink.continuation.yield(unsafe Array(buffer))
}

#if os(macOS)
  private nonisolated let frameUpdateCounts = Mutex<[UInt: Int]>([:])

  private nonisolated func ghosttyRendererEvent(
    _ userdata: UnsafeMutableRawPointer?, _ event: ghostty_renderer_event_e
  ) {
    guard event == GHOSTTY_RENDERER_EVENT_UPDATE_FRAME_END else { return }
    let key = UInt(bitPattern: userdata)
    frameUpdateCounts.withLock { counts in
      if let count = counts[key] { counts[key] = count + 1 }
    }
  }
#endif

/// The state of the find bar.
public struct TerminalSearch: Hashable, Sendable {
  /// The search text.
  public var needle: String
  /// Matches, when Ghostty has counted them.
  public var total: Int?
  /// The selected match, 0-based, when one is selected.
  public var selected: Int?
}

/// A clipboard write the remote side asked for, waiting for the user's consent.
public struct PendingClipboardWrite: Hashable, Sendable, Identifiable {
  /// A token for this request.
  public let id: UUID
  /// The text.
  public let text: String
}

/// One terminal surface for a remote connection or a local command.
@MainActor
@Observable
@safe
public final class TerminalSurfaceController {
  /// The remote connection, or `nil` when Ghostty owns the local process.
  public let connection: (any TerminalConnection)?
  /// The connection's state.
  public internal(set) var state: TerminalConnectionState
  @ObservationIgnored private(set) var wasAttached = false
  /// The title the program set (OSC 0/2), if any.
  public internal(set) var title: String?
  /// The grid size last reported to the connection.
  public internal(set) var gridSize: TerminalGridSize?
  /// The find bar, when open.
  public internal(set) var search: TerminalSearch?
  /// A remote clipboard write awaiting consent.
  public internal(set) var pendingClipboard: PendingClipboardWrite?
  /// The last renderer error. Shown in the view; never dropped.
  public internal(set) var lastError: String?
  /// Whether the surface's view has the keyboard, so a split view can follow the pane typed in.
  public internal(set) var hasKeyboardFocus = false

  @ObservationIgnored let runtime: GhosttyRuntime
  @ObservationIgnored weak var linkHandler: TerminalLinkHandler?
  @ObservationIgnored private(set) var surface: ghostty_surface_t?
  @ObservationIgnored private let sink: SurfaceInputSink
  @ObservationIgnored private var tasks: [Task<Void, Never>] = []
  @ObservationIgnored var queueGrid: TerminalGridSize?
  @ObservationIgnored private var outputBeforeFirstSize: [UInt8] = []
  @ObservationIgnored var heldOutputLimit = 16 << 20
  @ObservationIgnored private var contentScale: Double = 0
  @ObservationIgnored let view: TerminalSurfaceView
  #if os(macOS)
    @ObservationIgnored var localEvent: (@MainActor (LocalTerminalEvent) -> Void)?
    @ObservationIgnored private var pacer: TerminalOutputPacer?
    @ObservationIgnored private(set) var framesShown = 0
    @ObservationIgnored private var contentsObservation: NSKeyValueObservation?
  #endif

  /// A surface for `connection`. Starts the connection, throwing ``GhosttyError`` on failure.
  public convenience init(
    connection: any TerminalConnection, runtime: GhosttyRuntime? = nil,
    adaptCodexColors: Bool = false
  ) throws(GhosttyError) {
    try unsafe self.init(connection: connection, runtime: runtime) { app, options in
      if adaptCodexColors { return unsafe ghostty_surface_new_codex(app, options) }
      return unsafe ghostty_surface_new(app, options)
    }
  }

  init(
    connection: (any TerminalConnection)?, runtime: GhosttyRuntime?,
    newSurface: (ghostty_app_t?, UnsafePointer<ghostty_surface_config_s>?) -> ghostty_surface_t?
  ) throws(GhosttyError) {
    let resolved: GhosttyRuntime
    if let runtime {
      resolved = runtime
    } else {
      resolved = try GhosttyRuntime.shared()
    }
    let runtime = resolved
    self.connection = connection
    self.runtime = runtime
    self.state = connection?.state ?? .attached(readOnly: false)
    if case .attached = connection?.state { wasAttached = true }
    let (input, inputContinuation) = AsyncStream<[UInt8]>.makeStream(bufferingPolicy: .unbounded)
    sink = SurfaceInputSink(continuation: inputContinuation)
    view = TerminalSurfaceView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
    unsafe try createSurface(newSurface)
    view.controller = self
    runtime.register(self)
    if let connection {
      #if os(macOS)
        pacer = makePacer()
      #endif
      startPumps(input: input, connection: connection)
      connection.start()
    }
  }

  isolated deinit {
    for task in tasks { task.cancel() }
    sink.continuation.finish()
    runtime.unregister(self)
    view.stopRendering()
    view.controller = nil
    if let surface = unsafe surface {
      unsafe ghostty_surface_free(surface)
    }
    #if os(macOS)
      // After the free: the renderer thread that counts updates has stopped.
      let key = UInt(bitPattern: ObjectIdentifier(self))
      frameUpdateCounts.withLock { $0[key] = nil }
    #endif
  }

  private func createSurface(
    _ newSurface: (ghostty_app_t?, UnsafePointer<ghostty_surface_config_s>?) -> ghostty_surface_t?
  ) throws(GhosttyError) {
    var config = unsafe ghostty_surface_config_new()
    #if os(macOS)
      unsafe config.platform_tag = GHOSTTY_PLATFORM_MACOS
      unsafe config.platform.macos.nsview = unsafe Unmanaged.passUnretained(view).toOpaque()
      contentScale = Double(NSScreen.main?.backingScaleFactor ?? 2)
      unsafe config.scale_factor = contentScale
    #else
      unsafe config.platform_tag = GHOSTTY_PLATFORM_IOS
      unsafe config.platform.ios.uiview = unsafe Unmanaged.passUnretained(view).toOpaque()
      contentScale = Double(
        view.traitCollection.displayScale > 0 ? view.traitCollection.displayScale : 3)
      unsafe config.scale_factor = contentScale
    #endif
    unsafe config.userdata = unsafe Unmanaged.passUnretained(self).toOpaque()
    unsafe config.font_size = 0
    unsafe config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW
    if connection != nil {
      unsafe config.io_mode = GHOSTTY_SURFACE_IO_MANUAL_MIRROR
      unsafe config.io_write_cb = unsafe ghosttyIOWrite
      unsafe config.io_write_userdata = unsafe Unmanaged.passUnretained(sink).toOpaque()
    } else {
      unsafe config.io_mode = GHOSTTY_SURFACE_IO_EXEC
      unsafe config.wait_after_command = true
    }
    #if os(macOS)
      unsafe config.renderer_event_cb = ghosttyRendererEvent
    #endif
    guard let surface = unsafe newSurface(runtime.app, &config) else {
      throw .surfaceCreationFailed
    }
    unsafe self.surface = surface
    unsafe ghostty_surface_set_color_scheme(
      surface, runtime.appearance.effectiveColorScheme.ghostty)
    // libghostty starts a surface focused, drawing every display refresh. Ours has the keyboard
    // only once its view becomes first responder, which reports it.
    unsafe ghostty_surface_set_focus(surface, false)
  }

  private func startPumps(input: AsyncStream<[UInt8]>, connection: any TerminalConnection) {
    tasks.append(
      Task { [weak self, output = connection.output] in
        await TerminalOutput.deliver(output) {
          #if os(macOS)
            if let waiter = self?.pacer?.pendingFrame { return await waiter.value }
          #endif
          await Task.yield()
        } render: {
          self?.render($0)
        }
      })
    tasks.append(
      Task { [weak self, states = connection.states] in
        for await state in states {
          guard let self else { return }
          if case .attached = state { self.wasAttached = true }
          self.state = state
        }
      })
    tasks.append(
      Task { [weak self] in
        for await bytes in input {
          guard let self else { return }
          self.connection?.send(bytes)
        }
      })
  }

  func render(_ item: TerminalOutput) {
    switch item {
    case .bytes(let bytes):
      show(bytes)
    case .resetScreen:
      // RIS clears the screen, scrollback and modes before the server's seed.
      show([0x1B, UInt8(ascii: "c")])
    case .clipboardWrite(let text):
      remoteCopied(text)
    }
  }

  private func show(_ bytes: [UInt8]) {
    guard gridSize != nil || queueGrid != nil, outputBeforeFirstSize.isEmpty else {
      outputBeforeFirstSize.append(contentsOf: bytes)
      if outputBeforeFirstSize.count > heldOutputLimit { showHeldOutput() }
      return
    }
    #if os(macOS)
      if let pacer {
        pacer.submit(bytes)
        return
      }
    #endif
    parse(bytes)
  }

  func showHeldOutput() {
    let held = outputBeforeFirstSize
    outputBeforeFirstSize = []
    parse(held)
  }

  func feed(_ bytes: [UInt8]) {
    #if os(macOS)
      pacer?.flush()
    #endif
    parse(bytes)
  }

  private func parse(_ bytes: [UInt8]) {
    guard let surface = unsafe surface, !bytes.isEmpty else { return }
    bytes.withUnsafeBufferPointer { buffer in
      unsafe buffer.withMemoryRebound(to: CChar.self) { chars in
        unsafe runtime.parse(surface, chars)
      }
    }
    view.requestRender()
  }

  #if os(macOS)
    private func makePacer() -> TerminalOutputPacer {
      // The address the surface's callbacks receive as their userdata.
      let key = UInt(bitPattern: ObjectIdentifier(self))
      frameUpdateCounts.withLock { $0[key] = 0 }
      contentsObservation = view.layer?.observe(\.contents) { [weak self] _, _ in
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { self?.framesShown += 1 }
      }
      let view = view
      let probe = TerminalFrameProbe(
        updatedFrames: { frameUpdateCounts.withLock { $0[key] ?? 0 } },
        shownFrames: { [weak self] in self?.framesShown ?? 0 },
        isInWindow: { unsafe view.window != nil })
      return TerminalOutputPacer(
        probe: probe, feed: { [weak self] bytes in self?.parse(bytes) },
        commit: { CATransaction.flush() })
    }
  #endif

  func renderNow() {
    guard let surface = unsafe surface else { return }
    unsafe ghostty_surface_render_now(surface)
  }

  // MARK: Size, focus and appearance

  func resize(points: CGSize, scale: CGFloat) {
    guard let surface = unsafe surface, let width = Self.pixels(points.width, scale),
      let height = Self.pixels(points.height, scale)
    else { return }
    contentScale = Double(scale)
    unsafe ghostty_surface_set_content_scale(surface, contentScale, contentScale)
    unsafe ghostty_surface_set_size(surface, width, height)
    reportGrid()
  }

  func reportGrid() {
    guard let surface = unsafe surface else { return }
    let size = unsafe ghostty_surface_size(surface)
    guard let grid = TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows)),
      grid != gridSize
    else { return }
    queueGrid = nil
    gridSize = grid
    if !outputBeforeFirstSize.isEmpty {
      // On its own turn: this runs during layout, and parsing drains libghostty's callbacks.
      Task { [weak self] in self?.showHeldOutput() }
    }
    connection?.resize(grid)
    view.requestRender()
  }

  static func pixels(_ points: CGFloat, _ scale: CGFloat) -> UInt32? {
    let pixels = (points * scale).rounded()
    guard pixels.isFinite, pixels > 0 else { return nil }
    return pixels < CGFloat(UInt32.max) ? UInt32(pixels) : UInt32.max
  }

  #if os(macOS)
    @ObservationIgnored private(set) var displayID: UInt32?

    func setDisplay(_ id: UInt32) {
      guard let surface = unsafe surface, id != displayID else { return }
      displayID = id
      unsafe ghostty_surface_set_display_id(surface, id)
    }
  #endif
}

// MARK: - Callbacks from GhosttyRuntime and diagnostics

extension TerminalSurfaceController {
  func handle(action: ghostty_action_s) -> Bool {
    switch unsafe action.tag {
    case GHOSTTY_ACTION_SET_TITLE:
      unsafe updateTitle(action.action.set_title.title)
      return true
    #if os(macOS)
      case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
        localEvent?(.exited(nil))
        return localEvent != nil
    #endif
    case GHOSTTY_ACTION_START_SEARCH, GHOSTTY_ACTION_END_SEARCH, GHOSTTY_ACTION_SEARCH_TOTAL,
      GHOSTTY_ACTION_SEARCH_SELECTED:
      unsafe handleSearch(action)
      return true
    case GHOSTTY_ACTION_OPEN_URL:
      return unsafe openURL(action.action.open_url)
    case GHOSTTY_ACTION_MOUSE_SHAPE:
      view.setPointerShape(unsafe action.action.mouse_shape)
      return true
    case GHOSTTY_ACTION_RENDER:
      // iOS drives frames from the view's display link (the fork's external render mode);
      // macOS renders on Ghostty's own renderer thread and never asks.
      return view.requestRender()
    case GHOSTTY_ACTION_RING_BELL:
      view.ringBell()
      return true
    case GHOSTTY_ACTION_CELL_SIZE:
      // A new text size gives the same view a new grid. Before the view's first size there is
      // no grid yet to correct.
      if gridSize != nil { reportGrid() }
      return true
    default:
      return false
    }
  }

  private func updateTitle(_ pointer: UnsafePointer<CChar>?) {
    guard let pointer = unsafe pointer else { return }
    let value = unsafe lossyUTF8(UnsafeRawBufferPointer(start: pointer, count: strlen(pointer)))
    title = value
    #if os(macOS)
      localEvent?(.title(value))
    #endif
  }

  private func handleSearch(_ action: ghostty_action_s) {
    switch unsafe action.tag {
    case GHOSTTY_ACTION_START_SEARCH:
      let needle = unsafe action.action.start_search.needle.map { unsafe String(cString: $0) }
      search = TerminalSearch(needle: needle ?? search?.needle ?? "")
    case GHOSTTY_ACTION_SEARCH_TOTAL:
      let total = unsafe action.action.search_total.total
      search?.total = total >= 0 ? total : nil
    case GHOSTTY_ACTION_SEARCH_SELECTED:
      let selected = unsafe action.action.search_selected.selected
      search?.selected = selected >= 0 ? selected : nil
    default:
      search = nil
    }
  }

  private func openURL(_ open: ghostty_action_open_url_s) -> Bool {
    guard let pointer = unsafe open.url else { return false }
    let bytes = unsafe UnsafeRawBufferPointer(start: pointer, count: Int(open.len))
    guard let text = unsafe String(bytes: bytes, encoding: .utf8) else {
      report("The terminal reported a link that is not valid UTF-8; it was not opened.")
      return false
    }
    guard let open = linkHandler?.open else { return TerminalLinks.open(text) }
    return TerminalLinks.open(text) { url in
      Task {
        if !(await open(url)) { report("The terminal link could not be opened.") }
      }
      return true
    }
  }

  func completePaste(state: UnsafeMutableRawPointer?) {
    guard let surface = unsafe surface else { return }
    let text = TerminalPasteboard.read() ?? ""
    text.withCString { pointer in
      unsafe ghostty_surface_complete_clipboard_request(surface, pointer, state, false)
    }
  }

  func confirmClipboard(
    content: String, state: UnsafeMutableRawPointer?, request: ghostty_clipboard_request_e
  ) {
    guard let surface = unsafe surface else { return }
    switch request {
    case GHOSTTY_CLIPBOARD_REQUEST_PASTE:
      content.withCString { pointer in
        unsafe ghostty_surface_complete_clipboard_request(surface, pointer, state, true)
      }
    default:
      lastError = "The terminal program asked to read the clipboard; the request was refused."
      // libghostty needs a string, and asks again until confirmed: refuse with an empty answer.
      "".withCString { pointer in
        unsafe ghostty_surface_complete_clipboard_request(surface, pointer, state, true)
      }
    }
  }

  func copied(text: String, requiresConfirmation: Bool) {
    if requiresConfirmation {
      remoteCopied(text)
    } else {
      TerminalPasteboard.write(text)
    }
  }

  func remoteCopied(_ text: String, policy: TerminalClipboardPolicy = .current()) {
    switch policy {
    case .ask: pendingClipboard = PendingClipboardWrite(id: UUID(), text: text)
    case .allow: TerminalPasteboard.write(text)
    case .block:
      lastError =
        "A terminal program tried to copy text. Copying is blocked in Settings > Terminal."
    }
  }

  /// Reads the live screen for the queue even when Chat opens before Terminal.
  public func styledScreenTailForQueue() -> String? {
    guard case .attached = connection?.state else { return nil }
    if gridSize == nil && queueGrid == nil {
      // The attach seed carries no dimensions. Mirror the runner's initial pane locally
      // and leave the first remote resize to the view's layout.
      var size = ghostty_surface_size_s()
      guard let surface = unsafe surface,
        unsafe ghostty_surface_set_grid_size(surface, 80, 24, &size)
      else { return nil }
      queueGrid = TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows))
      showHeldOutput()
    }
    return styledScreenTail()
  }

  // MARK: Testing and diagnostics

  /// Rendered text and cell styles from the live screen, even when the viewport is in history.
  public func styledScreenTail() -> String? {
    guard let surface = unsafe surface, let gridSize = gridSize ?? queueGrid else { return nil }
    var text = unsafe ghostty_text_s()
    guard unsafe ghostty_surface_read_screen_tail_vt(surface, UInt(gridSize.rows), 65_536, &text)
    else { return nil }
    defer { unsafe ghostty_surface_free_text(surface, &text) }
    guard let pointer = unsafe text.text else { return nil }
    return unsafe lossyUTF8(UnsafeRawBufferPointer(start: pointer, count: Int(text.text_len)))
  }

  /// The visible screen as plain text, one line per row with trailing spaces trimmed.
  public func visibleText() -> String {
    guard let surface = unsafe surface else { return "" }
    var selection = ghostty_selection_s()
    selection.top_left = ghostty_point_s(
      tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
    selection.bottom_right = ghostty_point_s(
      tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
    selection.rectangle = false
    var text = unsafe ghostty_text_s()
    guard unsafe ghostty_surface_read_text(surface, selection, &text) else { return "" }
    defer { unsafe ghostty_surface_free_text(surface, &text) }
    guard let pointer = unsafe text.text else { return "" }
    let bytes = unsafe UnsafeRawBufferPointer(start: pointer, count: Int(text.text_len))
    return unsafe lossyUTF8(bytes)
  }

  func report(_ message: String) {
    lastError = message
    GhosttyRuntime.log(message)
  }

  // MARK: User commands

  /// Runs a Ghostty binding action such as `copy_to_clipboard`. Returns whether it ran.
  @discardableResult
  public func perform(_ action: String) -> Bool {
    guard let surface = unsafe surface else { return false }
    return action.withCString { pointer in
      unsafe ghostty_surface_binding_action(surface, pointer, UInt(action.utf8.count))
    }
  }

  /// Copies the selection to the system clipboard.
  public func copy() { perform("copy_to_clipboard") }
  /// Pastes the system clipboard into the program (bracketed when it asked for it).
  public func paste() { perform("paste_from_clipboard") }
  /// Pastes `text` as the program expects a paste.
  public func paste(_ text: String) {
    guard let surface = unsafe surface, !text.isEmpty else { return }
    text.withCString { pointer in
      unsafe ghostty_surface_text(surface, pointer, UInt(text.utf8.count))
    }
  }

  /// Selects the whole screen and scrollback.
  public func selectAll() { perform("select_all") }
  /// Whether text is selected.
  public var hasSelection: Bool {
    guard let surface = unsafe surface else { return false }
    return unsafe ghostty_surface_has_selection(surface)
  }

  /// Opens the find bar, searching for the selected text when there is some.
  public func startSearch() {
    if search == nil { search = TerminalSearch(needle: "") }
    perform(hasSelection ? "search_selection" : "start_search")
  }

  /// Searches for `needle` (empty cancels the search but keeps the bar).
  public func updateSearch(_ needle: String) {
    // A find bar that reappears sets its field to the current needle; Ghostty wouldn't recount.
    guard search?.needle != needle else { return }
    search = TerminalSearch(needle: needle)
    perform("search:\(needle)")
  }

  /// Moves to the next (or previous) match.
  public func searchNext(backwards: Bool = false) {
    perform(backwards ? "navigate_search:previous" : "navigate_search:next")
  }

  /// Closes the find bar.
  public func endSearch() {
    perform("end_search")
    search = nil
  }

  /// Sends committed text as if typed (accessory keys, dictation).
  public func type(_ text: String) {
    guard let surface = unsafe surface, !text.isEmpty else { return }
    text.withCString { pointer in
      unsafe ghostty_surface_text_input(surface, pointer, UInt(text.utf8.count))
    }
  }

  /// Sends one key through Ghostty's encoder, so the program's keyboard modes apply.
  @discardableResult
  public func press(_ key: TerminalKey, modifiers: TerminalModifiers = []) -> Bool {
    guard let surface = unsafe surface else { return false }
    var event = unsafe ghostty_input_key_s()
    unsafe event.keycode = key.macKeyCode
    unsafe event.mods = modifiers.ghostty
    unsafe event.consumed_mods = GHOSTTY_MODS_NONE
    unsafe event.unshifted_codepoint = key.unshiftedCodepoint
    unsafe event.composing = false
    unsafe event.text = nil
    unsafe event.action = GHOSTTY_ACTION_PRESS
    let handled = unsafe ghostty_surface_key(surface, event)
    unsafe event.action = GHOSTTY_ACTION_RELEASE
    unsafe ghostty_surface_key(surface, event)
    return handled
  }

  func setFocused(_ focused: Bool) {
    if hasKeyboardFocus != focused { hasKeyboardFocus = focused }
    guard let surface = unsafe surface else { return }
    unsafe ghostty_surface_set_focus(surface, focused)
    if focused { connection?.foreground() }
  }

  /// Gives the terminal keyboard focus (on iOS this shows the keyboard and accessory row).
  public func focus() {
    view.focusKeyboard()
  }

  /// Accepts the pending remote clipboard write.
  public func acceptPendingClipboard() {
    guard let pending = pendingClipboard else { return }
    TerminalPasteboard.write(pending.text)
    pendingClipboard = nil
  }

  /// Declines the pending remote clipboard write.
  public func declinePendingClipboard() {
    pendingClipboard = nil
  }

  /// Clears ``lastError`` after the user saw it.
  public func clearError() { lastError = nil }

  func setPreedit(_ text: String?) {
    guard let surface = unsafe surface else { return }
    if let text, !text.isEmpty {
      text.withCString { pointer in
        unsafe ghostty_surface_preedit(surface, pointer, UInt(text.utf8.count))
      }
    } else {
      unsafe ghostty_surface_preedit(surface, nil, 0)
    }
  }

  func sendKey(_ key: ghostty_input_key_s, text: String? = nil) {
    guard let surface = unsafe surface else { return }
    var event = unsafe key
    if let text, !text.isEmpty {
      text.withCString { pointer in
        unsafe event.text = pointer
        unsafe ghostty_surface_key(surface, event)
      }
    } else {
      unsafe event.text = nil
      unsafe ghostty_surface_key(surface, event)
    }
  }

  func imePoint() -> CGRect? {
    guard let surface = unsafe surface else { return nil }
    var originX = 0.0
    var originY = 0.0
    var width = 0.0
    var height = 0.0
    unsafe ghostty_surface_ime_point(surface, &originX, &originY, &width, &height)
    return CGRect(x: originX, y: originY, width: width, height: height)
  }

  func apply(config: ghostty_config_t, colorScheme: TerminalColorScheme) {
    guard let surface = unsafe surface else { return }
    unsafe ghostty_surface_update_config(surface, config)
    if connection != nil {
      unsafe ghostty_surface_update_theme_config(surface, config)
    }
    unsafe ghostty_surface_set_color_scheme(surface, colorScheme.ghostty)
    // Ghostty's updateConfig skips unbalanced padding updates; toggling scale refreshes it.
    if contentScale > 0 {
      let nudged = contentScale + 0.05
      unsafe ghostty_surface_set_content_scale(surface, nudged, nudged)
      unsafe ghostty_surface_set_content_scale(surface, contentScale, contentScale)
      if gridSize != nil { reportGrid() }
    }
    unsafe ghostty_surface_refresh(surface)
    view.requestRender()
  }
}

// MARK: - Local commands (macOS)

#if os(macOS)
  /// Events from a command running on a local terminal surface.
  public enum LocalTerminalEvent {
    case title(String)
    case exited(UInt32?)
  }

  extension TerminalSurfaceController {
    /// Runs a shell script on an interactive PTY owned by this surface.
    public convenience init(
      localScript: String, onEvent: @escaping @MainActor (LocalTerminalEvent) -> Void
    ) throws {
      let result = try LocalCommandResult()
      let script = """
        (
        \(localScript)
        )
        result=$?
        printf '%s\\n' "$result" > \(Self.quote(result.file.path))
        exit "$result"
        """
      let command = "/bin/sh -lc " + Self.quote(script)
      try unsafe self.init(connection: nil, runtime: nil) { app, config in
        guard var local = unsafe config?.pointee else { return nil }
        return command.withCString { pointer in
          unsafe local.command = pointer
          return unsafe ghostty_surface_new(app, &local)
        }
      }
      localEvent = { event in
        switch event {
        case .title: onEvent(event)
        case .exited: onEvent(.exited(result.exitCode()))
        }
      }
    }

    private static func quote(_ text: String) -> String {
      "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
  }

  // macOS login can report zero to Ghostty even when its child fails. Read the status written
  // by the shell itself once Ghostty observes process exit.
  private final class LocalCommandResult {
    let file: URL
    private let directory: URL
    private let logger = Logger(subsystem: "ai.omnigent.terminal", category: "LocalCommand")

    init() throws {
      directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      file = directory.appending(path: "status")
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
    }

    func exitCode() -> UInt32? {
      do {
        let text = try String(contentsOf: file, encoding: .utf8)
        return UInt32(text.trimmingCharacters(in: .whitespacesAndNewlines))
      } catch {
        logger.notice("The terminal ended without a shell status: \(error.localizedDescription)")
        return nil
      }
    }

    isolated deinit {
      do { try FileManager.default.removeItem(at: directory) } catch {
        logger.error("Could not remove the local command result: \(error.localizedDescription)")
      }
    }
  }
#endif
