// The libghostty app runtime: one `ghostty_app_t` per process plus its C callbacks.
//
// Adapted from Ghostty's macOS app (`macos/Sources/Ghostty/Ghostty.App.swift`), MIT License,
// Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors. See THIRD_PARTY_NOTICES.md.

import CoreText
import Foundation
import OSLog
import OmnigentGhosttyKit

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Why libghostty could not start or create a surface.
public enum GhosttyError: Error, Hashable, Sendable, CustomStringConvertible {
  /// `ghostty_init` failed with this code.
  case initFailed(code: Int32)
  /// `ghostty_app_new` returned NULL.
  case appCreationFailed
  /// `ghostty_surface_new` returned NULL.
  case surfaceCreationFailed
  /// The generated configuration has errors. Each is Ghostty's message.
  case invalidConfiguration([String])

  /// A readable description.
  public var description: String {
    switch self {
    case .initFailed(let code): "The terminal renderer failed to start (code \(code))."
    case .appCreationFailed: "The terminal renderer could not create its runtime."
    case .surfaceCreationFailed: "The terminal renderer could not create a terminal surface."
    case .invalidConfiguration(let messages):
      "The terminal configuration is invalid: " + messages.joined(separator: "; ")
    }
  }
}

/// Where a caller gets the runtime. A test swaps in one that fails, as a renderer that can't start.
typealias GhosttyRuntimeSource = @MainActor () throws(GhosttyError) -> GhosttyRuntime

/// Builds a finalized configuration for an appearance.
typealias GhosttyConfigMaker =
  @MainActor (TerminalAppearance) throws(GhosttyError) -> ghostty_config_t

/// The process-wide libghostty runtime. Every terminal surface belongs to it.
///
/// libghostty requires one app per process, ticked on the main thread whenever its wakeup
/// callback fires. Configuration comes from ``TerminalAppearance``: Ghostty's own config files are
/// never read, so a user's `~/.config/ghostty` does not leak into Omnigent.
@MainActor
@safe
public final class GhosttyRuntime {
  fileprivate nonisolated static let parser = GhosttyParserThread()
  private static var instance: GhosttyRuntime?
  private static var isInitialized = false
  private static let logger = Logger(subsystem: "ai.omnigent", category: "terminal")

  /// The shared runtime, created on first use.
  ///
  /// - Throws: ``GhosttyError`` when libghostty cannot start or the configuration is invalid.
  public static func shared() throws(GhosttyError) -> GhosttyRuntime {
    if let instance { return instance }
    let runtime = try restoring(TerminalPreferences.load(over: TerminalAppearance.system()))
    instance = runtime
    return runtime
  }

  /// A stored override may become incompatible with a newer renderer. Leave it editable.
  static func restoring(_ appearance: TerminalAppearance) throws(GhosttyError) -> GhosttyRuntime {
    do {
      return unsafe try GhosttyRuntime(appearance: appearance)
    } catch {
      guard case .invalidConfiguration = error, !appearance.customConfig.isEmpty else {
        throw error
      }
      var fallback = appearance
      fallback.customConfig = ""
      let runtime = unsafe try GhosttyRuntime(appearance: fallback)
      runtime.skippedConfiguration = (appearance.customConfig, error.description)
      return runtime
    }
  }

  let app: ghostty_app_t
  private var config: ghostty_config_t
  /// The appearance every surface uses.
  public private(set) var appearance: TerminalAppearance
  /// Keep the rejected text available in Settings until a valid edit is applied.
  private(set) var skippedConfiguration: (text: String, warning: String)?
  private var surfaces: [ObjectIdentifier: WeakSurface] = [:]
  /// Builds the configuration for an appearance change. A test swaps it to model a refusal.
  var makeNextConfig: GhosttyConfigMaker = { appearance throws(GhosttyError) in
    unsafe try makeConfig(appearance)
  }

  private struct WeakSurface {
    weak var controller: TerminalSurfaceController?
  }

