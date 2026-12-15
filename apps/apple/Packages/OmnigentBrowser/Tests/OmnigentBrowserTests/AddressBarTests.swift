import Foundation
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The touch address pill's domain display, and renders of the address rows: the iPhone and
/// iPad pill rows and the Mac toolbar. Set `OMNIGENT_BROWSER_RENDER_DIR` to write them as PNGs.
@MainActor
@Suite("Address bar")
struct AddressBarTests {
  @Test func thePillShowsTheDomainOnly() throws {
    let page = BrowserAddressDisplay(url: try testURL("https://www.example.com/path?q=1"))
    #expect(page.domain == "example.com")
    #expect(page.isSecure)
    let local = BrowserAddressDisplay(url: try testURL("http://127.0.0.1:6767/c/abc"))
    #expect(local.domain == "127.0.0.1")
    #expect(!local.isSecure)
    #expect(BrowserAddressDisplay(url: nil).isEmpty)
    #expect(BrowserAddressDisplay(url: try testURL("about:blank")).isEmpty)
    #expect(BrowserAddressDisplay(url: "data:text/html,hi").domain == "data:text/html,hi")
  }

  @Test func addressRowsRender() throws {
    let (environment, _) = try makeEnvironment()
    let model = environment.makeTab(url: try testURL("https://example.org/path"))
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      #if os(macOS)
        let bar = BrowserTabToolbar(model: model, environment: environment, sheet: { _ in })
        let png = try BrowserRender.png(bar, size: CGSize(width: 900, height: 40), dark: dark)
        #expect(!png.isEmpty)
        try Self.write(png, name: "mac-toolbar-\(suffix)")
      #else
        for pad in [false, true] {
          let tabs = UIButton(configuration: .plain())
          tabs.configuration?.image = UIImage(systemName: "2.square")
          tabs.accessibilityLabel = "Tabs"
          let bar = BrowserTouchTopBar(
            model: model, environment: environment,
            showSessions: {}, tabsButton: tabs, sheet: { _ in })
          let size = CGSize(width: pad ? 834 : 390, height: 56)
          let png = try BrowserRender.png(bar, size: size, dark: dark, pad: pad)
          #expect(!png.isEmpty)
          try Self.write(png, name: "\(pad ? "ipad" : "iphone")-row-\(suffix)")
        }
      #endif
    }
  }

  private static func write(_ png: Data, name: String) throws {
    guard let directory = ProcessInfo.processInfo.environment["OMNIGENT_BROWSER_RENDER_DIR"]
    else { return }
    let folder = URL(filePath: directory, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try png.write(to: folder.appending(path: "\(name).png"))
  }
}
