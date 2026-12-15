import Foundation
import Observation
public import OmnigentPlatform
import OmnigentWorkspaceUI
import UniformTypeIdentifiers

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Exchange appearance settings with other devices using the same JSON file as the web.
public struct SettingsDataSection: SettingsContent {
  private let flow: SettingsDataFlow

  /// Connects import and export actions to the active theme preferences.
  public init(theme: ThemePreferences) {
    self.init(flow: SettingsDataFlow(theme: theme))
  }

  init(flow: SettingsDataFlow) { self.flow = flow }

  /// Builds the controls for exchanging settings files.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SettingsDataControls(flow, in: context)
  }

  /// What reading a settings file did, in the words the section shows.
  enum ImportResult: Equatable {
    case imported(String)
    case failed(String)
  }

  /// Applies a settings file to the store.
  static func importSettings(
    from url: URL, to defaults: UserDefaults = .standard
  ) -> ImportResult {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      let settings = try SettingsPortability.settings(in: Data(contentsOf: url))
      let count = SettingsPortability.apply(settings, to: defaults)
      return .imported("Imported \(count) setting\(count == 1 ? "" : "s").")
    } catch let error as SettingsPortability.ImportError {
      return .failed(error.description)
    } catch {
      return .failed("Could not read the file: \(error.localizedDescription)")
    }
  }

}

/// What the section's panels start and finish: their results arrive here, so what each one does
/// doesn't depend on a panel being on screen.
@MainActor
@Observable
final class SettingsDataFlow {
  /// The file the save panel is writing; the panel shows while one is set.
  private(set) var exporting: SettingsFile?
  /// The open panel shows.
  var isImporting = false
  /// What the last action did.
  private(set) var status: String?
  /// Why the last action failed.
  private(set) var failure: String?

  @ObservationIgnored private let theme: ThemePreferences
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let makeExport: () throws -> Data

  /// Creates the flow.
  /// - Parameters:
  ///   - theme: The live appearance, reloaded after an import or reset.
  ///   - defaults: The store settings move through.
  ///   - makeExport: Writes the settings file; the store's export unless a caller replaces it.
  init(
    theme: ThemePreferences, defaults: UserDefaults = .standard,
    makeExport: (() throws -> Data)? = nil
  ) {
    self.theme = theme
    self.defaults = defaults
    self.makeExport = makeExport ?? { try SettingsPortability.export(defaults) }
  }

  /// The save panel shows; its closing forgets the file.
  var isExporting: Bool {
    get { exporting != nil }
    set { if !newValue { exporting = nil } }
  }

  func beginExport() {
    do {
      exporting = SettingsFile(data: try makeExport())
    } catch {
      show(failure: "Could not export: \(error.localizedDescription)")
    }
  }

  func finishExport(_ result: Result<URL, any Error>) {
    switch result {
    case .success: show(status: "Settings exported.")
    case .failure(let error): show(failure: "Could not export: \(error.localizedDescription)")
    }
  }

  func finishImport(_ result: Result<URL, any Error>) {
    switch result {
    case .success(let url): importFile(url)
    case .failure(let error): show(failure: "Could not open: \(error.localizedDescription)")
    }
  }

  func resetAppearance() {
    SettingsPortability.resetAppearance(defaults)
    reloadLivePreferences()
    show(status: "Appearance reset.")
  }

  private func importFile(_ url: URL) {
    switch SettingsDataSection.importSettings(from: url, to: defaults) {
    case .imported(let message):
      reloadLivePreferences()
      show(status: message)
    case .failed(let message):
      show(failure: message)
    }
  }

  /// Refreshes preferences that are held in memory.
  private func reloadLivePreferences() {
    theme.reload(from: defaults)
    CodeTypography.shared.reload()
  }

  private func show(status: String? = nil, failure: String? = nil) {
    self.status = status
    self.failure = failure
  }
}

