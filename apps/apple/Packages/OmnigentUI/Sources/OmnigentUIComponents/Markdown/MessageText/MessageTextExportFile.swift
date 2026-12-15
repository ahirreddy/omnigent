#if os(iOS)
  public import UIKit

  /// The Files picker needs the exported bytes even if the transcript row scrolls away.
  final class MessageTextExportFile: NSObject, UIDocumentPickerDelegate {
    private static let pending = NSMapTable<UIDocumentPickerViewController, MessageTextExportFile>
      .weakToStrongObjects()
    let url: URL

    convenience init(_ export: TextExport) throws {
      try self.init(data: Data(export.text.utf8), filename: export.name)
    }

    init(data: Data, filename: String) throws {
      guard !filename.isEmpty, ![".", ".."].contains(filename), !filename.contains("/"),
        !filename.contains("\0")
      else { throw CocoaError(.fileWriteInvalidFileName) }
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true)
      url = directory.appendingPathComponent(filename)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      do {
        try data.write(to: url)
      } catch {
        try? FileManager.default.removeItem(at: directory)
        throw error
      }
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    func picker() -> UIDocumentPickerViewController {
      let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
      picker.delegate = self
      Self.pending.setObject(self, forKey: picker)
      return picker
    }

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      finish(controller)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      finish(controller)
    }

    private func finish(_ controller: UIDocumentPickerViewController) {
      try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
      Self.pending.removeObject(forKey: controller)
    }
  }

  extension UIView {
    func presentTextExport(_ export: TextExport) {
      presentExport { try MessageTextExportFile(export) }
    }

    func presentImageExport(_ document: ChatImageExport) {
      presentExport { try MessageTextExportFile(data: document.data, filename: document.filename) }
    }

    /// Exports a workspace file or a transcript using this view’s scene.
    public func exportDocument(_ data: Data, filename: String) throws {
      guard window?.rootViewController != nil else { throw CocoaError(.fileWriteUnknown) }
      presentFromFront(try MessageTextExportFile(data: data, filename: filename).picker())
    }

    private func presentExport(_ prepare: () throws -> MessageTextExportFile) {
      guard window?.rootViewController != nil else { return }
      do {
        presentFromFront(try prepare().picker())
      } catch {
        let alert = UIAlertController(
          title: "Could Not Save", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        presentFromFront(alert)
      }
    }
  }
#endif
