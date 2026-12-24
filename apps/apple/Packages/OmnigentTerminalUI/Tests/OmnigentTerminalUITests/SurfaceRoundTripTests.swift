import Foundation
import Testing

@testable import OmnigentTerminalUI

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#else
  import UIKit
#endif

@MainActor
struct SurfaceHost {
  let controller: TerminalSurfaceController
  #if os(macOS)
    let window: NSWindow
  #else
    let window: UIView
  #endif

  init(controller: TerminalSurfaceController, width: CGFloat, height: CGFloat) throws {
    self.controller = controller
    let frame = CGRect(x: 0, y: 0, width: width, height: height)
    #if os(macOS)
      _ = NSApplication.shared
      window = NSWindow(
        contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
      window.contentView = controller.view
      controller.view.frame = frame
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(controller.view)
    #else
      window = UIView(frame: frame)
      window.addSubview(controller.view)
      controller.view.frame = frame
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
    #endif
  }
}

@MainActor
func eventually(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
  let clock = ContinuousClock()
  let deadline = clock.now + timeout
  while clock.now < deadline {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(20))
  }
  return condition()
}

@Suite("Ghostty surface over a remote connection", .serialized)
struct SurfaceRoundTripTests {
  #if os(macOS)
    @Test("a local launch owns an interactive PTY and renders answers to its prompts")
    func localLaunchPrompt() async throws {
      var exitCode: UInt32?
      var title: String?
      let controller = try TerminalSurfaceController(
        localScript: """
          test -t 0 && test -t 1 && test -r /dev/tty || exit 1
          echo 'Select region'
          read -r region </dev/tty
          echo "Selected: $region"
          printf '\\033]2;remote-machine\\007'
          exit 7
          """
      ) { event in
        switch event {
        case .title(let value): title = value
        case .exited(let code): exitCode = code
        }
      }
      let host = try SurfaceHost(controller: controller, width: 640, height: 360)
      host.window.isReleasedWhenClosed = false
      defer { host.window.close() }
      let prompted = await eventually { controller.visibleText().contains("Select region") }
      try #require(prompted, "Terminal output: \(controller.visibleText())")
      controller.type("west")
      controller.press(.enter)
      #expect(await eventually { controller.visibleText().contains("Selected: west") })
      _ = await eventually { exitCode != nil }
      #expect(title == "remote-machine" && exitCode == 7)
    }
  #endif

  @Test("remote output renders, typed input round-trips, and styled screen tail preserves SGR")
  func echoRoundTrip() async throws {
    let connection = EchoTerminalConnection()
    let controller = try TerminalSurfaceController(connection: connection)
    _ = try SurfaceHost(controller: controller, width: 640, height: 360)
    #expect(await eventually { controller.visibleText().contains("Omnigent echo shell") })
    #expect(await eventually { controller.state == .attached(readOnly: false) })
    #expect(controller.gridSize != nil && connection.sizes.last == controller.gridSize)

    controller.type("echo round-trip")
    controller.press(.enter)
    #expect(await eventually { controller.visibleText().contains("round-trip\n") })
    #expect(lossyUTF8(connection.received) == "echo round-trip\r")

    connection.emit(Array("\r\n\u{1b}[0;2mqueued hint\u{1b}[0m typed".utf8))
    #expect(
      await eventually {
        controller.styledScreenTail()?.contains("\u{1b}[2mqueued hint\u{1b}[0m typed") == true
      })
  }

  @Test("cursor-key, kitty keyboard, and bracketed paste modes shape encoded input bytes")
  func terminalInputModes() async throws {
    let connection = EchoTerminalConnection()
    let controller = try TerminalSurfaceController(connection: connection)
    _ = try SurfaceHost(controller: controller, width: 480, height: 240)
    #expect(await eventually { controller.visibleText().contains("echo shell") })

    controller.press(.arrowUp)
    #expect(await eventually { connection.received == Array("\u{1b}[A".utf8) })
    connection.emit(Array("\u{1b}[?1h".utf8))
    try await Task.sleep(for: .milliseconds(100))
    controller.press(.arrowUp)
    #expect(await eventually { connection.received.suffix(3) == Array("\u{1b}OA".utf8) })

    connection.emit(Array("\u{1b}[>1u".utf8))
    try await Task.sleep(for: .milliseconds(100))
    controller.press(.escape)
    #expect(await eventually { connection.received.suffix(5) == Array("\u{1b}[27u".utf8) })

    connection.emit(Array("\u{1b}[<u\u{1b}[?2004h".utf8))
    try await Task.sleep(for: .milliseconds(100))
    controller.paste("pasted text")
    let expected = Array("\u{1b}[200~pasted text\u{1b}[201~".utf8)
    #expect(await eventually { connection.received.suffix(expected.count) == expected })
  }

  @Test("reattach resets screen, and recorded and alternate-screen TUIs render cleanly")
  func resetAndTUIs() async throws {
    let connection = EchoTerminalConnection()
    let controller = try TerminalSurfaceController(connection: connection)
    _ = try SurfaceHost(controller: controller, width: 900, height: 560)
    #expect(await eventually { controller.visibleText().contains("echo shell") })

    let columns = controller.gridSize?.columns ?? 80
    let rows = controller.gridSize?.rows ?? 24
    connection.emit(Array(TerminalDemoContent.harnessTUI(columns: columns, rows: rows).utf8))
    #expect(await eventually { controller.visibleText().contains("Harness TUI demo") })
    connection.emit(Array(TerminalDemoContent.leaveHarnessTUI.utf8))
    #expect(await eventually { controller.visibleText().contains("echo shell") })

    controller.render(.resetScreen)
    connection.emit(Array("seed after reconnect".utf8))
    #expect(await eventually { controller.visibleText().contains("seed after reconnect") })
    #expect(!controller.visibleText().contains("echo shell"))

    let replay = try TerminalSurfaceController(connection: ReplayTerminalConnection.recordedReplTUI())
    _ = try SurfaceHost(controller: replay, width: 900, height: 560)
    #expect(await eventually { replay.visibleText().contains("Choose your theme") })
  }
}

#if os(macOS)
  @MainActor
  struct NeverShownSurface {
    let connection: EchoTerminalConnection
    let controller: TerminalSurfaceController
    let window: NSWindow

    var view: TerminalSurfaceNSView { controller.view }

    init(
      connection: EchoTerminalConnection = EchoTerminalConnection(prompt: "$ ", banner: "ready"),
      width: CGFloat = 480, height: CGFloat = 240
    ) throws {
      SystemSideEffects.install()
      _ = NSApplication.shared
      self.connection = connection
      controller = try TerminalSurfaceController(connection: connection)
      window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = controller.view
      controller.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
      unsafe controller.view.nextResponder = SilentResponder()
    }

    func ready() async -> Bool {
      await eventually { controller.visibleText().contains("ready") }
    }

    func survives(_ bytes: [UInt8], marker: String) async -> Bool {
      controller.feed(bytes)
      controller.render(.resetScreen)
      controller.feed(Array(marker.utf8))
      await Task.yield()
      return await eventually { controller.visibleText().contains(marker) }
    }
  }

  final class SilentResponder: NSResponder {
    override func keyDown(with event: NSEvent) {}
    override func keyUp(with event: NSEvent) {}
    override func noResponder(for eventSelector: Selector) {}
  }
#endif
