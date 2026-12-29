// Owns one libghostty surface driven by a remote `TerminalConnection` or local command.
// Adapted from Ghostty's SurfaceView_AppKit/UIKit (MIT) and manaflow-ai/ghostty manual I/O (MIT).
// See THIRD_PARTY_NOTICES.md.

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
  init(continuation: AsyncStream<[UInt8]>.Continuation) { self.continuation = continuation }
}
private nonisolated func ghosttyIOWrite(
  _ userdata: UnsafeMutableRawPointer?, _ data: UnsafePointer<CChar>?, _ length: UInt
) {
  guard let userdata = unsafe userdata, let data = unsafe data, length > 0 else { return }
  unsafe Unmanaged<SurfaceInputSink>.fromOpaque(userdata).takeUnretainedValue()
    .continuation.yield(unsafe Array(UnsafeRawBufferPointer(start: data, count: Int(length))))
}
#if os(macOS)
  private nonisolated let frameUpdateCounts = Mutex<[UInt: Int]>([:])
  private nonisolated func ghosttyRendererEvent(
    _ userdata: UnsafeMutableRawPointer?, _ event: ghostty_renderer_event_e
  ) {
    guard event == GHOSTTY_RENDERER_EVENT_UPDATE_FRAME_END else { return }
    frameUpdateCounts.withLock { if let count = $0[UInt(bitPattern: userdata)] { $0[UInt(bitPattern: userdata)] = count + 1 } }
  }
  private nonisolated func ghosttyRenderPresented(_: UnsafeMutableRawPointer?, _: UInt64) {}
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
@MainActor @Observable @safe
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
  @ObservationIgnored private var smoothRow: UInt64 = 0
  @ObservationIgnored private var smoothPixelOffset: Float = 0
  @ObservationIgnored private var smoothRevision: UInt64 = 0
  @ObservationIgnored let view: TerminalSurfaceView
  #if os(macOS)
    @ObservationIgnored var localEvent: (@MainActor (LocalTerminalEvent) -> Void)?
    @ObservationIgnored private var pacer: TerminalOutputPacer?
    @ObservationIgnored private(set) var framesShown = 0
    @ObservationIgnored private var contentsObservation: NSKeyValueObservation?
    @ObservationIgnored private(set) var displayID: UInt32?
    @ObservationIgnored private var scrollRenderToken: UInt64 = 0
    @ObservationIgnored private var isSurfaceVisible = true
  #else
    @ObservationIgnored private var needsConfigRefresh = false
  #endif
  /// A surface for `connection`. Starts the connection, throwing ``GhosttyError`` on failure.
  public convenience init(
    connection: any TerminalConnection, runtime: GhosttyRuntime? = nil, adaptCodexColors: Bool = false
  ) throws(GhosttyError) {
    try unsafe self.init(connection: connection, runtime: runtime) { app, opts in
      adaptCodexColors ? unsafe ghostty_surface_new_codex(app, opts) : unsafe ghostty_surface_new(app, opts)
    }
  }
  init(
    connection: (any TerminalConnection)?, runtime: GhosttyRuntime?,
    newSurface: (ghostty_app_t?, UnsafePointer<ghostty_surface_config_s>?) -> ghostty_surface_t?
  ) throws(GhosttyError) {
    let resolved: GhosttyRuntime
    if let runtime { resolved = runtime } else { resolved = try GhosttyRuntime.shared() }
    (self.connection, self.runtime, state) = (connection, resolved, connection?.state ?? .attached(readOnly: false))
    if case .attached = connection?.state { wasAttached = true }
    let (input, inputCont) = AsyncStream<[UInt8]>.makeStream(bufferingPolicy: .unbounded)
    sink = SurfaceInputSink(continuation: inputCont)
    view = TerminalSurfaceView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
    unsafe try createSurface(newSurface)
    view.controller = self
    #if os(macOS)
      view.reportVisibility()
    #endif
    resolved.register(self)
    guard let connection else { return }
    #if os(macOS)
      pacer = makePacer()
    #endif
    startPumps(input: input, connection: connection)
    connection.start()
  }
  isolated deinit {
    for task in tasks { task.cancel() }
    sink.continuation.finish()
    runtime.unregister(self)
    view.stopRendering()
    view.controller = nil
    if let surf = unsafe surface { unsafe ghostty_surface_free(surf) }
    #if os(macOS)
      // After the free: the renderer thread that counts updates has stopped.
      frameUpdateCounts.withLock { $0[UInt(bitPattern: ObjectIdentifier(self))] = nil }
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
      unsafe config.renderer_event_cb = ghosttyRendererEvent
    #else
      unsafe config.platform_tag = GHOSTTY_PLATFORM_IOS
      unsafe config.platform.ios.uiview = unsafe Unmanaged.passUnretained(view).toOpaque()
      contentScale = Double(view.traitCollection.displayScale > 0 ? view.traitCollection.displayScale : 3)
    #endif
    unsafe (config.scale_factor, config.userdata, config.font_size, config.context) = (
      contentScale, unsafe Unmanaged.passUnretained(self).toOpaque(), 0, GHOSTTY_SURFACE_CONTEXT_WINDOW
    )
    if connection != nil {
      unsafe (config.io_mode, config.io_write_cb, config.io_write_userdata) = (
        GHOSTTY_SURFACE_IO_MANUAL_MIRROR, unsafe ghosttyIOWrite, unsafe Unmanaged.passUnretained(sink).toOpaque()
      )
    } else {
      unsafe (config.io_mode, config.wait_after_command) = (GHOSTTY_SURFACE_IO_EXEC, true)
    }
    guard let surf = unsafe newSurface(runtime.app, &config) else { throw .surfaceCreationFailed }
    unsafe surface = surf
    unsafe ghostty_surface_set_color_scheme(surf, runtime.appearance.effectiveColorScheme.ghostty)
    unsafe ghostty_surface_set_focus(surf, false)
    #if os(macOS)
      unsafe _ = ghostty_surface_set_render_presented_callback(surf, ghosttyRenderPresented, nil)
    #endif
  }
  private func startPumps(input: AsyncStream<[UInt8]>, connection: any TerminalConnection) {
    tasks = [
      Task { [weak self, output = connection.output] in
        await TerminalOutput.deliver(output) {
          #if os(macOS)
            if let waiter = self?.pacer?.pendingFrame { return await waiter.value }
          #endif
          await Task.yield()
        } render: { self?.render($0) }
      },
      Task { [weak self, states = connection.states] in
        for await state in states {
          guard let self else { return }
          if case .attached = state { self.wasAttached = true }
          self.state = state
        }
      },
      Task { [weak self] in
        for await bytes in input { if let self { self.connection?.send(bytes) } else { return } }
      },
    ]
  }
  func render(_ item: TerminalOutput) {
    switch item {
    case .bytes(let bytes): show(bytes)
    case .resetScreen: show([0x1B, UInt8(ascii: "c")])  // RIS clears screen, scrollback, modes.
    case .clipboardWrite(let text): remoteCopied(text)
    }
  }
  private func show(_ bytes: [UInt8]) {
    guard gridSize != nil || queueGrid != nil, outputBeforeFirstSize.isEmpty else {
      outputBeforeFirstSize.append(contentsOf: bytes)
      if outputBeforeFirstSize.count > heldOutputLimit { showHeldOutput() }
      return
    }
    #if os(macOS)
      if let pacer { pacer.submit(bytes) } else { parse(bytes) }
    #else
      parse(bytes)
    #endif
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
    guard let surf = unsafe surface, !bytes.isEmpty else { return }
    bytes.withUnsafeBufferPointer { buf in
      unsafe buf.withMemoryRebound(to: CChar.self) { unsafe runtime.parse(surf, $0) }
    }
    view.requestRender()
  }
  #if os(macOS)
    private func makePacer() -> TerminalOutputPacer {
      let key = UInt(bitPattern: ObjectIdentifier(self))
      frameUpdateCounts.withLock { $0[key] = 0 }
      contentsObservation = view.layer?.observe(\.contents) { [weak self] _, _ in
        if Thread.isMainThread { MainActor.assumeIsolated { self?.framesShown += 1 } }
      }
      let view = view
      let probe = TerminalFrameProbe(
        updatedFrames: { frameUpdateCounts.withLock { $0[key] ?? 0 } },
        shownFrames: { [weak self] in self?.framesShown ?? 0 }, isInWindow: { view.isSurfaceVisible })
      return TerminalOutputPacer(probe: probe, feed: { [weak self] in self?.parse($0) }, commit: { CATransaction.flush() })
    }
    func setDisplay(_ id: UInt32) {
      guard let surf = unsafe surface, id != displayID else { return }
      displayID = id
      unsafe ghostty_surface_set_display_id(surf, id)
    }
    func setVisible(_ visible: Bool) {
      guard visible != isSurfaceVisible else { return }
      isSurfaceVisible = visible
      guard let surf = unsafe surface else { return }
      unsafe ghostty_surface_set_occlusion(surf, visible)
      if visible { unsafe ghostty_surface_refresh(surf) }
    }
    // Unfocused surfaces pace normal wakes to 30 FPS; bypass that while actively scrolling.
    func requestUnfocusedScrollRender() {
      guard !hasKeyboardFocus, let surf = unsafe surface else { return }
      scrollRenderToken &+= 1
      if scrollRenderToken == 0 { scrollRenderToken = 1 }
      unsafe _ = ghostty_surface_request_render_with_token(surf, scrollRenderToken)
    }
  #endif
  func cellHeightPoints(scale: CGFloat) -> CGFloat {
    guard let surf = unsafe surface else { return 16 }
    let cellPx = CGFloat(unsafe ghostty_surface_size(surf).cell_height_px)
    return cellPx > 0 ? cellPx / max(1, scale) : 16
  }
  func canSmoothScroll() -> Bool {
    guard TerminalPreferences.smoothScrollingEnabled(), let surf = unsafe surface,
      !(unsafe ghostty_surface_mouse_captured(surf)), !(unsafe ghostty_surface_is_alternate_screen(surf))
    else {
      smoothPixelOffset = 0
      return false
    }
    return true
  }
  @discardableResult
  func smoothScroll(deltaPointsY: CGFloat, scale: CGFloat) -> Bool {
    guard canSmoothScroll(), let surf = unsafe surface else { return false }
    guard deltaPointsY.isFinite, deltaPointsY != 0 else { return true }
    let cellPx = Double(unsafe ghostty_surface_size(surf).cell_height_px)
    guard cellPx > 0 else { return false }
    let deltaPx = -Double(deltaPointsY) * Double(max(1, scale))
    var sb = ghostty_surface_scrollbar_s()
    guard unsafe ghostty_surface_scrollbar(surf, &sb) else { return false }
    for _ in 0..<6 {
      let maxRow = sb.total > sb.len ? sb.total - sb.len : 0
      guard maxRow > 0 else {
        (smoothRow, smoothPixelOffset, smoothRevision) = (sb.offset, 0, sb.row_space_revision)
        return true
      }
      // Keep the fractional offset across output ticks while the viewport row has not moved.
      let currentPixel = (sb.offset == smoothRow && sb.offset < maxRow) ? Double(smoothPixelOffset) : 0
      let clamped = min(max(0, Double(sb.offset) * cellPx + currentPixel + deltaPx), Double(maxRow) * cellPx)
      let nextRow = min(maxRow, UInt64(floor(clamped / cellPx)))
      let nextPixel = nextRow == maxRow ? Float(0) : Float(clamped - Double(nextRow) * cellPx)
      var updated = ghostty_surface_scrollbar_s()
      if unsafe ghostty_surface_scroll_to_row_pixel_if_revision(surf, nextRow, nextPixel, sb.row_space_revision, &updated) {
        let updatedMax = updated.total > updated.len ? updated.total - updated.len : 0
        let appliedPixel = updated.offset >= updatedMax ? Float(0) : nextPixel
        (smoothRow, smoothPixelOffset, smoothRevision) = (updated.offset, appliedPixel, updated.row_space_revision)
        view.requestRender()
        #if os(macOS)
          requestUnfocusedScrollRender()
        #endif
        return true
      }
      if updated.total > 0 || updated.row_space_revision != sb.row_space_revision {
        sb = updated
      } else if !(unsafe ghostty_surface_scrollbar(surf, &sb)) {
        return false
      }
    }
    return true
  }
  func activeSmoothScrollOffsetPoints(scale: CGFloat) -> CGFloat {
    guard smoothPixelOffset != 0, let surf = unsafe surface else { return 0 }
    var sb = ghostty_surface_scrollbar_s()
    let maxRow = (unsafe ghostty_surface_scrollbar(surf, &sb)) && sb.total > sb.len ? sb.total - sb.len : 0
    guard maxRow > 0, sb.offset == smoothRow, sb.offset < maxRow else {
      smoothPixelOffset = 0
      return 0
    }
    return CGFloat(smoothPixelOffset) / max(1, scale)
  }
  func renderNow() {
    #if os(iOS)
      guard !view.renderingSuspended else { return }
    #endif
    if let surf = unsafe surface { unsafe ghostty_surface_render_now(surf) }
  }
  func resize(points: CGSize, scale: CGFloat) {
    #if os(iOS)
      guard !view.renderingSuspended else { return }
    #endif
    guard let surf = unsafe surface, let wide = Self.pixels(points.width, scale),
      let high = Self.pixels(points.height, scale) else { return }
    contentScale = Double(scale)
    unsafe ghostty_surface_set_content_scale(surf, contentScale, contentScale)
    unsafe ghostty_surface_set_size(surf, wide, high)
    reportGrid()
  }
  #if os(iOS)
    func resumeRendering() {
      guard !view.renderingSuspended else { return }
      if needsConfigRefresh {
        needsConfigRefresh = false
        do {
          let cfg = unsafe try GhosttyRuntime.makeConfig(runtime.appearance)
          defer { unsafe ghostty_config_free(cfg) }
          unsafe apply(config: cfg, colorScheme: runtime.appearance.effectiveColorScheme)
        } catch {}
      }
      resize(points: view.bounds.size, scale: view.traitCollection.displayScale)
    }
  #endif
  func reportGrid() {
    guard let surf = unsafe surface else { return }
    let size = unsafe ghostty_surface_size(surf)
    guard let grid = TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows)), grid != gridSize else { return }
    (queueGrid, gridSize) = (nil, grid)
    if !outputBeforeFirstSize.isEmpty { Task { [weak self] in self?.showHeldOutput() } }
    connection?.resize(grid)
    view.requestRender()
  }
  static func pixels(_ points: CGFloat, _ scale: CGFloat) -> UInt32? {
    let pixels = (points * scale).rounded()
    guard pixels.isFinite, pixels > 0 else { return nil }
    return pixels < CGFloat(UInt32.max) ? UInt32(pixels) : UInt32.max
  }
  func handle(action: ghostty_action_s) -> Bool {
    switch unsafe action.tag {
    case GHOSTTY_ACTION_OPEN_URL: return unsafe openURL(action.action.open_url)
    case GHOSTTY_ACTION_RENDER: return view.requestRender()
    #if os(macOS)
      case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
        localEvent?(.exited(nil))
        return localEvent != nil
    #endif
    case GHOSTTY_ACTION_SET_TITLE: unsafe updateTitle(action.action.set_title.title)
    case GHOSTTY_ACTION_START_SEARCH, GHOSTTY_ACTION_END_SEARCH, GHOSTTY_ACTION_SEARCH_TOTAL,
      GHOSTTY_ACTION_SEARCH_SELECTED: unsafe handleSearch(action)
    case GHOSTTY_ACTION_MOUSE_SHAPE: view.setPointerShape(unsafe action.action.mouse_shape)
    case GHOSTTY_ACTION_RING_BELL: view.ringBell()
    case GHOSTTY_ACTION_CELL_SIZE: if gridSize != nil { reportGrid() }
    default: return false
    }
    return true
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
      search = TerminalSearch(needle: (unsafe action.action.start_search.needle.map { unsafe String(cString: $0) }) ?? search?.needle ?? "")
    case GHOSTTY_ACTION_SEARCH_TOTAL:
      let total = unsafe action.action.search_total.total
      search?.total = total >= 0 ? total : nil
    case GHOSTTY_ACTION_SEARCH_SELECTED:
      let selected = unsafe action.action.search_selected.selected
      search?.selected = selected >= 0 ? selected : nil
    default: search = nil
    }
  }
  private func openURL(_ open: ghostty_action_open_url_s) -> Bool {
    guard let pointer = unsafe open.url else { return false }
    guard let text = unsafe String(bytes: UnsafeRawBufferPointer(start: pointer, count: Int(open.len)), encoding: .utf8) else {
      report("The terminal reported a link that is not valid UTF-8; it was not opened.")
      return false
    }
    guard let open = linkHandler?.open else { return TerminalLinks.open(text) }
    return TerminalLinks.open(text) { url in
      Task { if await !open(url) { report("The terminal link could not be opened.") } }
      return true
    }
  }
  private func completeClipboard(_ text: String, state: UnsafeMutableRawPointer?, confirmed: Bool) {
    guard let surf = unsafe surface else { return }
    text.withCString { unsafe ghostty_surface_complete_clipboard_request(surf, $0, state, confirmed) }
  }
  func completePaste(state: UnsafeMutableRawPointer?) {
    unsafe completeClipboard(TerminalPasteboard.read() ?? "", state: state, confirmed: false)
  }
  func confirmClipboard(content: String, state: UnsafeMutableRawPointer?, request: ghostty_clipboard_request_e) {
    let allow = request == GHOSTTY_CLIPBOARD_REQUEST_PASTE
    if !allow { lastError = "The terminal program asked to read the clipboard; the request was refused." }
    unsafe completeClipboard(allow ? content : "", state: state, confirmed: true)
  }
  func copied(text: String, requiresConfirmation: Bool) {
    if requiresConfirmation { remoteCopied(text) } else { TerminalPasteboard.write(text) }
  }
  func remoteCopied(_ text: String, policy: TerminalClipboardPolicy = .current()) {
    switch policy {
    case .ask: pendingClipboard = PendingClipboardWrite(id: UUID(), text: text)
    case .allow: TerminalPasteboard.write(text)
    case .block: lastError = "A terminal program tried to copy text. Copying is blocked in Settings > Terminal."
    }
  }
  private func readText(_ read: (ghostty_surface_t, UnsafeMutablePointer<ghostty_text_s>) -> Bool) -> String? {
    guard let surf = unsafe surface else { return nil }
    var text = unsafe ghostty_text_s()
    guard unsafe read(surf, &text) else { return nil }
    defer { unsafe ghostty_surface_free_text(surf, &text) }
    return unsafe text.text.map { unsafe lossyUTF8(UnsafeRawBufferPointer(start: $0, count: Int(text.text_len))) }
  }
  /// Reads the live screen for the queue even when Chat opens before Terminal.
  public func styledScreenTailForQueue() -> String? {
    guard case .attached = connection?.state else { return nil }
    if gridSize == nil && queueGrid == nil {
      var size = ghostty_surface_size_s()
      guard let surf = unsafe surface, unsafe ghostty_surface_set_grid_size(surf, 80, 24, &size) else { return nil }
      queueGrid = TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows))
      showHeldOutput()
    }
    return styledScreenTail()
  }
  /// Rendered text and cell styles from the live screen, even when the viewport is in history.
  public func styledScreenTail() -> String? {
    (gridSize ?? queueGrid).flatMap { grid in
      unsafe readText { unsafe ghostty_surface_read_screen_tail_vt($0, UInt(grid.rows), 65_536, $1) }
    }
  }
  /// The visible screen as plain text, one line per row with trailing spaces trimmed.
  public func visibleText() -> String {
    var sel = ghostty_selection_s()
    sel.top_left = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
    sel.bottom_right = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
    sel.rectangle = false
    return unsafe readText { unsafe ghostty_surface_read_text($0, sel, $1) } ?? ""
  }
  func report(_ message: String) {
    lastError = message
    GhosttyRuntime.log(message)
  }
  private func passText(_ text: String, _ call: (ghostty_surface_t, UnsafePointer<CChar>, UInt) -> Void) {
    guard let surf = unsafe surface, !text.isEmpty else { return }
    text.withCString { unsafe call(surf, $0, UInt(text.utf8.count)) }
  }
  /// Runs a Ghostty binding action such as `copy_to_clipboard`. Returns whether it ran.
  @discardableResult
  public func perform(_ action: String) -> Bool {
    guard let surf = unsafe surface else { return false }
    return action.withCString { unsafe ghostty_surface_binding_action(surf, $0, UInt(action.utf8.count)) }
  }
  /// Copies the selection to the system clipboard.
  public func copy() { perform("copy_to_clipboard") }
  /// Selects the whole screen and scrollback.
  public func selectAll() { perform("select_all") }
  /// Whether text is selected.
  public var hasSelection: Bool { unsafe surface.map { unsafe ghostty_surface_has_selection($0) } ?? false }
  /// Opens the find bar, searching for the selected text when there is some.
  public func startSearch() {
    if search == nil { search = TerminalSearch(needle: "") }
    perform(hasSelection ? "search_selection" : "start_search")
  }
  /// Searches for `needle` (empty cancels the search but keeps the bar).
  public func updateSearch(_ needle: String) {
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
  public func type(_ text: String) { unsafe passText(text) { unsafe ghostty_surface_text_input($0, $1, $2) } }
  /// Sends one key through Ghostty's encoder, so the program's keyboard modes apply.
  @discardableResult
  public func press(_ key: TerminalKey, modifiers: TerminalModifiers = []) -> Bool {
    pressKey(code: key.macKeyCode, codepoint: key.unshiftedCodepoint, modifiers: modifiers)
  }
  @discardableResult
  func pressKey(code: UInt32, codepoint: UInt32, modifiers: TerminalModifiers) -> Bool {
    guard let surf = unsafe surface else { return false }
    var event = unsafe makeGhosttyKey(keycode: code, mods: modifiers.ghostty, codepoint: codepoint)
    let handled = unsafe ghostty_surface_key(surf, event)
    unsafe event.action = GHOSTTY_ACTION_RELEASE
    unsafe ghostty_surface_key(surf, event)
    return handled
  }
  func setFocused(_ focused: Bool) {
    if hasKeyboardFocus != focused { hasKeyboardFocus = focused }
    guard let surf = unsafe surface else { return }
    unsafe ghostty_surface_set_focus(surf, focused)
    if focused { connection?.foreground() }
  }
  /// Gives the terminal keyboard focus (on iOS this shows the keyboard and accessory row).
  public func focus() { view.focusKeyboard() }
  /// Accepts the pending remote clipboard write.
  public func acceptPendingClipboard() {
    guard let pending = pendingClipboard else { return }
    TerminalPasteboard.write(pending.text)
    pendingClipboard = nil
  }
  /// Declines the pending remote clipboard write.
  public func declinePendingClipboard() { pendingClipboard = nil }
  /// Clears ``lastError`` after the user saw it.
  public func clearError() { lastError = nil }
  func setPreedit(_ text: String?) {
    if let text, !text.isEmpty { unsafe passText(text) { unsafe ghostty_surface_preedit($0, $1, $2) } }
    else if let surf = unsafe surface { unsafe ghostty_surface_preedit(surf, nil, 0) }
  }
  func sendKey(_ key: ghostty_input_key_s, text: String? = nil) {
    guard let surf = unsafe surface else { return }
    var event = unsafe key
    guard let text, !text.isEmpty else {
      unsafe event.text = nil
      unsafe ghostty_surface_key(surf, event)
      return
    }
    text.withCString {
      unsafe event.text = $0
      unsafe ghostty_surface_key(surf, event)
    }
  }
  func imePoint() -> CGRect? {
    guard let surf = unsafe surface else { return nil }
    var (originX, originY, width, height) = (0.0, 0.0, 0.0, 0.0)
    unsafe ghostty_surface_ime_point(surf, &originX, &originY, &width, &height)
    return CGRect(x: originX, y: originY, width: width, height: height)
  }
  func apply(config: ghostty_config_t, colorScheme: TerminalColorScheme) {
    #if os(iOS)
      if view.renderingSuspended {
        needsConfigRefresh = true
        return
      }
    #endif
    guard let surf = unsafe surface else { return }
    unsafe ghostty_surface_update_config(surf, config)
    if connection != nil { unsafe ghostty_surface_update_theme_config(surf, config) }
    unsafe ghostty_surface_set_color_scheme(surf, colorScheme.ghostty)
    // Ghostty's updateConfig skips unbalanced padding updates; toggling scale refreshes it.
    if contentScale > 0 {
      let nudged = contentScale + 0.05
      unsafe ghostty_surface_set_content_scale(surf, nudged, nudged)
      unsafe ghostty_surface_set_content_scale(surf, contentScale, contentScale)
      if gridSize != nil { reportGrid() }
    }
    unsafe ghostty_surface_refresh(surf)
    view.requestRender()
  }
}
#if os(macOS)
  /// Events from a command running on a local terminal surface.
  public enum LocalTerminalEvent { case title(String), exited(UInt32?) }
  extension TerminalSurfaceController {
    /// Runs a shell script on an interactive PTY owned by this surface.
    public convenience init(
      localScript: String, onEvent: @escaping @MainActor (LocalTerminalEvent) -> Void
    ) throws {
      let result = try LocalCommandResult()
      let script =
        "(\n\(localScript)\n)\nresult=$?\nprintf '%s\\n' \"$result\" > \(Self.quote(result.file.path))\nexit \"$result\""
      let command = "/bin/sh -lc " + Self.quote(script)
      try unsafe self.init(connection: nil, runtime: nil) { app, config in
        guard var local = unsafe config?.pointee else { return nil }
        return command.withCString {
          unsafe local.command = $0
          return unsafe ghostty_surface_new(app, &local)
        }
      }
      localEvent = { event in
        if case .exited = event { onEvent(.exited(result.exitCode())) } else { onEvent(event) }
      }
    }
    private static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
  }
  private final class LocalCommandResult {
    let file: URL
    private let directory: URL
    private let logger = Logger(subsystem: "ai.omnigent.terminal", category: "LocalCommand")
    init() throws {
      directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      file = directory.appending(path: "status")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    func exitCode() -> UInt32? {
      do { return UInt32(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) } catch {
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