  init(
    appearance: TerminalAppearance,
    newApp: (UnsafePointer<ghostty_runtime_config_s>?, ghostty_config_t?) -> ghostty_app_t? = {
      unsafe ghostty_app_new($0, $1)
    }
  ) throws(GhosttyError) {
    try Self.initialize()
    let config = unsafe try Self.makeConfig(appearance)
    var runtime = unsafe ghostty_runtime_config_s()
    unsafe runtime.userdata = nil
    unsafe runtime.supports_selection_clipboard = false
    unsafe runtime.wakeup_cb = unsafe ghosttyWakeup
    unsafe runtime.action_cb = unsafe ghosttyAction
    unsafe runtime.read_clipboard_cb = unsafe ghosttyReadClipboard
    unsafe runtime.confirm_read_clipboard_cb = unsafe ghosttyConfirmReadClipboard
    unsafe runtime.write_clipboard_cb = unsafe ghosttyWriteClipboard
    unsafe runtime.close_surface_cb = unsafe ghosttyCloseSurface
    guard let app = unsafe newApp(&runtime, config) else {
      unsafe ghostty_config_free(config)
      throw .appCreationFailed
    }
    unsafe self.app = app
    unsafe self.config = config
    self.appearance = appearance
    unsafe ghostty_app_set_color_scheme(app, appearance.effectiveColorScheme.ghostty)
  }

  /// Starts libghostty, which every configuration call needs first.
  private static func initialize() throws(GhosttyError) {
    guard !isInitialized else { return }
    // libghostty parses argv only for `ghostty +action` CLI use; the embedder passes none.
    let status = unsafe ghostty_init(0, CommandLine.unsafeArgv)
    guard status == 0 else { throw .initFailed(code: status) }
    isInitialized = true
  }

  /// Builds and validates a finalized configuration.
  static func makeConfig(_ appearance: TerminalAppearance) throws(GhosttyError) -> ghostty_config_t
  {
    unsafe try makeConfig(
      text: GhosttyConfigText.base(appearance, systemFontFamily: TerminalFonts.systemFamily),
      overrides: appearance.customConfig)
  }

  /// Builds and validates a finalized configuration from config-file text.
  static func makeConfig(text: String, overrides: String = "") throws(GhosttyError)
    -> ghostty_config_t
  {
    let overrides = String(overrides.drop(while: { $0 == "\u{feff}" }))
    try GhosttyConfigText.validateOverrides(overrides)
    try initialize()
    guard let config = unsafe ghostty_config_new() else { throw .appCreationFailed }
    text.withCString { pointer in
      unsafe ghostty_config_load_string(config, pointer, UInt(text.utf8.count), "/omnigent")
    }
    // Parse separately so Ghostty's diagnostics refer to the user's line numbers.
    if !overrides.isEmpty {
      overrides.withCString { pointer in
        unsafe ghostty_config_load_string(
          config, pointer, UInt(overrides.utf8.count), "/terminal-settings")
      }
    }
    unsafe ghostty_config_finalize(config)
    let count = unsafe ghostty_config_diagnostics_count(config)
    if count > 0 {
      var messages: [String] = []
      for index in 0..<count {
        let diagnostic = unsafe ghostty_config_get_diagnostic(config, index)
        if let message = unsafe diagnostic.message {
          messages.append(unsafe String(cString: message))
        }
      }
      unsafe ghostty_config_free(config)
      throw .invalidConfiguration(messages)
    }
    return unsafe config
  }

  /// Checks that libghostty accepts the configuration for `appearance`.
  ///
  /// - Throws: ``GhosttyError/invalidConfiguration(_:)`` with Ghostty's messages.
  public static func validate(_ appearance: TerminalAppearance) throws(GhosttyError) {
    try initialize()
    let config = unsafe try makeConfig(appearance)
    unsafe ghostty_config_free(config)
  }

  /// Applies a new appearance to the runtime and every live surface.
  ///
  /// - Throws: ``GhosttyError/invalidConfiguration(_:)``; the old appearance stays in effect.
  public func update(appearance: TerminalAppearance) throws(GhosttyError) {
    try apply(appearance)
    skippedConfiguration = nil
  }

  /// A system appearance change leaves any rejected startup overrides available for repair.
  func followColorScheme(_ scheme: TerminalColorScheme) throws(GhosttyError) {
    guard scheme != appearance.colorScheme else { return }
    var next = appearance
    next.colorScheme = scheme
    try apply(next)
  }

