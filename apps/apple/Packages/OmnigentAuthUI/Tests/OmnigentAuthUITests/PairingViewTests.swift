#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentAuthUI

  /// Settings › Phone and the confirmation before connecting to a scanned server.
  @MainActor
  @Suite("Pairing views", .serialized)
  struct PairingViewTests {
    private func hosted(_ servers: [String]) -> OffscreenWindow<NSView> {
      OffscreenWindow(PairingSettingsView(servers: servers), width: 520, height: 620)
    }

    @Test("no servers says to connect first and draws no code")
    func noServers() throws {
      let screen = hosted([])
      defer { screen.close() }
      #expect(try screen.allText().contains("Connect to a server first."))
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("a server shows its code and address, with no warning for a reachable one")
    func remote() throws {
      let screen = hosted(["https://team.example.com"])
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("https://team.example.com"))
      #expect(text.contains("Pair your iPhone"))
      #expect(!text.contains("only reachable from this Mac"))
    }

    @Test("a loopback server warns that a phone can't reach it")
    func loopback() throws {
      let screen = hosted(["http://127.0.0.1:6767"])
      defer { screen.close() }
      #expect(try screen.allText().contains("only reachable from this Mac"))
    }

    @Test("choosing another server changes the address and the warning")
    func choosing() async throws {
      let screen = hosted(["https://team.example.com", "http://localhost:6767"])
      defer { screen.close() }
      let picker = try #require(screen.allViews.compactMap { $0 as? NSPopUpButton }.first)
      let frame = picker.convert(picker.bounds, to: screen.host)
      let menu = try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
      #expect(menu.items.map(\.title) == ["team.example.com", "localhost:6767"])
      try screen.choose("localhost:6767", in: menu)
      await flush(screen)
      let text = try screen.allText()
      #expect(text.contains("http://localhost:6767"))
      #expect(text.contains("only reachable from this Mac"))
    }

    @Test("confirming names the host and URL, then connects or cancels")
    func confirmation() throws {
      var outcome: [String] = []
      let screen = OffscreenWindow(
        PairingConfirmationView(
          confirmation: PairingConfirmation(
            serverURL: "https://team.example.com/api", host: "team.example.com", isLoopback: false),
          connect: { outcome.append("connect") }, cancel: { outcome.append("cancel") }),
        width: 520, height: 480)
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("team.example.com"))
      #expect(text.contains("https://team.example.com/api"))
      #expect(!text.contains("points to the device"))
      try screen.clickFromEnd()
      try screen.clickFromEnd(1)
      #expect(outcome == ["connect", "cancel"])
    }

    @Test("confirming a loopback server warns it may not reach the computer")
    func confirmationLoopback() throws {
      let screen = OffscreenWindow(
        PairingConfirmationView(
          confirmation: PairingConfirmation(
            serverURL: "http://localhost:6767", host: "localhost:6767", isLoopback: true),
          connect: {}, cancel: {}),
        width: 520, height: 480)
      defer { screen.close() }
      #expect(try screen.allText().contains("points to the device"))
    }

    @Test("the code draws, and an address too long for a code says it couldn't")
    func qrCode() throws {
      let screen = OffscreenWindow(
        PairingQRCodeView(code: PairingCode(serverURL: "https://team.example.com")),
        width: 240, height: 240)
      defer { screen.close() }
      #expect(try !screen.allText().contains("could not be drawn"))
      let longAddress = "https://team.example.com/" + String(repeating: "x", count: 5_000)
      let tooLong = OffscreenWindow(
        PairingQRCodeView(code: PairingCode(serverURL: longAddress)), width: 240, height: 240)
      defer { tooLong.close() }
      #expect(try tooLong.allText().contains("could not be drawn"))
    }
  }
#endif

