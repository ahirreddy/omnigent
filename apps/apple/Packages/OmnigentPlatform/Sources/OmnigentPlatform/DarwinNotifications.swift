#if DEBUG
  import Dispatch
  import Foundation
  import OSLog
  #if os(macOS)
    public import AppKit
  #else
    public import UIKit
  #endif
  import notify

  /// Darwin notifications that another process posts (`notifyutil -p <name>`).
  @MainActor
  public enum DarwinNotifications {
    /// Calls `handler` on the main thread each time `name` is posted.
    @discardableResult
    public static func observe(_ name: String, _ handler: @escaping @MainActor () -> Void) -> Int32
    {
      var token: Int32 = 0
      let status = unsafe notify_register_dispatch(name, &token, .main) { _ in
        MainActor.assumeIsolated { handler() }
      }
      precondition(
        status == NOTIFY_STATUS_OK, "notify_register_dispatch(\(name)) failed: \(status)")
      return token
    }

    /// Stops a registration.
    public static func cancel(_ token: Int32) {
      notify_cancel(token)
    }
  }

  /// Non-interactive observer tied to the lifetime of a visible measurement target.
  @MainActor public final class PerformanceHooks: NativeView {
    private let names: [String]
    private let action: @MainActor (String) -> Void
    private var tokens: [Int32] = []

    /// Subscribe to the named performance signals while attached to a window.
    public init(_ names: [String], action: @escaping @MainActor (String) -> Void) {
      self.names = names
      self.action = action
      super.init(frame: .zero)
      #if os(iOS)
        isUserInteractionEnabled = false
      #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit { cancel() }

    #if os(macOS)
      public override func hitTest(_ point: NSPoint) -> NSView? { nil }
      public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        update(attached: unsafe window != nil)
      }
    #else
      public override func didMoveToWindow() {
        super.didMoveToWindow()
        update(attached: window != nil)
      }
    #endif

    private func update(attached: Bool) {
      cancel()
      guard attached else { return }
      tokens = names.map { name in
        DarwinNotifications.observe("ai.omnigent.perf.\(name)") { [weak self] in
          self?.action(name)
        }
      }
    }

    private func cancel() {
      tokens.forEach(DarwinNotifications.cancel)
      tokens.removeAll()
    }
  }

  @MainActor
  final class PerfCommandFile {
    private static let logger = Logger(subsystem: FrameMonitor.subsystem, category: "commands")
    private let file = FileManager.default.temporaryDirectory.appending(path: "perf-command")
    private var lastSequence: Int?
    private var timer: Timer?

    func start() {
      timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.check() }
      }
    }

    private func check() {
      let text: String
      do {
        text = try String(contentsOf: file, encoding: .utf8)
      } catch CocoaError.fileReadNoSuchFile {
        return
      } catch {
        Self.logger.error(
          "Reading the command file: \(error.localizedDescription, privacy: .public)")
        return
      }
      let commands = Self.commands(in: text)
      guard let newest = commands.map(\.sequence).max() else { return }
      defer { lastSequence = newest }
      // Commands left from an earlier launch are not for this one.
      if lastSequence == nil, let modified = Self.modified(file),
        modified < Date().addingTimeInterval(-2)
      {
        return
      }
      for command in commands where command.sequence > (lastSequence ?? 0) {
        unsafe notify_post("ai.omnigent.perf.\(command.name)")
      }
    }

    static func commands(in text: String) -> [(sequence: Int, name: String)] {
      text.split(whereSeparator: \.isNewline).compactMap { line in
        let parts = line.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let sequence = Int(parts[0]) else { return nil }
        let name = String(parts[1]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : (sequence, name)
      }
    }

    static func modified(_ file: URL) -> Date? {
      do {
        return try file.resourceValues(forKeys: [.contentModificationDateKey])
          .contentModificationDate
      } catch {
        logger.error(
          "Reading the command file's date: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }
#endif
