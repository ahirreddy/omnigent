import Foundation
import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The gallery's global controls: appearance, palette, device, accessibility and export.
@Observable
final class CatalogInspector {
  let session: CatalogSession
  private var settings: CatalogSettings { session.settings }
  private var exportScope: ExportScope = .current
  private var export = CatalogExportStatus.idle

  init(session: CatalogSession) { self.session = session }

  enum ExportScope: String, CaseIterable, Identifiable {
    case current
    case results
    case everything

    var id: Self { self }

    var title: String {
      switch self {
      case .current: "This entry"
      case .results: "Search results"
      case .everything: "Everything"
      }
    }
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let sections = NativeStack(
      spacing: 12, insets: .init(12),
      views: [
        appearance(in: context), devices(in: context), accessibility(in: context),
        snapshots(in: context),
      ])
    return NativeScrollPane(content: sections)
  }

  private func appearance(in context: NativeViewContext) -> NativeView {
    let schemes = CatalogAppearance.allCases
    let selected = NativeValue<Int>(
      get: { [settings] in schemes.firstIndex(of: settings.appearance) ?? 0 },
      set: { [settings] index in settings.appearance = schemes[index] })
    let mode = ContentSegments(
      "Appearance", labels: schemes.map(\.title), selection: selected, in: context)
    mode.content?.identify("gallery-appearance")
    let prefs = settings.preferences
    let theme = context.formChoice(
      "Theme",
      selection: NativeValue(get: { prefs.paletteID }, set: { prefs.paletteID = $0 }),
      options: prefs.themes.map { ($0.id, $0.name) }, identifier: "gallery-theme")
    let sample = ObservedContent {
      ThemeSwatch(theme: prefs.theme).makeView(in: context)
    }
    return context.formSection("Appearance", views: [mode, theme, sample])
  }

  private func devices(in context: NativeViewContext) -> NativeView {
    let device = context.formChoice(
      "Device", selection: binding(\.device),
      options:
        CatalogDevice.allCases.map { item in
          let size = CatalogScreen(item).size
          return (item, "\(item.title)  \(Int(size.width))×\(Int(size.height))")
        }, identifier: "gallery-device")
    let frame = ContentToggle(
      "Device frame", isOn: binding(\.showsFrame), identifier: "gallery-device-frame", in: context)
    let landscape = ContentToggle(
      "Landscape", isOn: binding(\.isLandscape), identifier: "gallery-rotate", in: context)
    let fold = ContentToggle(
      "Unfolded", isOn: binding(\.isUnfolded), identifier: "gallery-unfold", in: context)
    let posture = NativeStack(spacing: 10, views: [frame, landscape, fold])
    let modes = ObservedContent(
      reading: { [settings] in settings.device },
      render: { device in
        frame.setEnabled(device != .mac)
        landscape.setEnabled(device.canRotate)
        fold.setEnabled(device.canFold)
        return posture
      })
    return context.formSection(
      "Device",
      views: [
        device, modes,
        ContentToggle("Fit pages to the window", isOn: binding(\.fitsPages), in: context),
        ContentToggle("Show every component state", isOn: binding(\.showsAllStates), in: context),
      ])
  }

  private func binding<Value>(_ key: ReferenceWritableKeyPath<CatalogSettings, Value>)
    -> NativeValue<Value>
  {
    NativeValue(
      get: { [settings] in settings[keyPath: key] },
      set: { [settings] in settings[keyPath: key] = $0 })
  }

  private func accessibility(in context: NativeViewContext) -> NativeView {
    context.formSection(
      "Accessibility",
      views: [
        context.formChoice(
          "Text size", selection: binding(\.dynamicType),
          options: CatalogTextSize.allCases.map { ($0, CatalogTraits.name($0).uppercased()) },
          identifier: "gallery-dynamic-type"),
        ContentToggle(
          "Increase contrast", isOn: binding(\.increaseContrast), identifier: "gallery-contrast",
          in: context),
        ContentToggle(
          "Reduce transparency", isOn: binding(\.reduceTransparency),
          identifier: "gallery-reduce-transparency", in: context),
        ContentToggle(
          "Reduce motion", isOn: binding(\.reduceMotion), identifier: "gallery-reduce-motion",
          in: context),
        ContentToggle(
          "Right to left", isOn: binding(\.rightToLeft), identifier: "gallery-rtl", in: context),
      ])
  }

