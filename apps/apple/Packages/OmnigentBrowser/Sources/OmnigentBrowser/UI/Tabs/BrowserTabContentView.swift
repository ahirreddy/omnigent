public import SwiftUI

/// The content of one browser tab for the app's tab strip: toolbar (navigation, omnibox,
/// bookmark star, mute, zoom, downloads, profile chip, menu), bookmarks bar, find bar and the
/// page. Activates the model (creating or restoring its engine tab) when it appears.
public struct BrowserTabContentView: View {
  private let model: BrowserTabModel
  private let environment: BrowserEnvironment
  private let keyboardShortcuts: Bool
  private let showSessions: (@MainActor () -> Void)?
  private let tabsButton: AnyView?
  @Environment(\.browserTabCommandsActive) private var commandsActive
  @State private var sheet: BrowserTabSheet?
  #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
  #endif

  /// Creates the view.
  /// - Parameters:
  ///   - model: The tab.
  ///   - environment: The shared browser environment.
  ///   - keyboardShortcuts: Installs ⌘L, ⌘F, ⌘G, ⌘+/−/0, ⌘R, ⇧⌘R, ⌥⌘I, ⌘P, ⌥⌘U, ⌘D and ⌘Y
  ///     while the view is in a window. Turn off when `BrowserTabCommands` provides them.
  ///   - showSessions: Shows the app's session list. With `tabsButton`, the iPhone layout hides
  ///     the app's navigation bar and shows both beside the address instead, in one row.
  ///   - tabsButton: The app's tab overview button.
  public init(
    model: BrowserTabModel, environment: BrowserEnvironment, keyboardShortcuts: Bool = true,
    showSessions: (@MainActor () -> Void)? = nil, tabsButton: AnyView? = nil
  ) {
    self.model = model
    self.environment = environment
    self.keyboardShortcuts = keyboardShortcuts
    self.showSessions = showSessions
    self.tabsButton = tabsButton
  }

  /// The view body.
  public var body: some View {
    VStack(spacing: 0) {
      toolbar
        .zIndex(1)  // Omnibox suggestions draw over the page below.
      #if os(macOS)
        progress
      #endif
      if environment.settings.showsBookmarksBar,
        !(environment.bookmarks(for: model.profileID).bar.children ?? []).isEmpty
      {
        BrowserBookmarksBar(
          store: environment.bookmarks(for: model.profileID), open: open,
          report: { model.lastError = $0 })
      }
      Divider()
      BrowserAgentStrip(model: model)
      if model.find.isVisible {
        BrowserFindBar(model: model)
        Divider()
      }
      BrowserPageView(controller: model.controller)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { BrowserDesignOverlay(model: model) }
        .overlay { BrowserAgentActivityBorder(model: model) }
        .overlay(alignment: .bottom) {
          if let error = model.lastError {
            BrowserTabErrorBanner(error: error) { model.dismissError() }
          }
        }
        #if os(iOS)
          .safeAreaInset(edge: .bottom, spacing: 0) {
            if sizeClass == .compact {
              BrowserTouchBottomBar(model: model, environment: environment, sheet: $sheet)
            }
          }
        #endif
    }
    .background {
      if commandsActive && keyboardShortcuts { BrowserTabShortcuts(model: model, sheet: $sheet) }
    }
    // Keyed by the model object: a reopened tab keeps its ID, so the view may be reused.
    .task(id: ObjectIdentifier(model)) { model.activate() }
    .onChange(of: environment.preferences.engine) { model.activate() }
    .focusedSceneValue(\.browserTab, commandsActive ? model : nil)
    .focusedSceneValue(\.browserTabSheet, commandsActive ? $sheet : nil)
    .sheet(item: $sheet) { sheet in sheetContent(sheet) }
    // A container, so the tab's identifier does not replace its controls' own.
    .accessibilityElement(children: .contain)
    #if os(iOS)
      .toolbarVisibility(replacesNavigationBar ? .hidden : .automatic, for: .navigationBar)
    #endif
    .accessibilityIdentifier("browser.tab")
  }

