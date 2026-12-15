import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite struct ToolDiffDocumentTests {
  @Test func refitsForWidthAndFontWithoutChangingThePatch() throws {
    let document = ToolDiffDocument()
    let environment = NativeViewContext()
    let font = NativeFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    let patch = try #require(
      DiffSummary.parse(
        "@@ -1 +1 @@\n-previous\n+" + String(repeating: "👩🏽‍💻 next ", count: 24) + "\n"))
    let lines = patch.lines.dropFirst()
    #expect(document.show(lines, font: font, in: environment))
    #expect(document.storage.string == lines.map(\.text).joined(separator: "\n"))
    #expect(!document.show(lines, font: font, in: environment))
    let ideal = document.measure(wrappingAt: nil)
    let narrow = document.measure(wrappingAt: 125)
    #expect(ideal.width > narrow.width && narrow.height > ideal.height)
    #expect(document.measure(wrappingAt: nil) == ideal)
    #expect(document.show(lines.dropLast(), font: font, in: environment))
    #expect(document.measure(wrappingAt: nil).height < ideal.height)
    #expect(
      document.show(
        lines, font: .monospacedSystemFont(ofSize: 28, weight: .regular), in: environment))
    #expect(document.measure(wrappingAt: nil).height > ideal.height)
    #expect(document.show([], font: font, in: environment))
    #expect(document.measure(wrappingAt: nil) == .zero)
  }
}
