import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The image the reader already sees, retaining its original format and animated frames.
nonisolated struct ChatImageExport: FileDocument {
  static var readableContentTypes: [UTType] { [.image] }
  let data: Data
  let type: UTType
  let filename: String

  init?(data: Data, suggestedName: String?) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
      type.conforms(to: .image), !type.conforms(to: .svg), let ext = type.preferredFilenameExtension
    else { return nil }
    self.data = data
    self.type = type
    let leaf =
      (suggestedName ?? "").replacingOccurrences(of: "\\", with: "/")
      .split(separator: "/").last.map(String.init) ?? ""
    let clean = leaf.components(separatedBy: .controlCharacters).joined()
      .replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
    let stem = clean.isEmpty || clean == "." || clean == ".." ? "image" : String(clean.prefix(180))
    let existing = URL(fileURLWithPath: stem).pathExtension.lowercased()
    filename =
      !existing.isEmpty && UTType(filenameExtension: existing) == type ? stem : "\(stem).\(ext)"
  }

  init(configuration: ReadConfiguration) throws {
    guard let contents = configuration.file.regularFileContents,
      let image = Self(data: contents, suggestedName: configuration.file.preferredFilename)
    else { throw CocoaError(.fileReadCorruptFile) }
    self = image
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

struct SaveChatImageButton: View {
  let document: ChatImageExport
  @State private var saving = false
  @State private var failure: String?

  var body: some View {
    Button("Save Image…", systemImage: "square.and.arrow.down") { saving = true }
      .help("Save the original image")
      .accessibilityIdentifier("chat-image-save")
      .fileExporter(
        isPresented: $saving, document: document, contentType: document.type,
        defaultFilename: document.filename
      ) { result in
        if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
          failure = error.localizedDescription
        }
      }
      .alert(
        "Could Not Save Image",
        isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
      ) {
        Button("OK", role: .cancel) { failure = nil }
      } message: {
        Text(failure ?? "")
      }
  }
}
