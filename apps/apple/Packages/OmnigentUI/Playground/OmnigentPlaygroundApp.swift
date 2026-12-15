import Foundation
import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The component playground: the full Omnigent layout with sample data in a real window, with the
/// scenario, theme and appearance in the Playground menu (scenarios on Command-1 through
/// Command-9).
///
/// Run with `swift run OmnigentPlayground`. Set `OMNIGENT_PLAYGROUND_THEME=<id>` and
/// `OMNIGENT_PLAYGROUND_APPEARANCE=light|dark` to start themed. Set `OMNIGENT_PLAYGROUND_SNAPSHOT=<file.png>` to write
/// a screenshot of the window once it has drawn, and `OMNIGENT_PLAYGROUND_SCENARIO=<name>` to
/// start in a scenario (for example `approvals`). Set `OMNIGENT_PLAYGROUND_INSPECTOR=<tab>` (for
/// example `terminals`) to open the right panel on that tab.
///
/// `--gallery` opens the component gallery (also Command-Shift-G), and
/// `--export-gallery <dir>` writes every gallery entry to PNGs and quits; see
/// `GalleryLaunchOptions` and `docs/gallery.md`.
@main
enum OmnigentPlaygroundApp {
  static func main() {
    #if os(macOS)
      let app = NSApplication.shared
      let delegate = PlaygroundAppDelegate()
      app.delegate = delegate
      withExtendedLifetime(delegate) { app.run() }
    #else
    #endif
  }

  /// Parsed once: the delegate starts an export before any window exists.
  static let gallery = galleryOptions()

  /// The gallery's launch options; a bad option ends the process with its message.
  private static func galleryOptions() -> GalleryLaunchOptions {
    do {
      return try GalleryLaunchOptions(
        arguments: ProcessInfo.processInfo.arguments,
        environment: ProcessInfo.processInfo.environment)
    } catch {
      FileHandle.standardError.write(Data("\(error)\n".utf8))
      exit(2)
    }
  }

  static func initialModel() -> PlaygroundModel {
    let environment = ProcessInfo.processInfo.environment
    let model = PlaygroundModel(
      scenario: environment["OMNIGENT_PLAYGROUND_SCENARIO"]
        .flatMap(PlaygroundScenario.init(rawValue:)) ?? .streaming)
    if let theme = environment["OMNIGENT_PLAYGROUND_THEME"] { model.preferences.paletteID = theme }
    if let appearance = environment["OMNIGENT_PLAYGROUND_APPEARANCE"]
      .flatMap(AppearancePreference.init(rawValue:))
    {
      model.preferences.mode = appearance
    }
    if let tab = environment["OMNIGENT_PLAYGROUND_INSPECTOR"].flatMap(InspectorTab.init(rawValue:))
    {
      model.inspectorTab = tab
      model.showsInspector = true
    }
    return model
  }

}

/// Starts an export without opening a playground window.
enum GalleryExportRunner {
  static func run(_ options: GalleryLaunchOptions) async -> Never {
    do {
      let report = try await GallerySnapshotExport.run(options) { done, total in
        if done.isMultiple(of: 50) { write("Rendered \(done) of \(total)\n") }
      }
      write("Wrote \(report.images.count) images to \(report.directory.path)\n")
      write("Contact sheet: \(report.index.path)\nManifest: \(report.manifest.path)\n")
      exit(0)
    } catch {
      FileHandle.standardError.write(Data("Gallery export failed: \(error)\n".utf8))
      exit(1)
    }
  }

  private static func write(_ text: String) {
    FileHandle.standardOutput.write(Data(text.utf8))
  }
}

#if os(macOS)
  final class PlaygroundAppDelegate: NSObject, NSApplicationDelegate {
    private var main: PlaygroundWindow?
    private var gallery: PlaygroundWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
      let options = OmnigentPlaygroundApp.gallery
      if options.exports {
        Task { await GalleryExportRunner.run(options) }
        return
      }
      let app = NSApplication.shared
      app.setActivationPolicy(.regular)
      let model = OmnigentPlaygroundApp.initialModel()
      PlaygroundMenu(model: model, openGallery: { [weak self] in self?.openGallery() }).install()
      main = PlaygroundWindow(model: model, gallery: options.showsGallery ? options : nil)
      main?.showWindow(nil)
      app.activate()
      Task { await PlaygroundSnapshot.writeIfRequested() }
    }

    private func openGallery() {
      if gallery == nil {
        gallery = PlaygroundWindow(model: nil, gallery: GalleryLaunchOptions())
      }
      gallery?.showWindow(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      true
    }
  }

  private final class PlaygroundWindow: NSWindowController, MacWorkspaceCommandProvider {
    var workspaceCommandValues: NativeViewContext?

    init(model: PlaygroundModel?, gallery: GalleryLaunchOptions?) {
      let size = model == nil ? CGSize(width: 1500, height: 960) : CGSize(width: 1440, height: 900)
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
        defer: false)
      window.title = model == nil ? "Gallery" : "Omnigent Playground"
      window.contentMinSize = CGSize(width: 900, height: 600)
      window.isReleasedWhenClosed = false
      super.init(window: window)
      let root = PlaygroundSurface(model: model, gallery: gallery)
      root.commands = { [weak self] in self?.workspaceCommandValues = $0 }
      let controller = NSViewController()
      controller.view = root
      window.contentViewController = controller
      window.setContentSize(size)
      window.center()
      root.refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  /// Writes the key window to `OMNIGENT_PLAYGROUND_SNAPSHOT` after it has drawn.
  enum PlaygroundSnapshot {
    enum SnapshotError: Error, CustomStringConvertible {
      case noWindow
      case captureFailed(status: Int32)

      var description: String {
        switch self {
        case .noWindow: "The playground has no window to capture."
        case .captureFailed(let status): "screencapture exited with status \(status)."
        }
      }
    }

    static func writeIfRequested() async {
      guard let path = ProcessInfo.processInfo.environment["OMNIGENT_PLAYGROUND_SNAPSHOT"] else {
        return
      }
      do {
        try await Task.sleep(for: .seconds(2))
        try write(to: URL(filePath: path))
        print("Wrote \(path)")
      } catch {
        // Report and keep running: the playground itself is still usable.
        FileHandle.standardError.write(Data("Snapshot failed: \(error)\n".utf8))
      }
    }

    /// Captures the whole window, chrome and vibrancy included, with `screencapture`. Needs the
    /// Screen Recording permission for the launching terminal.
    private static func write(to url: URL) throws {
      guard let window = NSApplication.shared.windows.first(where: \.isVisible) else {
        throw SnapshotError.noWindow
      }
      let process = Process()
      process.executableURL = URL(filePath: "/usr/sbin/screencapture")
      process.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
      try process.run()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw SnapshotError.captureFailed(status: process.terminationStatus)
      }
    }
  }
#endif
