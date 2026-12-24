import CoreGraphics
import Foundation
import OmnigentViewTesting
import Testing

@testable import OmnigentAuthUI

#if os(macOS)
  import AppKit
  import OmnigentViewTextReading
#elseif os(iOS)
  import UIKit
#endif

struct PairingCodeTests {
  @Test("Codes round-trip, including mounts and query parameters")
  func roundTrip() throws {
    for url in [
      "https://omnigent.example.com",
      "https://host.example.com:8443/api/2.0/omnigent?o=12345&x=a b",
      "http://127.0.0.1:6767",
    ] {
      let code = PairingCode(serverURL: url)
      #expect(code.text.hasPrefix("omnigent:pair?v=1&server="))
      #expect(!code.text.dropFirst("omnigent:pair?v=1&server=".count).contains("&"))
      #expect(try PairingCode(parsing: code.text) == code)
      #expect(try PairingCode(parsing: "  \(code.text)\n") == code)
    }
    let image = QRCodeTile.render(PairingCode(serverURL: "https://a.example.com").text)
    #expect((image?.width ?? 0) > 20)
  }

  @Test("Invalid or unsupported pairing codes are rejected, unknown items ignored")
  func parsingAndValidation() throws {
    #expect(throws: PairingCodeError.notAPairingCode) {
      try PairingCode(parsing: "https://omnigent.example.com")
    }
    #expect(throws: PairingCodeError.notAPairingCode) {
      try PairingCode(parsing: "omnigent://pair?v=1&server=https%3A%2F%2Fevil.example.com")
    }
    #expect(throws: PairingCodeError.unsupportedVersion) {
      try PairingCode(parsing: "omnigent:pair?v=2&server=https%3A%2F%2Fa.example.com")
    }
    #expect(throws: PairingCodeError.missingServer) {
      try PairingCode(parsing: "omnigent:pair?v=1&server=%20")
    }
    let forward = try PairingCode(
      parsing: "omnigent:pair?v=1&token=abc&server=https%3A%2F%2Fa.example.com")
    #expect(forward.serverURL == "https://a.example.com")

    let validator = ServerURLValidator { raw in
      raw.hasPrefix("https://") || raw.hasPrefix("http://127.0.0.1")
        ? .success(raw.lowercased())
        : .failure(ServerURLRejection(message: "This build requires https:// server URLs."))
    }
    let confirmation = try PairingCode(serverURL: "https://Omnigent.Example.com:8443/api")
      .confirmation(validator: validator)
    #expect(confirmation.serverURL == "https://omnigent.example.com:8443/api")
    #expect(confirmation.host == "omnigent.example.com:8443" && !confirmation.isLoopback)
    #expect(
      throws: PairingCodeError.invalidServer("This build requires https:// server URLs.")
    ) {
      try PairingCode(serverURL: "http://evil.example.com").confirmation(validator: validator)
    }
    #expect(
      try PairingCode(serverURL: "http://127.0.0.1:6767").confirmation(validator: validator)
        .isLoopback)
  }
}

#if os(macOS)
  /// Settings > Phone server selection and scan confirmation.
  @MainActor
  @Suite("Pairing views", .serialized)
  struct PairingViewTests {
    @Test("choosing another server updates the address and loopback warning")
    func choosing() async throws {
      let screen = OffscreenWindow(
        PairingSettingsView(servers: ["https://team.example.com", "http://localhost:6767"]),
        width: 520, height: 620)
      defer { screen.close() }
      #expect(try !screen.allText().contains("only reachable from this Mac"))
      let picker = try #require(screen.allViews.compactMap { $0 as? NSPopUpButton }.first)
      let frame = picker.convert(picker.bounds, to: screen.host)
      let menu = try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
      try screen.choose("localhost:6767", in: menu)
      await flush(screen)
      let text = try screen.allText()
      #expect(text.contains("http://localhost:6767") && text.contains("only reachable from this Mac"))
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
      #expect(text.contains("team.example.com") && text.contains("https://team.example.com/api"))
      try screen.clickFromEnd()
      try screen.clickFromEnd(1)
      #expect(outcome == ["connect", "cancel"])
    }
  }
#endif

#if os(iOS)
  @MainActor @Suite(.serialized)
  struct PhoneRelayScannerTests {
    @Test("The relay confirmation installs the paired workspace and propagates failures")
    func confirmedRelay() throws {
      let server = "https://server.example"
      var steps: [String] = []
      let relay = ScannedPhoneRelay(host: "mac.local", origin: server, serverURL: server) {
        steps.append("install")
      }
      try relay.connect()
      #expect(steps == ["install"])
      let rejected = ScannedPhoneRelay(host: "mac.local", origin: server, serverURL: server) {
        throw PairingCodeError.missingServer
      }
      #expect(throws: PairingCodeError.missingServer) { try rejected.connect() }
    }

    @Test("Camera direction selection follows preference and falls back when one side disappears")
    func cameraDirections() {
      var choices = PairingCameraDirections(forward: ["outer"], backward: ["rear", "ultra"])
      #expect(choices.canSwitch && choices.camera == .init(id: "rear", forward: false))
      choices.prefersForward = true
      #expect(choices.camera == .init(id: "outer", forward: true))
      choices.forward = []
      #expect(!choices.canSwitch && choices.camera == .init(id: "rear", forward: false))
      choices.forward = ["outer"]
      #expect(choices.camera == .init(id: "outer", forward: true))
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

    @Test("The scanner confirms the Mac and server before installing a route")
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
      #expect(screen.labels.contains { $0.contains("fully qualified DNS name") } && calls.isEmpty)
      try await screen.activate("Scan test code")
      #expect(screen.labels.contains { $0.contains("example.local") })
      try await screen.activate("pairing.cancel")
      #expect(calls.isEmpty)
      try await screen.activate("Scan test code")
      try await screen.activate("pairing.connect")
      #expect(calls == ["install"])
    }
  }
#endif