  private func snapshots(in context: NativeViewContext) -> NativeView {
    let choice = context.formChoice(
      "Export", selection: NativeValue(get: { self.exportScope }, set: { self.exportScope = $0 }),
      options: ExportScope.allCases.map { ($0, $0.title) })
    let button = ContentAction(
      "Export PNGs…", symbol: "square.and.arrow.down.on.square", in: context
    ) { self.chooseDirectory() }
    button.identify("gallery-export")
    let controls = ObservedContent {
      button.isEnabled = !self.export.isRunning && !self.entries.isEmpty
      return button
    }
    let status = ObservedContent { self.export.makeView(in: context) }
    return context.formSection(
      "Snapshots",
      views: [
        choice, controls, status,
        context.formDetail(
          "Light and dark at the current theme, accessibility and frame settings; pages on the "
            + "Mac and the chosen device. Writes index.html and manifest.json beside the images."),
      ])
  }

  private var entries: [CatalogEntry] {
    switch exportScope {
    case .current: session.entry.map { [$0] } ?? []
    case .results: session.results
    case .everything: GalleryCatalog.entries
    }
  }

  private func chooseDirectory() {
    #if os(macOS)
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      panel.prompt = "Export"
      panel.message = "Choose a folder for the gallery PNGs."
      guard panel.runModal() == .OK, let directory = panel.url else { return }
      run(to: directory)
    #else
      do {
        let documents = try FileManager.default.url(
          for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        run(to: documents.appending(path: "GallerySnapshots", directoryHint: .isDirectory))
      } catch {
        export = .failed(String(describing: error))
      }
    #endif
  }

  private func run(to directory: URL) {
    let job = CatalogExportJob(
      entries: entries, directory: directory, schemes: [.light, .dark],
      screens: [CatalogScreen(.mac), settings.screen].reduce(into: []) { screens, screen in
        if !screens.contains(screen) { screens.append(screen) }
      },
      componentScreen: settings.screen, framed: settings.showsFrame,
      preferences: settings.preferences, dynamicType: settings.dynamicType,
      increaseContrast: settings.increaseContrast,
      reduceTransparency: settings.reduceTransparency, reduceMotion: settings.reduceMotion,
      rightToLeft: settings.rightToLeft)
    export = .running(done: 0, total: CatalogExporter.plan(job).count)
    Task {
      do {
        let report = try await CatalogExporter.run(job) { done, total in
          self.export = .running(done: done, total: total)
        }
        export = .finished(report)
      } catch {
        export = .failed(String(describing: error))
      }
    }
  }
}

/// Where the inspector's export stands.
enum CatalogExportStatus {
  case idle
  case running(done: Int, total: Int)
  case finished(GalleryExportReport)
  case failed(String)

  var isRunning: Bool {
    if case .running = self { return true }
    return false
  }
}

extension CatalogExportStatus {
  func makeView(in context: NativeViewContext) -> NativeView? {
    switch self {
    case .idle: return nil
    case .running(let done, let total):
      #if os(macOS)
        let progress = NSProgressIndicator()
        progress.style = .bar
        progress.isIndeterminate = false
        progress.maxValue = Double(max(total, 1))
        progress.doubleValue = Double(done)
      #else
        let progress = UIProgressView(progressViewStyle: .default)
        progress.progress = Float(done) / Float(max(total, 1))
      #endif
      return NativeStack(
        spacing: 4,
        views: [
          context.formDetail("Rendering \(done) of \(total)"), SizedContent(progress, height: 10),
        ])
    case .finished(let report):
      let column = NativeStack(
        spacing: Theme.Spacing.extraSmall,
        views: [
          contentCaption(
            "Wrote \(report.images.count) images", symbol: "checkmark.circle", in: context),
          reviewText(
            report.directory.path, font: .monospacedSystemFont(ofSize: 12, weight: .regular)),
        ])
      #if os(macOS)
        column.append(
          ContentAction("Open the Contact Sheet", in: context) {
            NSWorkspace.shared.open(report.index)
          })
      #endif
      return column
    case .failed(let message):
      return reviewText(
        message, font: context.font(.body), color: Theme.failure.resolve(in: context))
    }
  }
}
