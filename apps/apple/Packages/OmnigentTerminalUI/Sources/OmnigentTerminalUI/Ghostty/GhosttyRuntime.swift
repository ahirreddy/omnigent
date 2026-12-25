// Process-wide libghostty runtime and C callbacks. Adapted from Ghostty's Ghostty.App.swift
// (MIT License, Mitchell Hashimoto / Ghostty contributors). See THIRD_PARTY_NOTICES.md.

import CoreText
import Foundation
import OSLog
import OmnigentGhosttyKit
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Why libghostty could not start or create a surface.
public enum GhosttyError: Error, Hashable, Sendable, CustomStringConvertible {
  case initFailed(code: Int32)
  case appCreationFailed
  case surfaceCreationFailed
  case invalidConfiguration([String])
  /// A readable description.
  public var description: String {
    switch self {
    case .initFailed(let code): "The terminal renderer failed to start (code \(code))."
    case .appCreationFailed: "The terminal renderer could not create its runtime."
    case .surfaceCreationFailed: "The terminal renderer could not create a terminal surface."
    case .invalidConfiguration(let msgs):
      "The terminal configuration is invalid: " + msgs.joined(separator: "; ")
    }
  }
}

typealias GhosttyRuntimeSource = @MainActor () throws(GhosttyError) -> GhosttyRuntime
typealias GhosttyConfigMaker =
  @MainActor (TerminalAppearance) throws(GhosttyError) -> ghostty_config_t

/// The process-wide libghostty runtime.
@MainActor
@safe
public final class GhosttyRuntime {
  fileprivate nonisolated static let parser = GhosttyParserThread()
  private static var instance: GhosttyRuntime?
  private static var isInitialized = false
  private static let logger = Logger(subsystem: "ai.omnigent", category: "terminal")
  /// The shared runtime, created on first use.
  public static func shared() throws(GhosttyError) -> GhosttyRuntime {
    if let instance { return instance }
    let runtime = try restoring(TerminalPreferences.load(over: .system()))
    instance = runtime
    return runtime
  }
  static func restoring(_ appearance: TerminalAppearance) throws(GhosttyError) -> GhosttyRuntime {
    do { return unsafe try Self(appearance: appearance) } catch {
      guard case .invalidConfiguration = error, !appearance.customConfig.isEmpty else {
        throw error
      }
      var fallback = appearance
      fallback.customConfig = ""
      let runtime = unsafe try Self(appearance: fallback)
      runtime.skippedConfiguration = (appearance.customConfig, error.description)
      return runtime
    }
  }
  let app: ghostty_app_t
  private var config: ghostty_config_t
  /// The appearance every surface uses.
  public private(set) var appearance: TerminalAppearance
  private(set) var skippedConfiguration: (text: String, warning: String)?
  private var surfaces: [ObjectIdentifier: WeakSurface] = [:]
  var makeNextConfig: GhosttyConfigMaker = { unsafe try makeConfig($0) }
  private struct WeakSurface { weak var controller: TerminalSurfaceController? }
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
  private static func initialize() throws(GhosttyError) {
    guard !isInitialized else { return }
    let status = unsafe ghostty_init(0, CommandLine.unsafeArgv)
    guard status == 0 else { throw .initFailed(code: status) }
    isInitialized = true
  }
  static func makeConfig(_ appearance: TerminalAppearance) throws(GhosttyError) -> ghostty_config_t
  {
    unsafe try makeConfig(
      text: GhosttyConfigText.base(appearance, systemFontFamily: TerminalFonts.systemFamily),
      overrides: appearance.customConfig)
  }
  static func makeConfig(text: String, overrides: String = "") throws(GhosttyError)
    -> ghostty_config_t
  {
    let overrides = String(overrides.drop(while: { $0 == "\u{feff}" }))
    try GhosttyConfigText.validateOverrides(overrides)
    try initialize()
    guard let cfg = unsafe ghostty_config_new() else { throw .appCreationFailed }
    func load(_ src: String, _ path: String) {
      src.withCString { unsafe ghostty_config_load_string(cfg, $0, UInt(src.utf8.count), path) }
    }
    load(text, "/omnigent")
    // Parse separately so Ghostty diagnostics match the user's line numbers.
    if !overrides.isEmpty { load(overrides, "/terminal-settings") }
    unsafe ghostty_config_finalize(cfg)
    let count = unsafe ghostty_config_diagnostics_count(cfg)
    if count > 0 {
      let messages = (0..<count).compactMap { idx -> String? in
        unsafe ghostty_config_get_diagnostic(cfg, idx).message.map { unsafe String(cString: $0) }
      }
      unsafe ghostty_config_free(cfg)
      throw .invalidConfiguration(messages)
    }
    return unsafe cfg
  }
  /// Checks that libghostty accepts the configuration for `appearance`.
  public static func validate(_ appearance: TerminalAppearance) throws(GhosttyError) {
    try initialize()
    let cfg = unsafe try makeConfig(appearance)
    unsafe ghostty_config_free(cfg)
  }
  /// Applies a new appearance to the runtime and every live surface.
  public func update(appearance: TerminalAppearance) throws(GhosttyError) {
    try apply(appearance)
    skippedConfiguration = nil
  }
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
  func register(_ ctl: TerminalSurfaceController) {
    surfaces[ObjectIdentifier(ctl)] = WeakSurface(controller: ctl)
  }
  func unregister(_ ctl: TerminalSurfaceController) { surfaces[ObjectIdentifier(ctl)] = nil }
  static func tickAfterWakeup(from source: GhosttyRuntimeSource = shared) {
    do { try source().tick() } catch { log("wakeup without a runtime: \(error)") }
  }
  func tick() { unsafe ghostty_app_tick(app) }
  func parse(_ surface: ghostty_surface_t, _ bytes: UnsafeBufferPointer<CChar>) {
    unsafe Self.parser.process(surface, bytes) { tick() }
  }
  /// The app gained or lost focus.
  public func setFocused(_ focused: Bool) { unsafe ghostty_app_set_focus(app, focused) }
  static func log(_ message: String) { logger.error("\(message, privacy: .public)") }
}

