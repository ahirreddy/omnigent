import OmnigentPlatform
public import SwiftUI

/// Settings > Appearance > Transcript: Style (Chat or CLI), Output rendering and Content width
/// for that style, and the CLI font size or the chat text size.
public struct TranscriptSettingsSection: View {
  @Bindable private var preferences: TranscriptPreferences
  @Environment(\.hasDeviceHinge) private var hasHinge

  /// Creates the section.
  /// - Parameter preferences: The device's transcript preferences.
  public init(preferences: TranscriptPreferences) {
    self.preferences = preferences
  }

  /// The section.
  public var body: some View {
    Section {
      Picker("Style", selection: $preferences.style) {
        ForEach(TranscriptStyle.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("settings.transcript-style")
      .settingsSearchAnchor("settings.transcript-style")
      Picker("Output rendering", selection: $preferences.outputRendering) {
        ForEach(OutputRendering.allCases) { Text($0.title).tag($0) }
      }
      .accessibilityIdentifier("settings.output-rendering")
      .settingsSearchAnchor("settings.output-rendering")
      Picker(
        "Content width",
        selection: Binding(
          get: { preferences.contentWidth(for: preferences.style, hasHinge: hasHinge) },
          set: { preferences.contentWidth = $0 })
      ) {
        ForEach(TranscriptContentWidth.allCases) { Text($0.title).tag($0) }
      }
      .accessibilityIdentifier("settings.content-width")
      .settingsSearchAnchor("settings.content-width")
      if preferences.style == .cli {
        LabeledContent("CLI font size") {
          Stepper(
            "\(Int(preferences.fontSize)) pt", value: $preferences.fontSize,
            in: TranscriptAppearance.fontSizes, step: 1)
        }
        .accessibilityIdentifier("settings.cli-font-size")
      } else {
        LabeledContent("Text size") {
          Stepper(
            "\(Int(preferences.chatFontSize)) pt", value: $preferences.chatFontSize,
            in: TranscriptAppearance.chatFontSizes, step: 1)
        }
        .accessibilityIdentifier("settings.chat-font-size")
      }
    } header: {
      Text("Transcript")
    } footer: {
      VStack(alignment: .leading, spacing: 4) {
        Text(
          preferences.style == .cli
            ? "CLI shows the conversation like a terminal. Copy, Fork and other actions appear "
              + "on \(Self.revealGesture)."
            : "Chat shows your messages in bubbles on the right.")
        Text(preferences.outputRendering.detail)
        Text("Output rendering and width are remembered separately for each style.")
        ForEach(preferences.readErrors, id: \.description) { error in
          Label(error.description, systemImage: "exclamationmark.triangle")
            .foregroundStyle(Theme.warning)
        }
      }
    }
  }
}

extension TranscriptSettingsSection {
  /// How a CLI block's actions are revealed on this platform.
  static var revealGesture: String {
    #if os(macOS)
      "hover"
    #else
      "long press"
    #endif
  }
}

/// The key window's transcript controls, for the View menu and the session title menu. A class
/// that holds no closures: SwiftUI compares it by identity, so readers update only when the host
/// makes a new one. As a struct the environment saw it change on every bar update, which kept
/// iPad's conversation toolbar relaying out (a busy loop).
public final class TranscriptWindowControls: Equatable {
  /// The window's style.
  public let style: TranscriptStyle
  /// The device preferences (output rendering, width).
  public let preferences: TranscriptPreferences
  let window: TranscriptWindowStyleStore
  let hasHinge: Bool

  /// Creates the controls.
  /// - Parameters:
  ///   - style: The window's style.
  ///   - preferences: The device preferences.
  ///   - window: The window's style store.
  ///   - hasHinge: Whether the device has a hinge.
  init(
    style: TranscriptStyle, preferences: TranscriptPreferences, window: TranscriptWindowStyleStore,
    hasHinge: Bool = false
  ) {
    self.style = style
    self.preferences = preferences
    self.window = window
    self.hasHinge = hasHinge
  }

  /// Changes the active transcript style by the requested number of points.
  func adjustTextSize(by delta: Double) {
    if style == .cli {
      let range = TranscriptAppearance.fontSizes
      preferences.fontSize = min(
        max(preferences.fontSize + delta, range.lowerBound), range.upperBound)
    } else {
      let range = TranscriptAppearance.chatFontSizes
      preferences.chatFontSize = min(
        max(preferences.chatFontSize + delta, range.lowerBound), range.upperBound)
    }
  }

  /// Restores the default size for this window's active transcript style.
  public func resetTextSize() {
    if style == .cli {
      preferences.fontSize = TranscriptAppearance.defaultFontSize
    } else {
      preferences.chatFontSize = TranscriptAppearance.defaultChatFontSize
    }
  }

  /// Sets the window's style without changing the device default.
  /// - Parameter style: The style.
  @MainActor public func setStyle(_ style: TranscriptStyle) {
    window.setStyle(style == preferences.style ? "" : style.rawValue)
  }

  /// Equal when they show the same style for the same window and preferences.
  public static func == (lhs: TranscriptWindowControls, rhs: TranscriptWindowControls) -> Bool {
    lhs.style == rhs.style && lhs.preferences === rhs.preferences && lhs.window === rhs.window
      && lhs.hasHinge == rhs.hasHinge
  }
}

/// Writes a window's style to its scene storage; one per window, kept across updates.
@MainActor
final class TranscriptWindowStyleStore {
  /// The scene storage's binding, refreshed by the host on each update.
  var storage: Binding<String>?

  func setStyle(_ rawValue: String) { storage?.wrappedValue = rawValue }
}

extension FocusedValues {
  /// The key window's transcript controls.
  @Entry public var transcriptWindow: TranscriptWindowControls?
}

extension EnvironmentValues {
  /// This window's transcript controls, for in-window menus (the session title menu).
  @Entry var transcriptWindow: TranscriptWindowControls?
}

extension View {
  /// Applies the device's transcript preferences, with this window's own style when it chose
  /// one from the View menu (kept with the window's scene), and publishes the window's controls.
  /// - Parameter preferences: The device's transcript preferences.
  /// - Returns: The view.
  public func transcriptAppearance(from preferences: TranscriptPreferences) -> some View {
    modifier(TranscriptAppearanceHost(preferences: preferences))
  }
}

private struct TranscriptAppearanceHost: ViewModifier {
  let preferences: TranscriptPreferences
  @Environment(\.hasDeviceHinge) private var hasHinge
  /// The window's style; empty follows the device setting.
  @SceneStorage("omnigent.transcript-style") private var windowStyle = ""
  @State private var store = TranscriptWindowStyleStore()

  func body(content: Content) -> some View {
    let override = TranscriptStyle(rawValue: windowStyle)
    let appearance = preferences.appearance(style: override, hasHinge: hasHinge)
    store.storage = $windowStyle
    let controls = TranscriptWindowControls(
      style: appearance.style, preferences: preferences, window: store, hasHinge: hasHinge)
    return
      content
      .transcriptAppearance(appearance)
      .environment(\.transcriptWindow, controls)
      .focusedSceneValue(\.transcriptWindow, controls)
  }
}

/// View menu items: this window's transcript style, and the output rendering and content width
/// for that style. Add with `.commands { TranscriptCommands() }`.
public struct TranscriptCommands: Commands {
  @WindowCommandValue(\.transcriptWindow) private var window

  private let textSizeShortcuts: Bool

  /// Creates the commands. Disable text-size shortcuts while the focused content handles zoom.
  public init(textSizeShortcuts: Bool = true) {
    self.textSizeShortcuts = textSizeShortcuts
  }

  /// The menu items.
  public var body: some Commands {
    CommandGroup(before: .toolbar) {
      if let window { TranscriptMenuItems(window: window, textSizeShortcuts: textSizeShortcuts) }
    }
  }
}

/// The View menu's transcript pickers for the key window.
struct TranscriptMenuItems: View {
  let window: TranscriptWindowControls
  var textSizeShortcuts = true

  var body: some View {
    Picker(
      "Transcript Style",
      selection: Binding(get: { window.style }, set: { window.setStyle($0) })
    ) {
      ForEach(TranscriptStyle.allCases) { Text($0.title).tag($0) }
    }
    Picker(
      "Output Rendering",
      selection: Binding(
        get: { window.preferences.outputRendering(for: window.style) },
        set: { window.preferences.setOutputRendering($0, for: window.style) })
    ) {
      ForEach(OutputRendering.allCases) { Text($0.title).tag($0) }
    }
    Picker(
      "Content Width",
      selection: Binding(
        get: { window.preferences.contentWidth(for: window.style, hasHinge: window.hasHinge) },
        set: { window.preferences.setContentWidth($0, for: window.style) })
    ) {
      ForEach(TranscriptContentWidth.allCases) { Text($0.title).tag($0) }
    }
    #if os(macOS)
      Divider()
      Button("Increase Text Size") { window.adjustTextSize(by: 1) }
        .keyboardShortcut(textSizeShortcuts ? KeyboardShortcut("+", modifiers: .command) : nil)
      Button("Decrease Text Size") { window.adjustTextSize(by: -1) }
        .keyboardShortcut(textSizeShortcuts ? KeyboardShortcut("-", modifiers: .command) : nil)
    #endif
    Divider()
  }
}

/// Settings › Appearance as its own screen, for iPhone and iPad (the Mac has a Settings window):
/// Mode, Terminal theme, Transcript and Color theme.
public struct AppearanceSettingsView: View {
  private let preferences: ThemePreferences
  @Environment(\.dismiss) private var dismiss

  /// Creates the screen.
  /// - Parameter preferences: The device's appearance preferences.
  public init(preferences: ThemePreferences) {
    self.preferences = preferences
  }

  /// The screen.
  public var body: some View {
    NavigationStack {
      Form { ThemeSettingsView(preferences: preferences) }
        .formStyle(.grouped)
        .navigationTitle("Appearance")
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
              .accessibilityIdentifier("appearance-done")
          }
        }
    }
    .accessibilityIdentifier("appearance-settings")
  }
}

