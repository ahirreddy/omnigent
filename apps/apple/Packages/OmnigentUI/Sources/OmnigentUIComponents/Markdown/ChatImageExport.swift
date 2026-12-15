import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The image the reader already sees, retaining its original format and animated frames.
nonisolated struct ChatImageExport {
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

  init(file: FileWrapper) throws {
    guard let contents = file.regularFileContents,
      let image = Self(data: contents, suggestedName: file.preferredFilename)
    else { throw CocoaError(.fileReadCorruptFile) }
    self = image
  }

  func fileWrapper() -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}