extension TerminalColorScheme {
  var ghostty: ghostty_color_scheme_e {
    self == .dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT
  }
}

// libghostty invokes these from wakeup or app threads; each enforces main-thread isolation.
private nonisolated func controller(
  fromUserdata userdata: UnsafeMutableRawPointer?
) -> TerminalSurfaceController? {
  guard let raw = unsafe userdata else { return nil }
  return unsafe Unmanaged<TerminalSurfaceController>.fromOpaque(raw).takeUnretainedValue()
}
private nonisolated func address(_ raw: UnsafeMutableRawPointer?) -> UInt { UInt(bitPattern: raw) }
private nonisolated func pointer(_ addr: UInt) -> UnsafeMutableRawPointer? {
  unsafe UnsafeMutableRawPointer(bitPattern: addr)
}
private nonisolated func requireMain(_ callback: String) -> Bool {
  if Thread.isMainThread { return true }
  Task { @MainActor in GhosttyRuntime.log("\(callback) was called off the main thread") }
  return false
}
private nonisolated func withMainController<Value: Sendable>(
  owner: UInt, fallback: Value, _ body: @MainActor (TerminalSurfaceController) -> Value
) -> Value {
  MainActor.assumeIsolated {
    guard let target = unsafe controller(fromUserdata: pointer(owner)) else { return fallback }
    return body(target)
  }
}
private nonisolated func ghosttyWakeup(_: UnsafeMutableRawPointer?) {
  let mailbox = GhosttyRuntime.parser.mailbox
  guard mailbox.requestTick() else { return }
  Task { @MainActor in if mailbox.takeScheduledTick() { GhosttyRuntime.tickAfterWakeup() } }
}
private nonisolated func ghosttyAction(
  _: ghostty_app_t?, _ target: ghostty_target_s, _ action: ghostty_action_s
) -> Bool {
  guard requireMain("action_cb") else { return false }
  return MainActor.assumeIsolated {
    guard unsafe target.tag == GHOSTTY_TARGET_SURFACE, let surf = unsafe target.target.surface,
      let owner = unsafe controller(fromUserdata: ghostty_surface_userdata(surf))
    else { return false }
    return unsafe owner.handle(action: action)
  }
}
nonisolated func ghosttyReadClipboard(
  _ userdata: UnsafeMutableRawPointer?, _ location: ghostty_clipboard_e,
  _ state: UnsafeMutableRawPointer?
) -> Bool {
  guard location == GHOSTTY_CLIPBOARD_STANDARD, requireMain("read_clipboard_cb") else {
    return false
  }
  let request = unsafe address(state)
  return withMainController(owner: unsafe address(userdata), fallback: false) {
    unsafe $0.completePaste(state: pointer(request))
    return true
  }
}
nonisolated func ghosttyConfirmReadClipboard(
  _ userdata: UnsafeMutableRawPointer?, _ text: UnsafePointer<CChar>?,
  _ state: UnsafeMutableRawPointer?, _ request: ghostty_clipboard_request_e
) {
  guard requireMain("confirm_read_clipboard_cb") else { return }
  let content = unsafe text.map { unsafe String(cString: $0) } ?? ""
  let pending = unsafe address(state)
  let kind = request.rawValue
  withMainController(owner: unsafe address(userdata), fallback: ()) {
    unsafe $0.confirmClipboard(
      content: content, state: pointer(pending), request: ghostty_clipboard_request_e(kind))
  }
}
nonisolated func ghosttyWriteClipboard(
  _ userdata: UnsafeMutableRawPointer?, _ location: ghostty_clipboard_e,
  _ contents: UnsafePointer<ghostty_clipboard_content_s>?, _ count: Int, _ confirm: Bool
) {
  guard location == GHOSTTY_CLIPBOARD_STANDARD, let contents = unsafe contents, count > 0,
    requireMain("write_clipboard_cb")
  else { return }
  var text: String?
  for index in 0..<count {
    let item = unsafe contents[index]
    if let mime = unsafe item.mime, let data = unsafe item.data,
      unsafe String(cString: mime) == "text/plain"
    {
      text = unsafe String(cString: data)
    }
  }
  guard let text else { return }
  withMainController(owner: unsafe address(userdata), fallback: ()) {
    $0.copied(text: text, requiresConfirmation: confirm)
  }
}
nonisolated func ghosttyCloseSurface(_: UnsafeMutableRawPointer?, _: Bool) {}