  private func apply(_ appearance: TerminalAppearance) throws(GhosttyError) {
    guard appearance != self.appearance else { return }
    let next = unsafe try makeNextConfig(appearance)
    unsafe ghostty_app_update_config(app, next)
    unsafe ghostty_app_set_color_scheme(app, appearance.effectiveColorScheme.ghostty)
    for surface in surfaces.values.compactMap(\.controller) {
      unsafe surface.apply(config: next, colorScheme: appearance.effectiveColorScheme)
    }
    unsafe ghostty_config_free(config)
    unsafe config = next
    self.appearance = appearance
  }

  func register(_ controller: TerminalSurfaceController) {
    surfaces[ObjectIdentifier(controller)] = WeakSurface(controller: controller)
  }

  func unregister(_ controller: TerminalSurfaceController) {
    surfaces[ObjectIdentifier(controller)] = nil
  }

  /// A wakeup: ticks the shared runtime, or logs that none could start.
  static func tickAfterWakeup(from source: GhosttyRuntimeSource = shared) {
    do {
      try source().tick()
    } catch {
      log("wakeup without a runtime: \(error)")
    }
  }

  /// Runs libghostty's app-thread work. Called after every wakeup.
  func tick() {
    unsafe ghostty_app_tick(app)
  }

  /// Parses remote output for `surface`, draining libghostty's mailbox until it is done.
  func parse(_ surface: ghostty_surface_t, _ bytes: UnsafeBufferPointer<CChar>) {
    unsafe Self.parser.process(surface, bytes) { tick() }
  }

  /// The app gained or lost focus.
  public func setFocused(_ focused: Bool) {
    unsafe ghostty_app_set_focus(app, focused)
  }

  static func log(_ message: String) {
    logger.error("\(message, privacy: .public)")
  }
}

extension TerminalColorScheme {
  var ghostty: ghostty_color_scheme_e {
    self == .dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
  }
}

// MARK: - C callbacks
//
// libghostty calls these from its own threads (wakeup) or from the app thread, which is the
// main thread because only the main thread ticks the app. Each one re-establishes main-actor
// isolation before touching Swift state, and reports a callback on any other thread as an
// error instead of racing.

/// The surface controller registered as a surface's userdata.
private nonisolated func controller(
  fromUserdata userdata: UnsafeMutableRawPointer?
) -> TerminalSurfaceController? {
  guard let userdata = unsafe userdata else { return nil }
  return unsafe Unmanaged<TerminalSurfaceController>.fromOpaque(userdata).takeUnretainedValue()
}

private nonisolated func ghosttyWakeup(_: UnsafeMutableRawPointer?) {
  let mailbox = GhosttyRuntime.parser.mailbox
  guard mailbox.requestTick() else { return }
  Task { @MainActor in
    if mailbox.takeScheduledTick() { GhosttyRuntime.tickAfterWakeup() }
  }
}

private nonisolated func ghosttyAction(
  _: ghostty_app_t?, _ target: ghostty_target_s, _ action: ghostty_action_s
) -> Bool {
  guard Thread.isMainThread else {
    offMainThread("action_cb")
    return false
  }
  return MainActor.assumeIsolated {
    guard unsafe target.tag == GHOSTTY_TARGET_SURFACE,
      let surface = unsafe target.target.surface,
      let controller = unsafe controller(fromUserdata: ghostty_surface_userdata(surface))
    else { return false }
    return unsafe controller.handle(action: action)
  }
}

/// A pointer as a plain integer, so it can cross into a main-actor closure. The pointee is
/// owned by libghostty (a pending clipboard request) or by a live surface controller.
private nonisolated func address(_ pointer: UnsafeMutableRawPointer?) -> UInt {
  UInt(bitPattern: pointer)
}

private nonisolated func pointer(_ address: UInt) -> UnsafeMutableRawPointer? {
  unsafe UnsafeMutableRawPointer(bitPattern: address)
}

private nonisolated func offMainThread(_ callback: String) {
  Task { @MainActor in GhosttyRuntime.log("\(callback) was called off the main thread") }
}

nonisolated func ghosttyReadClipboard(
  _ userdata: UnsafeMutableRawPointer?, _ location: ghostty_clipboard_e,
  _ state: UnsafeMutableRawPointer?
) -> Bool {
  guard location == GHOSTTY_CLIPBOARD_STANDARD else { return false }
  guard Thread.isMainThread else {
    offMainThread("read_clipboard_cb")
    return false
  }
  let owner = unsafe address(userdata)
  let request = unsafe address(state)
  return MainActor.assumeIsolated {
    guard let controller = unsafe controller(fromUserdata: pointer(owner)) else { return false }
    unsafe controller.completePaste(state: pointer(request))
    return true
  }
}

