#if os(macOS)
  internal import AppKit
  public import SwiftUI

  /// Settings › Extensions: the installed Chrome extensions, with Load Unpacked, Import from
  /// Google Chrome, on and off, removal, a permission review before anything is added, and
  /// whether agents may use them. Shows nothing when the browser has no extension store.
  public struct BrowserExtensionsSettingsView: View {
    private let environment: BrowserEnvironment
    @State private var candidate: BrowserExtensionCandidate?
    @State private var details: BrowserExtension?
    @State private var removing: BrowserExtension?
    @State private var showsChromeImport = false
    @State private var error: BrowserError?
    /// Bumped after a restart, whose effect the store cannot observe.
    @State private var restarts = 0

    /// Creates the section.
    public init(environment: BrowserEnvironment) {
      self.environment = environment
    }

    /// The view body.
    public var body: some View {
      if let store = environment.extensions {
        section(store)
      }
    }

    private func section(_ store: BrowserExtensionStore) -> some View {
      presentations(
        store,
        Section {
          if store.extensions.isEmpty {
            Text("No extensions. Add one unpacked or import it from Google Chrome.")
              .foregroundStyle(.secondary)
          }
          ForEach(store.extensions) { item in
            BrowserExtensionRow(
              item: item, enabled: enabledBinding(store, item.id),
              showDetails: { details = item }, remove: { removing = item })
          }
          controls(store)
        } header: {
          Text("Extensions")
        }
        .id(restarts))
    }

    @ViewBuilder private func controls(_ store: BrowserExtensionStore) -> some View {
      HStack {
        Button("Load Unpacked…") { loadUnpacked(store) }
          .accessibilityIdentifier("settings.extensions.loadUnpacked")
        Button("Import from Google Chrome…") { showsChromeImport = true }
          .accessibilityIdentifier("settings.extensions.importChrome")
      }
      if needsRestart(store) {
        HStack {
          Label("Restart the browser to apply your changes.", systemImage: "arrow.clockwise")
            .foregroundStyle(.secondary)
          Spacer()
          Button("Restart Browser") { restart(store) }
            .accessibilityIdentifier("settings.extensions.restart")
        }
      }
      Toggle(isOn: agentsBinding(store)) {
        Text("Let agents use extensions")
        Text(
          "Off: agents driving a tab cannot open an extension's pages or reach its frames and "
            + "scripts. Extensions still run on the pages themselves, and never in agents' "
            + "private tabs."
        )
      }
      .accessibilityIdentifier("settings.extensions.agents")
      if let message = error?.localizedDescription ?? store.lastError?.localizedDescription {
        Text(message).font(.caption).foregroundStyle(.red)
      }
    }

    /// The review, details, Chrome import and removal sheets around `content`.
    private func presentations(_ store: BrowserExtensionStore, _ content: some View)
      -> some View
    {
      content
        .sheet(item: $candidate) { candidate in
          BrowserExtensionReviewView(
            manifest: candidate.manifest, id: candidate.id,
            source: { Text(sourceText(candidate.source, folder: candidate.folder)) },
            confirm: { install(candidate, store) }, cancel: { self.candidate = nil })
        }
        .sheet(item: $details) { item in
          if let manifest = item.manifest {
            BrowserExtensionReviewView(
              manifest: manifest, id: item.id,
              source: { Text(sourceText(item.record.source, folder: item.folder)) },
              confirm: nil, cancel: { details = nil })
          }
        }
        .sheet(isPresented: $showsChromeImport) {
          ChromeExtensionImportView { picked in
            showsChromeImport = false
            inspect(picked.folder, source: .chrome(profile: picked.profile), store)
          } cancel: {
            showsChromeImport = false
          }
        }
        .confirmationDialog(
          "Remove \(removing?.name ?? "the extension")?", isPresented: removingBinding,
          presenting: removing
        ) { item in
          Button("Remove", role: .destructive) { remove(item, store) }
        } message: { item in
          if case .chrome = item.record.source {
            Text("The browser's copy is deleted. Google Chrome keeps its own.")
          } else {
            Text("The folder stays where it is.")
          }
        }
    }

    private var removingBinding: Binding<Bool> {
      Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private func enabledBinding(_ store: BrowserExtensionStore, _ id: String) -> Binding<Bool> {
      Binding(
        get: { store.extension(id: id)?.record.enabled ?? false },
        set: { store.setEnabled(id, $0) })
    }

    private func agentsBinding(_ store: BrowserExtensionStore) -> Binding<Bool> {
      Binding(
        get: { store.agentsMayUseExtensions },
        set: { allowed in
          store.agentsMayUseExtensions = allowed
          environment.provider.runningExtensionEngine?.setAgentsMayUseExtensions(allowed)
        })
    }

    /// Whether the running engine loaded something other than what is enabled now. An engine
    /// that has not started loads the current choice when it does.
    private func needsRestart(_ store: BrowserExtensionStore) -> Bool {
      guard let engine = environment.provider.runningExtensionEngine else { return false }
      return engine.loadedExtensionFolders.map(\.path) != store.enabledFolders.map(\.path)
    }

    private func restart(_ store: BrowserExtensionStore) {
      environment.provider.runningExtensionEngine?.restart(
        loadingExtensions: store.enabledFolders)
      restarts += 1
    }

    private func loadUnpacked(_ store: BrowserExtensionStore) {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.message = "Choose an extension's folder, the one with manifest.json."
      panel.prompt = "Select"
      guard panel.runModal() == .OK, let url = panel.url else { return }
      inspect(url, source: .unpacked, store)
    }

    private func inspect(
      _ folder: URL, source: BrowserExtensionSource, _ store: BrowserExtensionStore
    ) {
      do throws(BrowserError) {
        candidate = try store.inspect(folder: folder, source: source)
        error = nil
      } catch {
        self.error = error
      }
    }

    private func install(_ candidate: BrowserExtensionCandidate, _ store: BrowserExtensionStore) {
      do throws(BrowserError) {
        try store.install(candidate)
        error = nil
      } catch {
        self.error = error
      }
      self.candidate = nil
    }

    private func remove(_ item: BrowserExtension, _ store: BrowserExtensionStore) {
      do throws(BrowserError) {
        try store.remove(item.id)
        error = nil
      } catch {
        self.error = error
      }
      removing = nil
    }

    private func sourceText(_ source: BrowserExtensionSource, folder: URL) -> String {
      switch source {
      case .unpacked: "Loaded unpacked from \(folder.path)"
      case .chrome(let profile): "Imported from Google Chrome (\(profile))"
      }
    }
  }

  /// One installed extension: icon, name, version, where it came from, a menu and its switch.
  struct BrowserExtensionRow: View {
    let item: BrowserExtension
    let enabled: Binding<Bool>
    let showDetails: () -> Void
    let remove: () -> Void

    var body: some View {
      HStack(spacing: 10) {
        BrowserExtensionIcon(url: item.iconURL, size: 24)
        VStack(alignment: .leading, spacing: 2) {
          Text(item.name)
          Text(subtitle).font(.caption).foregroundStyle(.secondary)
          if let problem = item.problem {
            Text(problem).font(.caption).foregroundStyle(.red)
          }
        }
        Spacer()
        Menu {
          Button("Details…", action: showDetails).disabled(item.manifest == nil)
          Button("Remove…", role: .destructive, action: remove)
        } label: {
          Label("More", systemImage: "ellipsis.circle")
        }
        .labelStyle(.iconOnly)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        Toggle("Enabled", isOn: enabled)
          .labelsHidden()
          .toggleStyle(.switch)
          .disabled(item.manifest == nil)
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("settings.extensions.\(item.id)")
    }

    private var subtitle: String {
      let version = item.manifest.map { "Version \($0.version)" } ?? "Unavailable"
      switch item.record.source {
      case .unpacked: return "\(version) · Unpacked"
      case .chrome(let profile): return "\(version) · From Google Chrome (\(profile))"
      }
    }
  }

  /// What an extension may do, as Chrome's install dialog says it, with Add and Cancel when
  /// it is being installed, or Done for an installed one.
  struct BrowserExtensionReviewView<Source: View>: View {
    let manifest: BrowserExtensionManifest
    let id: String
    let source: () -> Source
    let confirm: (() -> Void)?
    let cancel: () -> Void

    init(
      manifest: BrowserExtensionManifest, id: String, @ViewBuilder source: @escaping () -> Source,
      confirm: (() -> Void)?, cancel: @escaping () -> Void
    ) {
      self.manifest = manifest
      self.id = id
      self.source = source
      self.confirm = confirm
      self.cancel = cancel
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        Text(confirm == nil ? manifest.name : "Add “\(manifest.name)”?")
          .font(.headline)
        if !manifest.summary.isEmpty {
          Text(manifest.summary).foregroundStyle(.secondary)
        }
        let warnings = BrowserExtensionPermissions.warnings(for: manifest)
        if !warnings.isEmpty {
          Text("It can:").bold()
          VStack(alignment: .leading, spacing: 4) {
            ForEach(warnings, id: \.self) { warning in
              Label(warning, systemImage: "exclamationmark.shield")
            }
          }
        }
        let quiet = BrowserExtensionPermissions.quietPermissions(of: manifest)
        if !quiet.isEmpty {
          Text("It also uses: \(quiet.joined(separator: ", "))")
            .font(.caption).foregroundStyle(.secondary)
        }
        Text(
          "Extensions run in every browser profile's tabs, including tabs agents drive, but "
            + "never in agents' private tabs."
        )
        .font(.caption).foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 2) {
          Text("Version \(manifest.version) · ID \(id)")
          source()
        }
        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        HStack {
          Spacer()
          if let confirm {
            Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
            Button("Add Extension", action: confirm).keyboardShortcut(.defaultAction)
              .accessibilityIdentifier("settings.extensions.confirm")
          } else {
            Button("Done", action: cancel).keyboardShortcut(.defaultAction)
          }
        }
      }
      .padding(20)
      .frame(width: 440)
    }
  }

  /// Google Chrome's installed extensions, to pick one to copy. Chrome's files are only read.
  struct ChromeExtensionImportView: View {
    let choose: (ChromeInstalledExtension) -> Void
    let cancel: () -> Void
    @State private var listing: ChromeExtensionListing?
    @State private var selection: ChromeInstalledExtension.ID?

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        Text("Import from Google Chrome").font(.headline)
        Text("The extension is copied into Omnigent. Google Chrome's own copy is left alone.")
          .font(.callout).foregroundStyle(.secondary)
        list
        HStack {
          if let problems = listing?.problems, !problems.isEmpty {
            Text("\(problems.count) could not be read.")
              .font(.caption).foregroundStyle(.secondary)
              .help(problems.joined(separator: "\n"))
          }
          Spacer()
          Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
          Button("Import…") {
            if let picked = listing?.extensions.first(where: { $0.id == selection }) {
              choose(picked)
            }
          }
          .keyboardShortcut(.defaultAction)
          .disabled(selection == nil)
          .accessibilityIdentifier("settings.extensions.importChosen")
        }
      }
      .padding(20)
      .frame(width: 480, height: 420)
      .task { listing = ChromeExtensionImporter().installedExtensions() }
    }

    @ViewBuilder private var list: some View {
      if let listing, listing.extensions.isEmpty {
        ContentUnavailableView(
          "No Chrome Extensions", systemImage: "puzzlepiece.extension",
          description: Text("Google Chrome has no extensions installed in any profile."))
      } else {
        List(listing?.extensions ?? [], selection: $selection) { item in
          HStack(spacing: 8) {
            BrowserExtensionIcon(
              url: item.manifest.iconPath.map { item.folder.appending(path: $0) }, size: 20)
            VStack(alignment: .leading) {
              Text(item.manifest.name)
              Text("\(item.manifest.version) · \(item.profile)")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
          .tag(item.id)
        }
        .accessibilityIdentifier("settings.extensions.chromeList")
      }
    }
  }

  /// An extension's icon from its folder, or a puzzle piece. Decorative: the name is beside it
  /// or in the button's label.
  struct BrowserExtensionIcon: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
      if let url, let image = NSImage(contentsOf: url) {
        Image(nsImage: image).resizable().interpolation(.high)
          .frame(width: size, height: size)
          .accessibilityHidden(true)
      } else {
        Image(systemName: "puzzlepiece.extension")
          .frame(width: size, height: size)
          .accessibilityHidden(true)
      }
    }
  }
#endif
