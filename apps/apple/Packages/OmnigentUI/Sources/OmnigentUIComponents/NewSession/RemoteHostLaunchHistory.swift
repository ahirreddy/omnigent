import CryptoKit
public import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// An operation on a specific provider instance.
public enum RemoteHostOperation: Codable, Equatable, Sendable {
  /// Start an instance of this type and connect Omni.
  case launch(String)
  /// Restart the instance, preserving its known type when available.
  case restart(String?)
  /// Apply a provider extension period.
  case extend(String)
  /// Stop the provider machine gracefully.
  case stop
  /// Start the existing machine using its configured flavor, then connect Omni.
  case start(String?)
  /// Start the machine without registering Omni.
  case powerOn(String?)
  /// Keep a loopback-only SSH port forward open while Omni is running.
  case forward(local: UInt16, remote: UInt16, reverse: Bool)
  /// Connect Omni to an already running machine.
  case connect
  /// Run one installed provider tool.
  case tool(id: String, title: String)

  var label: String {
    switch self {
    case .launch: "Launch"
    case .restart: "Restart"
    case .extend: "Extend"
    case .start: "Start and connect"
    case .powerOn: "Start"
    case .forward: "Forward port"
    case .connect: "Connect Omni"
    case .stop: "Stop"
    case .tool(_, let title): title
    }
  }

  var instanceType: String? {
    switch self {
    case .launch(let size): size
    case .start(let size), .powerOn(let size), .restart(let size): size
    default: nil
    }
  }

  var detail: String? {
    switch self {
    case .launch(let size), .extend(let size): size
    case .restart(let size), .powerOn(let size), .start(let size): size
    case .forward(let local, let remote, let reverse):
      reverse ? "Host \(remote) → Mac \(local)" : "Mac \(local) → host \(remote)"
    case .stop, .tool, .connect: nil
    }
  }
}

/// Metadata reported by the local CLI terminal.
public enum RemoteHostEvent: Sendable {
  /// SSH reached this hostname.
  case hostname(String)
  /// The local command finished with this exit status.
  case exited(UInt32?)
}

struct RemoteHostRecord: Identifiable, Codable {
  let id: UUID
  let serverKey: String
  let provider: String
  let name: String
  let operation: RemoteHostOperation
  let date: Date
  var hostname: String?
  var exitCode: UInt32?
  var couldNotStart = false

  var displayName: String { name.isEmpty ? "Default instance" : name }

  func status(active: Bool) -> String {
    if couldNotStart { return "Couldn’t start" }
    if let exitCode { return exitCode == 0 ? "Completed" : "Failed (exit \(exitCode))" }
    if active { return hostname == nil ? "In progress" : "SSH connected" }
    return "Terminal ended"
  }
}

/// A command's terminal can be attached to one sheet at a time.
@Observable final class RemoteHostTerminal: Identifiable {
  let id: UUID
  let content: NativeView
  var presentedBy: UUID?

  init(id: UUID, content: NativeView) {
    self.id = id
    self.content = content
  }
}

/// Local history and the processes that must survive dismissing a host manager.
@Observable public final class RemoteHostLaunchHistory {
  /// Shared across the Mac app's server windows.
  public static let shared = RemoteHostLaunchHistory()
  private let defaults: UserDefaults
  private let key = "omnigent.remoteHostOperations.v1"
  private var records: [RemoteHostRecord] = []
  private(set) var terminals: [UUID: RemoteHostTerminal] = [:]
  private(set) var storageError: String?

  /// Reads previously recorded operations from this preferences store.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let data = defaults.data(forKey: key) {
      do { records = try PropertyListDecoder().decode([RemoteHostRecord].self, from: data) } catch {
        storageError = "Couldn’t read host history. \(error.localizedDescription)"
      }
    }
  }

  func records(for server: URL) -> [RemoteHostRecord] {
    let key = Self.serverKey(server)
    return records.filter { $0.serverKey == key }
  }

  func start(
    _ operation: RemoteHostOperation, name: String, server: URL, provider: RemoteHostProvider
  ) throws -> RemoteHostTerminal {
    if records.contains(where: { record in
      guard record.provider == provider.name, record.name == name,
        record.exitCode == nil, terminals[record.id] != nil
      else { return false }
      switch (record.operation, operation) {
      case (
        .forward(let local, let remote, let reverse),
        .forward(let otherLocal, let otherRemote, let otherReverse)
      ):
        return reverse == otherReverse && (reverse ? remote == otherRemote : local == otherLocal)
      case (.forward, _), (_, .forward), (.tool, _), (_, .tool): return false
      case (.extend, .extend): return true
      case (.extend, _), (_, .extend): return false
      default: return record.hostname == nil
      }
    }) {
      throw BusyInstance()
    }
    let record = RemoteHostRecord(
      id: UUID(), serverKey: Self.serverKey(server), provider: provider.name,
      name: name, operation: operation, date: .now)
    records.insert(record, at: 0)
    save()
    do {
      let view = try provider.run(operation, name, server) { [weak self] event in
        self?.received(event, id: record.id)
      }
      let terminal = RemoteHostTerminal(id: record.id, content: view)
      if records.first(where: { $0.id == record.id })?.exitCode == nil {
        terminals[record.id] = terminal
      }
      return terminal
    } catch {
      if let index = records.firstIndex(where: { $0.id == record.id }) {
        records[index].couldNotStart = true
        save()
      }
      throw error
    }
  }

  func end(_ id: UUID) { terminals.removeValue(forKey: id) }

  private func received(_ event: RemoteHostEvent, id: UUID) {
    guard let index = records.firstIndex(where: { $0.id == id }) else { return }
    switch event {
    case .hostname(let value): records[index].hostname = value
    case .exited(let code):
      records[index].exitCode = code
      // Ghostty must return from the callback before its last owner frees the surface.
      Task { @MainActor in self.end(id) }
    }
    save()
  }

  private struct BusyInstance: LocalizedError {
    var errorDescription: String? { "An operation is already in progress on this instance." }
  }

  private func save() {
    guard storageError == nil else { return }
    do { defaults.set(try PropertyListEncoder().encode(records), forKey: key) } catch {
      storageError = "Couldn’t save host history. \(error.localizedDescription)"
    }
  }

  private static func serverKey(_ server: URL) -> String {
    // The complete endpoint distinguishes workspaces. Keep query values out of preferences.
    Data(SHA256.hash(data: Data(server.absoluteString.utf8))).base64EncodedString()
  }
}