@safe nonisolated final class GhosttyParserThread: @unchecked Sendable {
  @unsafe private struct Output {
    let surface: ghostty_surface_t
    let bytes: UnsafePointer<CChar>?
    let count: UInt
  }
  private let started = DispatchSemaphore(value: 0)
  let mailbox = GhosttyParserMailbox()
  private var output: Output?
  init() {
    let thread = Thread { [self] in
      while true {
        started.wait()
        if let out = unsafe output {
          unsafe ghostty_surface_process_output(out.surface, out.bytes, out.count)
        }
        mailbox.finish()
      }
    }
    thread.name = "ai.omnigent.terminal.parser"
    thread.stackSize = 8 << 20
    thread.qualityOfService = .userInteractive  // Main thread waits on this parser thread.
    thread.start()
  }
  @MainActor func process(
    _ surface: ghostty_surface_t, _ bytes: UnsafeBufferPointer<CChar>, drain: () -> Void
  ) {
    unsafe output = Output(surface: surface, bytes: bytes.baseAddress, count: UInt(bytes.count))
    started.signal()
    mailbox.waitForParser(drain: drain)
    unsafe output = nil
  }
}

nonisolated final class GhosttyParserMailbox: @unchecked Sendable {
  // Condition protects all three flags; drains run unlocked and may request another tick.
  private let progress = NSCondition()
  private var finished = false
  private var needsTick = false
  private var scheduled = false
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

enum TerminalFonts {
  static let systemFamily: String? = [
    NativeFont.monospaced(size: 13).familyName, "SF Mono", "Menlo",
  ].compactMap(\.self).first { isInstalled($0) }
  nonisolated static func isInstalled(_ family: String) -> Bool {
    guard !family.hasPrefix(".") else { return false }
    let resolved = CTFontCopyFamilyName(CTFontCreateWithName(family as CFString, 13, nil)) as String
    return resolved.caseInsensitiveCompare(family) == .orderedSame
  }
  static func monospacedFamilies() -> [String] {
    #if os(macOS)
      let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
      let families = Set(names.compactMap { NSFont(name: $0, size: 13)?.familyName })
    #else
      let families = UIFont.familyNames.filter { family in
        UIFont.fontNames(forFamilyName: family).contains {
          UIFont(name: $0, size: 13)?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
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
  /// The default appearance for the current system.
  public static func system() -> TerminalAppearance {
    #if os(macOS)
      let dark =
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      return TerminalAppearance(fontSize: 13, colorScheme: dark ? .dark : .light)
    #else
      let dark = UITraitCollection.current.userInterfaceStyle == .dark
      let size = (UIFont.preferredFont(forTextStyle: .body).pointSize * 0.8).rounded()
      return TerminalAppearance(
        fontSize: size, colorScheme: dark ? .dark : .light, optionAsAlt: false)
    #endif
  }
}

struct TerminalFrameProbe {
  var updatedFrames: @MainActor () -> Int
  var shownFrames: @MainActor () -> Int
  var isInWindow: @MainActor () -> Bool
}

@MainActor
final class TerminalOutputPacer {
  static let pollInterval = Duration.milliseconds(2)
  static let longestHold = Duration.milliseconds(34)
  private let probe: TerminalFrameProbe
  private let feed: @MainActor ([UInt8]) -> Void
  private let commit: @MainActor () -> Void
  private(set) var pending: [UInt8] = []
  private var updatedAtFeed = 0
  private var shownAtFeed = 0
  private var isSynchronizing = false
  private var waiter: Task<Void, Never>?
  init(
    probe: TerminalFrameProbe, feed: @escaping @MainActor ([UInt8]) -> Void,
    commit: @escaping @MainActor () -> Void
  ) {
    self.probe = probe
    self.feed = feed
    self.commit = commit
  }
  isolated deinit { waiter?.cancel() }
  var canFeed: Bool {
    !probe.isInWindow() || isSynchronizing || probe.updatedFrames() == updatedAtFeed
      || probe.shownFrames() != shownAtFeed
  }
  var pendingFrame: Task<Void, Never>? { pending.isEmpty ? nil : waiter }
  func submit(_ bytes: [UInt8]) {
    guard !bytes.isEmpty else { return }
    if pending.isEmpty { pending = bytes } else { pending.append(contentsOf: bytes) }
    if waiter == nil, canFeed { flush() } else { waitForTheLayer() }
  }
  func flush() {
    guard !pending.isEmpty else { return }
    let bytes = pending
    pending = []
    let shown = probe.shownFrames()
    if probe.isInWindow(), shown != shownAtFeed { commit() }
    updatedAtFeed = probe.updatedFrames()
    shownAtFeed = shown
    isSynchronizing = Self.leavesSynchronizedOutputOn(bytes, from: isSynchronizing)
    feed(bytes)
  }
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
      while !(self?.canFeed ?? true), ContinuousClock.now < deadline {
        do { try await Task.sleep(for: Self.pollInterval) } catch { return }
      }
      self?.waiter = nil
      self?.flush()
    }
  }
}
