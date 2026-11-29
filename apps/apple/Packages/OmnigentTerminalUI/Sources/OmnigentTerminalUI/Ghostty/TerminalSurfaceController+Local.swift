#if os(macOS)
  import Foundation
  import OSLog
  import OmnigentGhosttyKit

  /// Events from a command running on a local terminal surface.
  public enum LocalTerminalEvent {
    /// The command changed the terminal title.
    case title(String)
    /// The shell exited. A missing status means it ended before reporting a result.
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