/// A settings file for the save panel.
struct SettingsFile {
  static var readableContentTypes: [UTType] { [.json] }
  let data: Data

  init(data: Data) {
    self.data = data
  }

  init(file: FileWrapper) throws {
    guard file.isRegularFile, let data = file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.data = data
  }

  func fileWrapper() -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

private final class SettingsDataControls: NativeSlot {
  private let flow: SettingsDataFlow
  #if os(iOS)
    private var file: MessageTextExportFile?
  #endif

  init(_ flow: SettingsDataFlow, in context: NativeViewContext) {
    self.flow = flow
    super.init(frame: .zero)
    let message = ObservedContent {
      if let failure = flow.failure {
        return contentCaption(
          failure, symbol: "exclamationmark.triangle", in: context,
          color: .systemRed)
      }
      return flow.status.map { context.formDetail($0) }
    }
    let save = ContentAction("Export…", in: context) { [weak self] in self?.save() }
    let open = ContentAction("Import…", in: context) { [weak self] in self?.open() }
    let reset = ContentAction("Reset to Defaults…", in: context) { [weak self] in
      guard let self else { return }
      var values = context
      values.presentationAnchor = self
      _ = values.confirm(
        "Reset appearance?",
        message: "This will reset every appearance choice back to its default.", accept: "Reset",
        destructive: true, action: flow.resetAppearance)
    }
    save.identify("settings.data.export")
    open.identify("settings.data.import")
    reset.identify("settings.data.reset")
    #if os(macOS)
      let controls = NativeStack(.horizontal, spacing: 10, views: [save, open, reset])
      let rows = [ContentPair(message, controls)]
    #else
      let rows: [NativeView] = [message, save, open, reset]
    #endif
    content = settingsGroup(
      "Settings data",
      footer: "Settings files move between this app and Omnigent on the web.",
      in: context, rows: rows)
  }

  #if os(macOS)
    private func save() {
      guard let window = unsafe window else { return }
      flow.beginExport()
      guard let file = flow.exporting else { return }
      let panel = NSSavePanel()
      panel.allowedContentTypes = [.json]
      panel.nameFieldStringValue = SettingsPortability.fileName
      panel.beginSheetModal(for: window) { [flow] response in
        flow.isExporting = false
        guard response == .OK, let url = panel.url else { return }
        do {
          try file.data.write(to: url, options: .atomic)
          flow.finishExport(.success(url))
        } catch {
          flow.finishExport(.failure(error))
        }
      }
    }

    private func open() {
      guard let window = unsafe window else { return }
      flow.isImporting = true
      let panel = NSOpenPanel()
      panel.allowedContentTypes = SettingsFile.readableContentTypes
      panel.beginSheetModal(for: window) { [flow] response in
        flow.isImporting = false
        if response == .OK, let url = panel.url { flow.finishImport(.success(url)) }
      }
    }
  #else
    private func save() {
      flow.beginExport()
      guard let export = flow.exporting else { return }
      do {
        let output = try MessageTextExportFile(
          data: export.data, filename: SettingsPortability.fileName)
        file = output
        let picker = UIDocumentPickerViewController(forExporting: [output.url], asCopy: true)
        picker.delegate = self
        presentFromFront(picker)
      } catch {
        flow.isExporting = false
        flow.finishExport(.failure(error))
      }
    }

    private func open() {
      flow.isImporting = true
      let picker = UIDocumentPickerViewController(
        forOpeningContentTypes: SettingsFile.readableContentTypes)
      picker.delegate = self
      presentFromFront(picker)
    }
  #endif
}

#if os(iOS)
  extension SettingsDataControls: UIDocumentPickerDelegate {
    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      defer { documentPickerWasCancelled(controller) }
      guard let url = urls.first else { return }
      if flow.isImporting {
        flow.finishImport(.success(url))
      } else {
        flow.finishExport(.success(url))
      }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      flow.isImporting = false
      flow.isExporting = false
      file = nil
    }
  }
#endif
