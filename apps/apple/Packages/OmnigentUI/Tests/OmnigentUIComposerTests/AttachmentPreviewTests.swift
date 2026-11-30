import Foundation
import SwiftUI
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

@Suite("Uploaded image previews")
@MainActor
struct AttachmentPreviewTests {
  static let bytes = Data([1, 2, 3])

  /// A 96x60 PNG: a blue field with a lighter band.
  static let samplePNG = Data(
    base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAGAAAAA8CAIAAAAWtijjAAAAcUlEQVR42u3XMREAIAwAsWpCE2JRUhvgoBtLm7tXkO1j7aOiQ"
      + "AAIECBAgAABAiRAgAABAgQIECABAgQIECBALYAyr4oAAQIECBAgQIAACRCgH0B21M0DAgQIECBAgAQIECBAgAABAiR"
      + "AgAABAgQI0IAeBoIvrGrehNsAAAAASUVORK5CYII=")

  private final class Reads {
    var references: [String] = []
  }

  @Test("each reference is read once and cached")
  func readsOnce() async throws {
    let reads = Reads()
    let previews = AttachmentPreviews { reference in
      reads.references.append(reference)
      return Self.bytes
    }
    async let first = previews.data(for: "file_1")
    async let second = previews.data(for: "file_1")
    #expect(try await first == Self.bytes)
    #expect(try await second == Self.bytes)
    _ = try await previews.data(for: "file_1")
    #expect(reads.references == ["file_1"])
  }

  @Test("a replaced session reader cannot reuse cached bytes for the same image reference")
  func replacedReader() async throws {
    let reference = "message-image/item/1"
    let old = AttachmentPreviews { _ in Data([1]) }
    #expect(try await old.data(for: reference) == Data([1]))
    old.invalidate()
    await #expect(throws: CancellationError.self) { try await old.data(for: reference) }
    let next = AttachmentPreviews { _ in Data([2]) }
    #expect(try await next.data(for: reference) == Data([2]))
  }

  @Test("a failed read is not cached")
  func failureRetries() async {
    struct Offline: Error {}
    let reads = Reads()
    let previews = AttachmentPreviews { reference in
      reads.references.append(reference)
      throw Offline()
    }
    await #expect(throws: Offline.self) { try await previews.data(for: "file_1") }
    await #expect(throws: Offline.self) { try await previews.data(for: "file_1") }
    #expect(reads.references.count == 2)
  }

  @Test("images with a session reference preview while unresolvable files and images stay chips")
  func previewable() {
    #expect(
      Attachment(id: "a", kind: .image, title: "a.png", reference: "file_1").previewableImage
        == "file_1")
    #expect(
      Attachment(id: "b", kind: .image, title: "b.png", isEmbedded: true).previewableImage == nil)
    for reference in ["file_1", "message-image/msg_a/2"] {
      #expect(
        Attachment(id: "d", kind: .image, title: "d.png", reference: reference, isEmbedded: true)
          .previewableImage == reference)
    }
    #expect(
      Attachment(id: "c", kind: .file, title: "c.pdf", reference: "file_2").previewableImage
        == nil)
  }

  #if os(macOS)
    @Test(
      "a user message shows its uploaded or embedded image above the text",
      arguments: [false, true])
    func render(embedded: Bool) async throws {
      let png = try #require(Self.samplePNG)
      let reference = embedded ? "message-image/user/0" : "file_1"
      let previews = AttachmentPreviews { _ in png }
      _ = try await previews.data(for: reference)
      let row = Row(
        id: "user", role: .user, text: "What is in this screenshot?",
        attachments: [
          Attachment(
            id: "a", kind: .image, title: "screen.png", reference: reference, isEmbedded: embedded),
          Attachment(id: "b", kind: .file, title: "notes.pdf", reference: "file_2"),
        ])
      let rendered = try RenderSupport.render(
        MessageRowView(row: row, decoration: MessageDecoration())
          .environment(\.attachmentPreviews, previews).padding(),
        width: 720, scheme: .light, layout: .regular)
      try RenderSupport.write(
        rendered, name: embedded ? "message-attachments-embedded" : "message-attachments")
      #expect(rendered.size.height > 120)
    }
  #endif
}