  #if os(iOS)
    /// On iPhone the address row stands in for the app's navigation bar.
    private var replacesNavigationBar: Bool {
      sizeClass == .compact && showSessions != nil && tabsButton != nil
    }
  #endif

  @ViewBuilder private var toolbar: some View {
    #if os(iOS)
      BrowserTouchTopBar(
        model: model, environment: environment, sheet: $sheet, isCompact: sizeClass == .compact,
        showSessions: replacesNavigationBar ? showSessions : nil,
        tabsButton: replacesNavigationBar ? tabsButton : nil)
    #else
      BrowserTabToolbar(model: model, environment: environment, sheet: $sheet)
    #endif
  }

  #if os(macOS)
    /// The Mac's load progress under the toolbar; the touch pill draws its own.
    private var progress: some View {
      ProgressView(value: model.isLoading ? max(0.05, model.estimatedProgress) : 0)
        .progressViewStyle(.linear)
        .frame(height: 2)
        .opacity(model.isLoading ? 1 : 0)
        .accessibilityIdentifier("browser.progress")
    }
  #endif

  private func open(_ url: URL, newTab: Bool) {
    if newTab {
      environment.openTab(url: url, profileID: model.profileID, opener: model)
    } else {
      model.load(url)
    }
  }

  @ViewBuilder private func sheetContent(_ sheet: BrowserTabSheet) -> some View {
    switch sheet {
    case .importTabs: BrowserTabImportView(environment: environment, opener: model)
    case .history:
      BrowserHistoryView(store: environment.history(for: model.profileID), open: open) {
        self.sheet = .clearData
      }
    case .bookmarks:
      BrowserBookmarksManagerView(store: environment.bookmarks(for: model.profileID), open: open)
    case .clearData:
      BrowserClearDataView(environment: environment, profileID: model.profileID)
    case .profiles:
      BrowserProfileManagerView(environment: environment)
    case .siteSettings:
      BrowserSiteSettingsView(
        store: environment.presenter.permissionStore, profile: model.browserProfile)
    case .downloads:
      VStack(spacing: 0) {
        BrowserDownloadsView(
          center: environment.presenter.downloadCenter,
          settings: environment.presenter.downloadSettings,
          profileIdentifier: model.browserProfile.identifier)
        BrowserSheetDoneButton()
      }
      .browserSheetFrame(width: 420, height: 360)
    }
  }
}

/// Sheets a browser tab shows.
public enum BrowserTabSheet: String, Identifiable, Sendable {
  case history, bookmarks, importTabs, clearData, profiles, siteSettings, downloads

  /// Identity.
  public var id: String { rawValue }
}

struct BrowserSheetDoneButton: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    HStack {
      Spacer()
      Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
    }
    .padding(10)
  }
}

struct BrowserTabErrorBanner: View {
  let error: BrowserError
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
        .lineLimit(3)
      Button("Dismiss", systemImage: "xmark", action: dismiss)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }
    .font(.callout)
    .padding(8)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    .padding()
    .accessibilityIdentifier("browser.tab.errorBanner")
  }
}

/// The find bar: field, match count, previous/next, case toggle, done.
struct BrowserFindBar: View {
  let model: BrowserTabModel
  @Environment(\.browserTabCommandsActive) private var commandsActive
  @FocusState private var focused: Bool
  @State private var selection: TextSelection?