/// Opens Settings › Appearance: a sheet on iPhone and iPad, the window's Settings page on the Mac.
/// Like ``TranscriptWindowControls`` it holds no closure, so it stays equal across updates.
public struct OpenAppearanceSettingsAction: Equatable {
  let presenter: AppearanceSettingsPresenter

  /// Creates the action, for a host that shows Appearance in its own Settings screen.
  /// - Parameter presenter: The host's presenter.
  public init(presenter: AppearanceSettingsPresenter) {
    self.presenter = presenter
  }

  /// Opens the settings.
  @MainActor public func callAsFunction() { presenter.open?() }

  /// Equal for the same scene's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}

/// Presents a scene's Appearance settings; the host refreshes ``open`` on each update.
@MainActor
public final class AppearanceSettingsPresenter {
  /// Shows the settings.
  public var open: (@MainActor () -> Void)?

  /// Creates a presenter.
  public init() {}
}

extension EnvironmentValues {
  /// Opens Settings › Appearance. Set by ``SwiftUICore/View/appearanceSettings(_:)``; `nil`
  /// hides the menu items.
  @Entry public var openAppearanceSettings: OpenAppearanceSettingsAction?
  /// The device's appearance preferences, for a Settings screen below
  /// ``SwiftUICore/View/appearanceSettings(_:)``.
  @Entry public var themePreferences: ThemePreferences?
}

extension View {
  /// Applies the device's transcript preferences (see ``transcriptAppearance(from:)``) and
  /// makes Settings › Appearance reachable from the menus below.
  /// - Parameter preferences: The device's appearance preferences.
  /// - Returns: The view.
  public func appearanceSettings(_ preferences: ThemePreferences) -> some View {
    modifier(AppearanceSettingsHost(preferences: preferences))
  }
}

private struct AppearanceSettingsHost: ViewModifier {
  let preferences: ThemePreferences
  @State private var presenter = AppearanceSettingsPresenter()
  #if os(macOS)
    @Environment(\.openSettingsPage) private var openSettingsPage
  #else
    @State private var isPresented = false
  #endif