nonisolated func ghosttyConfirmReadClipboard(
  _ userdata: UnsafeMutableRawPointer?, _ text: UnsafePointer<CChar>?,
  _ state: UnsafeMutableRawPointer?, _ request: ghostty_clipboard_request_e
) {
  guard Thread.isMainThread else {
    offMainThread("confirm_read_clipboard_cb")
    return
  }
  let owner = unsafe address(userdata)
  let pending = unsafe address(state)
  let content = unsafe text.map { unsafe String(cString: $0) } ?? ""
  let kind = request.rawValue
  MainActor.assumeIsolated {
    guard let controller = unsafe controller(fromUserdata: pointer(owner)) else { return }
    unsafe controller.confirmClipboard(
      content: content, state: pointer(pending), request: ghostty_clipboard_request_e(kind))
  }
}

nonisolated func ghosttyWriteClipboard(
  _ userdata: UnsafeMutableRawPointer?, _ location: ghostty_clipboard_e,
  _ contents: UnsafePointer<ghostty_clipboard_content_s>?, _ count: Int, _ confirm: Bool
) {
  guard location == GHOSTTY_CLIPBOARD_STANDARD, let contents = unsafe contents, count > 0 else {
    return
  }
  guard Thread.isMainThread else {
    offMainThread("write_clipboard_cb")
    return
  }
  var text: String?
  for index in 0..<count {
    let item = unsafe contents[index]
    guard let mime = unsafe item.mime, let data = unsafe item.data else { continue }
    if unsafe String(cString: mime) == "text/plain" {
      text = unsafe String(cString: data)
    }
  }
  guard let text else { return }
  let owner = unsafe address(userdata)
  MainActor.assumeIsolated {
    guard let controller = unsafe controller(fromUserdata: pointer(owner)) else { return }
    controller.copied(text: text, requiresConfirmation: confirm)
  }
}

// Embedded terminals follow their owner's lifetime.
nonisolated func ghosttyCloseSurface(_: UnsafeMutableRawPointer?, _: Bool) {}

// MARK: - Parser thread

