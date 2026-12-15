#if os(macOS)
  import AppKit
  import CoreGraphics
  import Foundation
  import ImageIO
  import OmnigentViewTesting
  import Testing
  import UniformTypeIdentifiers

  @testable import OmnigentAuthUI

  /// Renders every sample in light and dark, at a desktop card width and a compact (iPhone)
  /// width. With `OMNIGENT_AUTH_RENDER_DIR` set, the images are written there as
  /// `auth-<sample>-<mac|compact>-<light|dark>.png`; otherwise they are checked in memory only.
  ///
  /// A native offscreen window exercises the same controls as the app.
  @Suite(.serialized)
  struct SnapshotTests {
    enum Width: String, CaseIterable {
      case mac
      case compact

      var points: CGFloat {
        switch self {
        case .mac: 560
        case .compact: 390
        }
      }

    }

    enum Appearance { case light, dark }

    enum RenderError: Error, CustomStringConvertible {
      case noImage(String)
      case encodingFailed(String)

      var description: String {
        switch self {
        case .noImage(let name): "No image was rendered for \(name)."
        case .encodingFailed(let name): "Could not encode \(name) as PNG."
        }
      }
    }

    static var outputDirectory: URL? {
      ProcessInfo.processInfo.environment["OMNIGENT_AUTH_RENDER_DIR"].map {
        URL(filePath: $0, directoryHint: .isDirectory)
      }
    }

    @Test(arguments: AuthSamples.all.map(\.id))
    func rendersSample(_ id: String) throws {
      let sample = try #require(AuthSamples.sample(id))
      for width in Width.allCases {
        for scheme in [Appearance.light, .dark] {
          let view = AuthFlowView(
            state: sample.state, actions: .inert, validator: .preview, presentation: .sheet)
          let name = "auth-\(id)-\(width.rawValue)-\(scheme == .dark ? "dark" : "light")"
          let image = try Self.hostRender(view, width: width, scheme: scheme)
          try Self.write(image, name: name)
          #expect(image.width >= Int(width.points), "\(name) is narrower than its frame")
          // The frame fixes the width in points, so the width gives the display's scale.
          let scale = CGFloat(image.width) / width.points
          #expect(CGFloat(image.height) / scale > 100, "\(name) rendered almost nothing")
          #expect(Self.inkCoverage(image) > 0.02, "\(name) looks blank")
        }
      }
    }

    /// The steps a window reaches from the landing, which no view state opens on.
    struct OnboardingShot {
      let id: String
      let step: OnboardingStep
      let setup: LocalSetupState

      init(id: String, step: OnboardingStep, _ setup: LocalSetupState) {
        self.id = id
        self.step = step
        self.setup = setup
      }
    }

    /// Every step of the flow, with the setup state it shows.
    static var onboardingShots: [OnboardingShot] {
      let log = [
        "Starting Omnigent server on http://127.0.0.1:6767", "Applying migrations\u{2026}",
      ]
      return [
        OnboardingShot(
          id: "local-intro", step: .localIntro, LocalSetupState(cli: .found, server: .stopped)),
        OnboardingShot(
          id: "local-progress", step: .localProgress,
          LocalSetupState(cli: .found, server: .busy("Starting\u{2026}"), log: log)
        ),
        OnboardingShot(
          id: "local-failed", step: .localProgress,
          LocalSetupState(cli: .found, server: .failed("Port 6767 is in use."), log: log)
        ),
        OnboardingShot(
          id: "install-cli", step: .installCLI,
          LocalSetupState(cli: .missing("omnigent was not found."), server: .stopped)
        ),
        OnboardingShot(
          id: "runner", step: .runner(serverUrl: AuthSamples.oidcUrl),
          LocalSetupState(cli: .found, server: .stopped)
        ),
        OnboardingShot(
          id: "servers", step: .servers, LocalSetupState(cli: .found, server: .stopped)),
        OnboardingShot(
          id: "join-choice", step: .runner(serverUrl: AuthSamples.oidcUrl),
          LocalSetupState(cli: .missing("omnigent was not found."), server: .stopped)
        ),
        OnboardingShot(
          id: "install-first", step: .runnerInstall(serverUrl: AuthSamples.oidcUrl),
          LocalSetupState(
            cli: .missing("omnigent was not found."), server: .stopped, log: log,
            install: .installing)
        ),
        OnboardingShot(
          id: "install-first-failed", step: .runnerInstall(serverUrl: AuthSamples.oidcUrl),
          LocalSetupState(
            cli: .missing("omnigent was not found."), server: .stopped, log: log,
            install: .failed("uv could not be downloaded."))
        ),
      ]
    }

    @Test func rendersOnboardingSteps() throws {
      let steps = Self.onboardingShots
      // The app can install the CLI, so joining without it offers Install CLI first.
      var actions = AuthActions.inert
      actions.localSetup = LocalSetupActions(
        start: {}, recheckCLI: {}, hostAfterSignIn: { _ in }, installCLI: {})
      for shot in steps {
        let (id, step, setup) = (shot.id, shot.step, shot.setup)
        let view = OnboardingFlowView(
          step: step, directory: AuthSamples.directory, localSetup: setup, actions: actions)
        let name = "auth-onboarding-\(id)-mac-light"
        let image = try Self.hostRender(view, width: .mac, scheme: .light)
        try Self.write(image, name: name)
        #expect(Self.inkCoverage(image) > 0.02, "\(name) looks blank")
      }
    }

    @Test func rendersAccountChip() throws {
      for scheme in [Appearance.light, .dark] {
        let chip = AccountChip(account: AuthSamples.account, actions: .inert)
        let image = try Self.hostRender(chip, width: nil, scheme: scheme)
        let name = "auth-account-chip-\(scheme == .dark ? "dark" : "light")"
        try Self.write(image, name: name)
        #expect(image.width > 200)
        #expect(Self.inkCoverage(image) > 0.05)
      }
    }

    @Test func galleryLaysOut() {
      let view = AuthGalleryView().makeView()
      let screen = OffscreenWindow(view, width: 900, height: 640)
      defer { screen.close() }
      screen.settle()
      #expect(view.intrinsicContentSize.width > 0)
      #expect(screen.allViews.compactMap { $0 as? AuthView }.count >= 4)
    }

    static func hostRender(
      _ screen: some AuthContent, width: Width?, scheme: Appearance
    ) throws -> CGImage {
      var options = AuthViewOptions()
      options.width = width == .compact ? .compact : .regular
      let view = screen.makeView(options: options)
      if width != nil { view.presentation = .sheet }
      let fitting = view.sizeThatFits(width: width?.points)
      let window = OffscreenWindow(
        view, width: width?.points ?? fitting.width + 32,
        height: max(fitting.height + (width == nil ? 32 : 0), 40),
        appearance: scheme == .dark ? .darkAqua : .aqua)
      defer { window.close() }
      let host = window.host
      host.wantsLayer = true
      host.layer?.backgroundColor = NSColor(white: scheme == .dark ? 0.13 : 0.98, alpha: 1).cgColor
      window.settle()
      guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw RenderError.noImage("auth view")
      }
      host.cacheDisplay(in: host.bounds, to: bitmap)
      guard let image = bitmap.cgImage else { throw RenderError.noImage("auth view") }
      return image
    }

    static func write(_ image: CGImage, name: String) throws {
      guard let outputDirectory else { return }
      try FileManager.default.createDirectory(
        at: outputDirectory, withIntermediateDirectories: true)
      let url = outputDirectory.appending(path: "\(name).png")
      guard
        let destination = CGImageDestinationCreateWithURL(
          url as CFURL, UTType.png.identifier as CFString, 1, nil)
      else { throw RenderError.encodingFailed(name) }
      CGImageDestinationAddImage(destination, image, nil)
      guard CGImageDestinationFinalize(destination) else {
        throw RenderError.encodingFailed(name)
      }
    }

    /// The fraction of sampled pixels that differ from the most common color.
    static func inkCoverage(_ image: CGImage) -> Double {
      let bitmap = NSBitmapImageRep(cgImage: image)
      var counts: [UInt32: Int] = [:]
      var samples = 0
      for row in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
        for column in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
          guard let color = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else {
            continue
          }
          let key =
            UInt32(color.redComponent * 31) << 10 | UInt32(color.greenComponent * 31) << 5
            | UInt32(color.blueComponent * 31)
          counts[key, default: 0] += 1
          samples += 1
        }
      }
      guard samples > 0, let background = counts.values.max() else { return 0 }
      return Double(samples - background) / Double(samples)
    }
  }
#endif