  func body(content: Content) -> some View {
    presenter.open = open
    return
      content
      .transcriptAppearance(from: preferences.transcript)
      .environment(\.openAppearanceSettings, OpenAppearanceSettingsAction(presenter: presenter))
      .environment(\.themePreferences, preferences)
      #if os(iOS)
        .sheet(isPresented: $isPresented) {
          AppearanceSettingsView(preferences: preferences)
        }
      #endif
  }

  private var open: @MainActor () -> Void {
    #if os(macOS)
      { openSettingsPage?() }
    #else
      { isPresented = true }
    #endif
  }
}

/// What the session title menu's transcript items need, from the hosts above.
struct TranscriptTitleMenu: Equatable {
  let window: TranscriptWindowControls?
  let openAppearance: OpenAppearanceSettingsAction?
}

/// The session title menu's Transcript Style switch and Appearance item, as plain buttons in
/// the caller's builder: a picker, or a view of its own, in the navigation bar's title menu
/// keeps UIKit rebuilding the menu on iPhone (a busy loop).
/// - Parameter menu: This window's controls.
/// - Returns: The items.
@MainActor @ViewBuilder
func transcriptTitleMenuItems(_ menu: TranscriptTitleMenu) -> some View {
  if let window = menu.window {
    let next = window.style.toggled
    Button(
      next == .cli ? "Use CLI Style" : "Use Chat Style",
      systemImage: next == .cli ? "apple.terminal" : "bubble.left.and.text.bubble.right"
    ) {
      window.setStyle(next)
    }
    .accessibilityIdentifier("title-menu-transcript-style")
  }
  if let openAppearance = menu.openAppearance {
    Button("Appearance\u{2026}", systemImage: "paintpalette") { openAppearance() }
      .accessibilityIdentifier("title-menu-appearance")
  }
}