/// Runs libghostty's parser for remote output on a thread of its own.
///
/// Parsing a sequence can post many messages to the app's mailbox, which holds 64. When it is
/// full the parser waits for a drain, and drains happen on the main thread, so parsing on the main
/// thread would hang for good on a program that changes its title or palette many times at once.
@safe nonisolated final class GhosttyParserThread: @unchecked Sendable {
  @unsafe private struct Output {
    let surface: ghostty_surface_t
    let bytes: UnsafePointer<CChar>?
    let count: UInt
  }

  private let started = DispatchSemaphore(value: 0)
  let mailbox = GhosttyParserMailbox()
  /// Only the main actor writes, before signaling the parser or after it reports completion.
  private var output: Output?

  init() {
    let thread = Thread { [self] in
      while true {
        started.wait()
        if let output = unsafe output {
          unsafe ghostty_surface_process_output(output.surface, output.bytes, output.count)
        }
        mailbox.finish()
      }
    }
    thread.name = "ai.omnigent.terminal.parser"
    thread.stackSize = 8 << 20
    // The main thread waits on this one, so it must not run at a lower priority.
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  /// Parses `bytes`, which stay valid as this returns only once parsing is done, calling `drain`
  /// meanwhile.
  @MainActor func process(
    _ surface: ghostty_surface_t, _ bytes: UnsafeBufferPointer<CChar>, drain: () -> Void
  ) {
    unsafe output = Output(surface: surface, bytes: bytes.baseAddress, count: UInt(bytes.count))
    started.signal()
    mailbox.waitForParser(drain: drain)
    unsafe output = nil
  }
}

/// One tick can drain many wakeups. While the main thread waits for the parser, it
/// must service those wakeups itself because a full mailbox blocks the parser.
nonisolated final class GhosttyParserMailbox: @unchecked Sendable {
  // The condition protects all three flags. Drains run unlocked and can request another tick.
  private let progress = NSCondition()
  private var finished = false
  private var needsTick = false
  private var scheduled = false

  /// Whether the caller needs to enqueue a main-actor tick.
  func requestTick() -> Bool {
    progress.withLock {
      guard !needsTick else { return false }
      needsTick = true
      progress.signal()
      guard !scheduled else { return false }
      scheduled = true
      return true
    }
  }

  /// A synchronous drain may already have handled this notification.
  @MainActor func takeScheduledTick() -> Bool {
    progress.withLock {
      scheduled = false
      defer { needsTick = false }
      return needsTick
    }
  }

  func finish() {
    progress.withLock {
      finished = true
      progress.signal()
    }
  }

  @MainActor func waitForParser(drain: () -> Void) {
    progress.lock()
    defer {
      finished = false
      progress.unlock()
    }
    while !finished {
      if !needsTick {
        // Keep the timeout as a fallback if the parser blocks without a wakeup.
        progress.wait(until: Date(timeIntervalSinceNow: 0.001))
        guard !finished else { break }
      }
      needsTick = false
      progress.unlock()
      drain()
      progress.lock()
    }
  }
}

// MARK: - Fonts

/// The system monospaced font, resolved to a family name libghostty's CoreText font discovery
/// can find.
enum TerminalFonts {
  /// The first installed family of: the platform's monospaced system font, SF Mono, Menlo.
  static let systemFamily: String? = {
    #if os(macOS)
      let system = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).familyName
    #else
      let system: String? = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular).familyName
    #endif
    let candidates = [system, "SF Mono", "Menlo"].compactMap(\.self)
    return candidates.first { isInstalled($0) }
  }()

  /// Whether CoreText resolves `family` to itself rather than a fallback. Hidden system
  /// families (names starting with `.`) are excluded: they resolve, but discovery by name does
  /// not find them.
  nonisolated static func isInstalled(_ family: String) -> Bool {
    guard !family.hasPrefix(".") else { return false }
    let font = CTFontCreateWithName(family as CFString, 13, nil)
    let resolved = CTFontCopyFamilyName(font) as String
    return resolved.caseInsensitiveCompare(family) == .orderedSame
  }

  /// Installed fixed-pitch families the platform can resolve by name.
  static func monospacedFamilies() -> [String] {
    #if os(macOS)
      let manager = NSFontManager.shared
      let names = manager.availableFontNames(with: .fixedPitchFontMask) ?? []
      let families = Set(names.compactMap { NSFont(name: $0, size: 13)?.familyName })
    #else
      let families = UIFont.familyNames.filter { family in
        UIFont.fontNames(forFamilyName: family).contains { name in
          UIFont(name: name, size: 13)?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
            == true
        }
      }
    #endif
    return families.filter { !$0.hasPrefix(".") }.sorted {
      $0.localizedStandardCompare($1) == .orderedAscending
    }
  }
}

extension TerminalAppearance {
  /// The default appearance for the current system: its light or dark mode, the system
  /// monospaced font at the platform's text size.
  public static func system() -> TerminalAppearance {
    #if os(macOS)
      let dark =
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      return TerminalAppearance(fontSize: 13, colorScheme: dark ? .dark : .light)
    #else
      let dark = UITraitCollection.current.userInterfaceStyle == .dark
      let body = UIFont.preferredFont(forTextStyle: .body).pointSize
      return TerminalAppearance(
        fontSize: (body * 0.8).rounded(), colorScheme: dark ? .dark : .light, optionAsAlt: false)
    #endif
  }
}

// MARK: - Output pacing

/// What the pacer reads about a surface's frames.
struct TerminalFrameProbe {
  /// Times libghostty's renderer has taken the terminal's state for a frame.
  var updatedFrames: @MainActor () -> Int
  /// Frames put on the layer. The layer's IOSurface alone can't tell: the renderer's ring of
  /// IOSurfaces brings each one back.
  var shownFrames: @MainActor () -> Int
  /// Whether the surface is in a window, where Core Animation shows its frames.
  var isInWindow: @MainActor () -> Bool
}

/// Holds remote output while a frame libghostty drew from earlier output has not reached the
/// layer yet.
///
/// On macOS libghostty draws on its own thread and hands each finished frame to the main thread
/// to put on the layer. While the main thread runs behind (a window busy laying out a streaming
/// chat), frames drawn meanwhile can't be shown, and the patched renderer skips them rather
/// than draw into an IOSurface on screen (DESIGN.md, "Output"). Changing the screen only once
/// the last frame is on the layer, and committed, makes a burst of output one frame instead.
@MainActor
final class TerminalOutputPacer {
  /// How often held output checks whether the frame reached the layer.
  static let pollInterval = Duration.milliseconds(2)
  /// The longest output is held: about two display refreshes. Output that changes nothing on
  /// screen (a title) draws no frame, and a frame the layer refuses (a size that no longer
  /// fits during a resize) never arrives.
  static let longestHold = Duration.milliseconds(34)

