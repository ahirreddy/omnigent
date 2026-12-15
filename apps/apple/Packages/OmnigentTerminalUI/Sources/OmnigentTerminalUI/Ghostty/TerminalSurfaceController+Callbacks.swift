// Part of TerminalSurfaceController; see TerminalSurfaceController.swift for attribution.

import Foundation
import OmnigentGhosttyKit

/// Callbacks from ``GhosttyRuntime`` and diagnostics.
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

  /// Ghostty asks for the clipboard to paste. `state` identifies the request.
  func completePaste(state: UnsafeMutableRawPointer?) {
    guard let surface = unsafe surface else { return }
    let text = TerminalPasteboard.read() ?? ""
    text.withCString { pointer in
      unsafe ghostty_surface_complete_clipboard_request(surface, pointer, state, false)
    }
  }

  /// Ghostty asks to confirm a clipboard access. A paste that Ghostty flags as unsafe (for
  /// example multi-line text into a program without bracketed paste) is confirmed by the user's
  /// own paste action; remote OSC 52 reads are refused.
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

  /// Ghostty copied text (a user copy, or an OSC 52 write when `requiresConfirmation`).
  func copied(text: String, requiresConfirmation: Bool) {
    if requiresConfirmation {
      remoteCopied(text)
    } else {
      TerminalPasteboard.write(text)
    }
  }

  /// A terminal program copied `text`: copy, ask or refuse, as Settings > Terminal says.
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
  /// - Returns: The styled screen tail of an attached terminal, or `nil` if unavailable.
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

  /// Records a renderer error for the view.
  func report(_ message: String) {
    lastError = message
    GhosttyRuntime.log(message)
  }
}
