#if os(iOS)
  import UIKit

  /// The Files picker needs the exported bytes even if the transcript row scrolls away.
  final class MessageTextExportFile: NSObject, UIDocumentPickerDelegate {
    private static let pending = NSMapTable<UIDocumentPickerViewController, MessageTextExportFile>
      .weakToStrongObjects()
    let url: URL

    init(_ export: TextExport) throws {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true)
      url = directory.appendingPathComponent(export.name)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      do {
        try Data(export.text.utf8).write(to: url)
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
      guard window?.rootViewController != nil else { return }
      do {
        presentFromFront(try MessageTextExportFile(export).picker())
      } catch {
        let alert = UIAlertController(
          title: "Could Not Save", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        presentFromFront(alert)
      }
    }
  }
#endif