  private let probe: TerminalFrameProbe
  private let feed: @MainActor ([UInt8]) -> Void
  private let commit: @MainActor () -> Void
  /// Output waiting for the frame in flight.
  private(set) var pending: [UInt8] = []
  private var updatedAtFeed = 0
  private var shownAtFeed = 0
  /// The output so far left synchronized output on, so libghostty draws nothing from it yet.
  private var isSynchronizing = false
  private var waiter: Task<Void, Never>?

  /// - Parameters:
  ///   - probe: Reads the surface's frames.
  ///   - feed: Parses output into the surface.
  ///   - commit: Commits the layer changes made so far, so a frame put on the layer shows.
  init(
    probe: TerminalFrameProbe, feed: @escaping @MainActor ([UInt8]) -> Void,
    commit: @escaping @MainActor () -> Void
  ) {
    self.probe = probe
    self.feed = feed
    self.commit = commit
  }

  isolated deinit {
    waiter?.cancel()
  }

  /// Whether output can change the screen now: no frame is on its way to the layer. Output
  /// the renderer has not taken yet, or held in a synchronized update, joins the next frame.
  var canFeed: Bool {
    !probe.isInWindow() || isSynchronizing || probe.updatedFrames() == updatedAtFeed
      || probe.shownFrames() != shownAtFeed
  }

  /// Parses `bytes` now, or once the frame in flight is on the layer. Order is kept.
  func submit(_ bytes: [UInt8]) {
    guard !bytes.isEmpty else { return }
    if pending.isEmpty {
      pending = bytes
    } else {
      pending.append(contentsOf: bytes)
    }
    if waiter == nil, canFeed {
      flush()
    } else {
      waitForTheLayer()
    }
  }

  /// Parses everything held.
  func flush() {
    guard !pending.isEmpty else { return }
    let bytes = pending
    pending = []
    // A frame put on the layer since the last output is committed before the next is drawn.
    let shown = probe.shownFrames()
    if probe.isInWindow(), shown != shownAtFeed { commit() }
    updatedAtFeed = probe.updatedFrames()
    shownAtFeed = shown
    isSynchronizing = Self.leavesSynchronizedOutputOn(bytes, from: isSynchronizing)
    feed(bytes)
  }

  /// Wait for held output at a batch boundary so replay chunks do not accumulate again.
  var pendingFrame: Task<Void, Never>? { pending.isEmpty ? nil : waiter }

  /// Whether synchronized output (DEC mode 2026) is on after `bytes`, given that it was
  /// `isOn` before them. A reset (RIS) turns it off. A mode change split across two outputs,
  /// or set together with other modes, is not seen; output then waits as for any frame.
  static func leavesSynchronizedOutputOn(_ bytes: [UInt8], from isOn: Bool) -> Bool {
    let mode = Array("[?2026".utf8)
    var state = isOn
    var start = bytes.startIndex
    while let escape = bytes[start...].firstIndex(of: 0x1B) {
      let rest = bytes[(escape + 1)...]
      if rest.first == UInt8(ascii: "c") {
        state = false
      } else if rest.starts(with: mode), let final = rest.dropFirst(mode.count).first {
        if final == UInt8(ascii: "h") { state = true }
        if final == UInt8(ascii: "l") { state = false }
      }
      start = escape + 1
    }
    return state
  }

  private func waitForTheLayer() {
    guard waiter == nil else { return }
    let deadline = ContinuousClock.now + Self.longestHold
    waiter = Task { [weak self] in
      while self?.isHolding(until: deadline) == true {
        do {
          try await Task.sleep(for: Self.pollInterval)
        } catch {
          // Cancelled: the surface is going away and its output with it.
          return
        }
      }
      self?.endWait()
    }
  }

  private func isHolding(until deadline: ContinuousClock.Instant) -> Bool {
    !canFeed && ContinuousClock.now < deadline
  }

  private func endWait() {
    waiter = nil
    flush()
  }
}