  var body: some View {
    @Bindable var find = model.find
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("Find in page", text: $find.query, selection: $selection)
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: 280)
        .focused($focused)
        .onSubmit { Task { await model.findNext(forward: true) } }
        .onChange(of: find.query) { Task { await model.findNext(forward: true) } }
        .accessibilityIdentifier("browser.find.field")
      Text(matchText)
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("browser.find.count")
      Button("Previous", systemImage: "chevron.up") {
        Task { await model.findNext(forward: false) }
      }
      Button("Next", systemImage: "chevron.down") { Task { await model.findNext(forward: true) } }
      Toggle("Match Case", isOn: $find.caseSensitive)
        .toggleStyle(.button)
        .onChange(of: find.caseSensitive) { Task { await model.findNext(forward: true) } }
      Spacer()
      Button("Done") { model.hideFindBar() }
        .keyboardShortcut(commandsActive ? .cancelAction : nil)
        .accessibilityIdentifier("browser.find.done")
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .onAppear {
      guard commandsActive else { return }
      focused = true
      if model.find.selectAllRequest > 0 { selectQuery() }
    }
    .onChange(of: model.find.focusRequest) { if commandsActive { focused = true } }
    .onChange(of: model.find.selectAllRequest) { selectQuery() }
    .onChange(of: focused) { model.find.isFieldFocused = focused }
    .accessibilityIdentifier("browser.find")
  }

  private var matchText: String {
    Self.matchText(query: model.find.query, result: model.find.result)
  }

  /// Selects the whole query, so typing replaces a seeded one.
  private func selectQuery() {
    let query = model.find.query
    selection = TextSelection(range: query.startIndex..<query.endIndex)
  }

  /// What the count beside the field says.
  static func matchText(query: String, result: BrowserFindResult?) -> String {
    guard !query.isEmpty, let result else { return "" }
    guard result.matchFound else { return "No matches" }
    if let count = result.matchCount {
      return "\(result.activeMatch ?? 1) of \(count)"
    }
    return "Found"
  }
}

/// Hidden buttons that carry the tab's keyboard shortcuts.
struct BrowserTabShortcuts: View {
  let model: BrowserTabModel
  @Binding var sheet: BrowserTabSheet?

  private func findAgain(forward: Bool) {
    Task { await model.findNext(forward: forward) }
  }

  var body: some View {
    ZStack {
      shortcut("Open Location", "l") { model.focusOmnibox() }
      shortcut("Find", "f") { model.findSeedingSelection() }
      shortcut("Find Next", "g") { findAgain(forward: true) }
      shortcut("Find Previous", "g", [.command, .shift]) { findAgain(forward: false) }
      shortcut("Zoom In", "=") { model.zoomIn() }
      shortcut("Zoom In", "+") { model.zoomIn() }
      shortcut("Zoom Out", "-") { model.zoomOut() }
      shortcut("Actual Size", "0") { model.resetZoom() }
      shortcut("Reset Text Size", "0", .control) { model.resetZoom() }
      shortcut("Reload", "r") { model.reload() }
      shortcut("Hard Reload", "r", [.command, .shift]) { model.reloadIgnoringCache() }
      shortcut("Developer Tools", "i", [.command, .option]) { model.showDevTools() }
      shortcut("Print", "p") { model.printPage() }
      shortcut("View Source", "u", [.command, .option]) { model.viewSource() }
      shortcut("Bookmark", "d") { model.toggleBookmark() }
      shortcut("History", "y") { sheet = .history }
    }
    .frame(width: 0, height: 0)
    .opacity(0)
    .accessibilityHidden(true)
  }

  private func shortcut(
    _ title: String, _ key: Character, _ modifiers: EventModifiers = .command,
    action: @escaping () -> Void
  ) -> some View {
    Button(title, action: action)
      .keyboardShortcut(KeyEquivalent(key), modifiers: modifiers)
  }
}

extension EnvironmentValues {
  /// Whether this browser page owns the window’s browser commands.
  @Entry public var browserTabCommandsActive = true
}

extension FocusedValues {
  /// The browser tab whose content has focus, for `BrowserTabCommands`.
  @Entry public var browserTab: BrowserTabModel?
  /// The focused browser tab's sheet, for `BrowserTabCommands`.
  @Entry public var browserTabSheet: Binding<BrowserTabSheet?>?
}
