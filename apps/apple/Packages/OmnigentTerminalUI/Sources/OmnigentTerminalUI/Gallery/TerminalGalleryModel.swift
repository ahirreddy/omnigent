import Foundation
import Observation

/// The gallery's fake connections and their surfaces, created once.
@MainActor
@Observable
final class TerminalGalleryModel {
  let echoConnection = EchoTerminalConnection()
  let harnessConnection = EchoTerminalConnection(prompt: "$ ", banner: "harness")
  // Every surface is created exactly once, here. A connection's output stream has a single
  // consumer, so a second controller for the same connection would steal its bytes.
  @ObservationIgnored private(set) var echo: Result<TerminalSurfaceController, GhosttyError>
  @ObservationIgnored private(set) var harness: Result<TerminalSurfaceController, GhosttyError>
  @ObservationIgnored private(set) var recorded: Result<TerminalSurfaceController, GhosttyError>
  @ObservationIgnored private(set) var states:
    [(String, Result<TerminalSurfaceController, GhosttyError>)]

  init() {
    echo = .failure(.surfaceCreationFailed)
    harness = .failure(.surfaceCreationFailed)
    recorded = .failure(.surfaceCreationFailed)
    states = []
    echo = make(echoConnection)
    harness = makeHarness()
    recorded = makeRecorded()
    states = makeStates()
    for item in listItems { listControllers[item.id] = makeListController(for: item) }
  }

  var listItems: [TerminalListItem] = [
    TerminalListItem(
      id: "terminal_claude_main", title: "claude · main", status: .active, isAgentTerminal: true),
    TerminalListItem(
      id: "terminal_zsh_u-4f2k9q", title: "zsh · u-4f2k9q", status: .idle, isAgentTerminal: false),
    TerminalListItem(
      id: "terminal_bash_u-0c1d2e", title: "bash · u-0c1d2e", status: .exited,
      isAgentTerminal: false),
  ]
  var listSelection: TerminalListItem.ID? = "terminal_zsh_u-4f2k9q"
  @ObservationIgnored private var listControllers:
    [String: Result<TerminalSurfaceController, GhosttyError>] =
      [:]

  func listController(for id: String) -> Result<TerminalSurfaceController, GhosttyError> {
    listControllers[id] ?? .failure(.surfaceCreationFailed)
  }

  private func makeListController(for item: TerminalListItem) -> Result<
    TerminalSurfaceController, GhosttyError
  > {
    let connection = EchoTerminalConnection(
      prompt: "\(item.title.split(separator: " ").first ?? "sh")$ ",
      banner: "Attached to \(item.title)")
    let controller = make(connection)
    if item.status == .exited { connection.simulateExit() }
    return controller
  }

  func create(_ shell: String) {
    let digits = String(UInt64.random(in: 0..<2_176_782_336), radix: 36)
    let key = "u-" + String(repeating: "0", count: max(0, 6 - digits.count)) + digits
    let item = TerminalListItem(
      id: "terminal_\(shell)_\(key)", title: "\(shell) · \(key)", status: .idle,
      isAgentTerminal: false)
    listItems.append(item)
    listControllers[item.id] = makeListController(for: item)
    listSelection = item.id
  }

  func close(_ id: String) {
    listItems.removeAll { $0.id == id }
    listControllers[id] = nil
    if listSelection == id { listSelection = listItems.first?.id }
  }

  private func make(_ connection: any TerminalConnection) -> Result<
    TerminalSurfaceController, GhosttyError
  > {
    do {
      return .success(try TerminalSurfaceController(connection: connection))
    } catch {
      return .failure(error)
    }
  }

  private func makeHarness() -> Result<TerminalSurfaceController, GhosttyError> {
    let result = make(harnessConnection)
    guard case .success(let controller) = result else { return result }
    let connection = harnessConnection
    // Draw the full-screen demo once the view has laid out, at the real grid size, as a TUI
    // redraws on its first resize.
    Task { [weak controller] in
      while controller != nil, controller?.gridSize == nil {
        do {
          try await Task.sleep(for: .milliseconds(50))
        } catch {
          return
        }
      }
      guard let controller else { return }
      let grid = controller.gridSize
      connection.emit(
        Array(
          TerminalDemoContent.harnessTUI(columns: grid?.columns ?? 80, rows: grid?.rows ?? 24)
            .utf8))
    }
    return result
  }

  private func makeRecorded() -> Result<TerminalSurfaceController, GhosttyError> {
    do {
      return make(try ReplayTerminalConnection.recordedReplTUI())
    } catch {
      return .failure(.invalidConfiguration(["\(error)"]))
    }
  }

  private func makeStates() -> [(String, Result<TerminalSurfaceController, GhosttyError>)] {
    let reconnecting = EchoTerminalConnection()
    let ended = EchoTerminalConnection()
    let failed = EchoTerminalConnection()
    let viewer = EchoTerminalConnection(readOnly: true)
    let results = [
      ("Reconnecting", make(reconnecting)),
      ("Terminal ended", make(ended)),
      ("Sign-in required", make(failed)),
      ("Read-only viewer", make(viewer)),
    ]
    reconnecting.simulateDrop()
    ended.simulateExit()
    failed.simulateFailure(
      TerminalFailure(
        message: "Sign in again to attach to this terminal: the server answered HTTP 401",
        requiresSignIn: true))
    viewer.emit(Array("\r\nOnly the session owner can type here.\r\n".utf8))
    return results
  }
}