#if os(iOS)
  import UIKit
  import OmnigentViewTesting
  import Testing
  @testable import OmnigentAuthUI

  @MainActor @Suite(.serialized)
  struct PhoneRelayScannerTests {
    @Test("The scanner follows the selected direction across both displays of a Duo")
    func cameraDirections() {
      var choices = PairingCameraDirections(forward: ["outer"], backward: ["rear", "ultra"])
      #expect(choices.canSwitch)
      #expect(choices.camera == .init(id: "rear", forward: false))
      choices.prefersForward = true
      #expect(choices.camera == .init(id: "outer", forward: true))
      choices.forward = ["inner"]
      choices.backward = ["rear", "outer"]
      #expect(choices.camera == .init(id: "inner", forward: true))
      choices.forward = ["rear", "outer"]
      choices.backward = ["inner"]
      #expect(choices.camera == .init(id: "rear", forward: true))
      choices.prefersForward = false
      #expect(choices.camera == .init(id: "inner", forward: false))
    }

    @Test("A single camera stays usable and a returning camera restores the preferred direction")
    func unavailableDirections() {
      var choices = PairingCameraDirections()
      #expect(choices.camera == nil)
      choices.forward = ["inner"]
      #expect(!choices.canSwitch)
      #expect(choices.camera == .init(id: "inner", forward: true))
      choices.backward = ["rear"]
      #expect(choices.canSwitch)
      #expect(choices.camera == .init(id: "rear", forward: false))
      choices.prefersForward = true
      choices.forward = []
      #expect(choices.camera == .init(id: "rear", forward: false))
      #expect(!choices.canSwitch)
      choices.forward = ["outer"]
      #expect(choices.camera == .init(id: "outer", forward: true))
    }

    @Test("The native camera button switches direction and hides for a single camera")
    func switchButton() throws {
      let scanner = PairingCameraView(frame: .zero)
      let button = try #require(scanner.subviews.compactMap { $0 as? UIButton }.first)
      scanner.update(forward: ["fixture.outer"], backward: ["fixture.rear"])
      #expect(!button.isHidden)
      #expect(button.configuration?.title == "Use Forward Camera")
      button.sendActions(for: .touchUpInside)
      #expect(button.accessibilityValue == "Forward-facing")
      #expect(button.configuration?.title == "Use Backward Camera")
      scanner.update(forward: ["fixture.inner"], backward: [])
      #expect(button.isHidden)
      scanner.update(forward: [], backward: [])
    }

    @Test("A missing capture device reports a failure and releases the session")
    func missingCamera() async {
      let session = PairingCaptureSession { _, _ in Issue.record("Unexpected QR code") }
      let error: String? = await withCheckedContinuation { continuation in
        session.select("missing-camera", generation: 1) { generation, problem in
          #expect(generation == 1)
          continuation.resume(returning: problem)
        }
      }
      #expect(error != nil)
      let stopped: Bool = await withCheckedContinuation { continuation in
        session.select(nil, generation: 2) { generation, problem in
          continuation.resume(returning: generation == 2 && problem == nil)
        }
      }
      #expect(stopped)
    }

    @Test("Disconnect and Forget apply to the selected Mac route")
    func pairedActions() async throws {
      let first = "https://one.example.com"
      let second = "https://two.example.com"
      var calls: [String] = []
      let actions = PhonePairingActions(
        servers: [
          PairedPhoneServer(origin: first, needsScan: false),
          PairedPhoneServer(origin: second, needsScan: true),
        ],
        readCameraCode: { _ in nil },
        disconnect: { calls.append("disconnect " + $0) }, forget: { calls.append("forget " + $0) })
      var options = AuthViewOptions()
      options.phonePairingActions = actions
      let screen = try InProcessWindow(view: PairedMacsSection().makeView(options: options))
      defer { screen.close() }
      await screen.settle()
      #expect(!screen.labels.contains("Disconnect " + second))
      try await screen.activate("Disconnect " + first)
      try await screen.activate("Forget pairing for " + second)
      #expect(calls == ["disconnect " + first, "forget " + second])
    }

    @Test("The in-app camera confirms the Mac and server before installing a route")
    func cameraConfirmation() async throws {
      let server = "https://server.example"
      var calls: [String] = []
      var scanner = PairingScannerSheet(
        validator: ServerURLValidator { .success($0) }, connect: { calls.append($0) })
      scanner.camera = { receive in
        let stack = UIStackView()
        stack.axis = .vertical
        stack.distribution = .fillEqually
        for (title, code) in [
          ("Scan unsupported server", "unsupported fixture"),
          ("Scan test code", "camera fixture"),
        ] {
          let button = UIButton(
            type: .system, primaryAction: UIAction(title: title) { _ in receive(code) })
          button.accessibilityLabel = title
          stack.addArrangedSubview(button)
        }
        return stack
      }
      let actions = PhonePairingActions(
        servers: [],
        readCameraCode: { raw in
          if raw == "unsupported fixture" { throw ServerURLRejection.unsupportedForMacSharing }
          guard raw == "camera fixture" else { return nil }
          return ScannedPhoneRelay(host: "example.local", origin: server, serverURL: server) {
            calls.append("install")
          }
        }, disconnect: { _ in }, forget: { _ in })
      var options = AuthViewOptions()
      options.phonePairingActions = actions
      let screen = try InProcessWindow(view: scanner.makeView(options: options))
      defer { screen.close() }
      await screen.settle()
      try await screen.activate("Scan unsupported server")
      #expect(screen.labels.contains { $0.contains("fully qualified DNS name") })
      #expect(calls.isEmpty)
      try await screen.activate("Scan test code")
      #expect(screen.labels.contains { $0.contains("example.local") })
      #expect(screen.labels.contains { $0.contains(server) })
      #expect(!screen.labels.contains("camera fixture"))
      #expect(calls.isEmpty)
      try await screen.activate("pairing.cancel")
      #expect(calls.isEmpty)
      try await screen.activate("Scan test code")
      try await screen.activate("pairing.connect")
      #expect(calls == ["install"])
    }
  }
#endif
