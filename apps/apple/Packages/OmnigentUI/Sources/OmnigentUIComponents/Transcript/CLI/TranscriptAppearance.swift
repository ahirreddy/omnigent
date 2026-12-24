public import Foundation
public import Observation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Device-local transcript preferences, stored in `UserDefaults` beside the theme keys: the
/// style, and per style the content width and output rendering, plus the CLI font size and the
/// chat text size.
@Observable
public final class TranscriptPreferences {
  /// `omnigent:transcript-style`: `chat` or `cli`.
  public static let styleKey = "omnigent:transcript-style"
  /// `omnigent:cli-font-size`: points.
  public static let fontSizeKey = "omnigent:cli-font-size"
  /// `omnigent:chat-font-size`: points.
  public static let chatFontSizeKey = "omnigent:chat-font-size"

  /// The content width key for `style`.
  /// - Parameter style: A transcript style.
  /// - Returns: `omnigent:<style>-content-width`.
  public static func widthKey(_ style: TranscriptStyle) -> String {
    "omnigent:\(style.rawValue)-content-width"
  }

  /// The output rendering key for `style`.
  /// - Parameter style: A transcript style.
  /// - Returns: `omnigent:<style>-output-rendering`.
  public static func renderingKey(_ style: TranscriptStyle) -> String {
    "omnigent:\(style.rawValue)-output-rendering"
  }

  /// Chat or CLI.
  public var style: TranscriptStyle {
    didSet { defaults.set(style.rawValue, forKey: Self.styleKey) }
  }
  /// The CLI font size, in points; ``appearance(style:)`` clamps it to the supported range.
  public var fontSize: Double {
    didSet { defaults.set(fontSize, forKey: Self.fontSizeKey) }
  }
  /// The chat text size, in points; ``appearance(style:)`` clamps it to the supported range.
  public var chatFontSize: Double {
    didSet { defaults.set(chatFontSize, forKey: Self.chatFontSizeKey) }
  }
  /// Problems found reading stored values, for Settings to show.
  public private(set) var readErrors: [ThemePreferences.ReadError] = []

  private var widths: [TranscriptStyle: TranscriptContentWidth]
  private var renderings: [TranscriptStyle: OutputRendering]
  private let defaults: UserDefaults

  /// Loads preferences.
  /// - Parameter defaults: The store; `standard` by default.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    var errors: [ThemePreferences.ReadError] = []
    func read<Value: RawRepresentable<String>>(_ key: String, as _: Value.Type) -> Value? {
      guard let stored = defaults.string(forKey: key) else { return nil }
      guard let value = Value(rawValue: stored) else {
        errors.append(.malformed(key: key))
        return nil
      }
      return value
    }
    style = read(Self.styleKey, as: TranscriptStyle.self) ?? .chat
    var widths: [TranscriptStyle: TranscriptContentWidth] = [:]
    var renderings: [TranscriptStyle: OutputRendering] = [:]
    for style in TranscriptStyle.allCases {
      widths[style] = read(Self.widthKey(style), as: TranscriptContentWidth.self)
      renderings[style] = read(Self.renderingKey(style), as: OutputRendering.self)
    }
    self.widths = widths
    self.renderings = renderings
    func readSize(_ key: String, in range: ClosedRange<Double>, default value: Double) -> Double {
      guard let stored = defaults.object(forKey: key) else { return value }
      guard let size = stored as? Double, range.contains(size) else {
        errors.append(.malformed(key: key))
        return value
      }
      return size
    }
    fontSize = readSize(
      Self.fontSizeKey, in: TranscriptAppearance.fontSizes,
      default: TranscriptAppearance.defaultFontSize)
    chatFontSize = readSize(
      Self.chatFontSizeKey, in: TranscriptAppearance.chatFontSizes,
      default: TranscriptAppearance.defaultChatFontSize)
    readErrors = errors
  }

  /// The content width for `style`: the stored choice or the style's default.
  /// - Parameters:
  ///   - style: A transcript style.
  ///   - hasHinge: Whether the device uses its full pane for the default chat width.
  /// - Returns: The width.
  public func contentWidth(for style: TranscriptStyle, hasHinge: Bool = false)
    -> TranscriptContentWidth
  {
    widths[style] ?? (hasHinge ? .edgeToEdge : .defaultValue(for: style))
  }

  /// Stores the content width for `style`.
  /// - Parameters:
  ///   - width: The width.
  ///   - style: A transcript style.
  public func setContentWidth(_ width: TranscriptContentWidth, for style: TranscriptStyle) {
    widths[style] = width
    defaults.set(width.rawValue, forKey: Self.widthKey(style))
  }

  /// The output rendering for `style`: the stored choice or the style's default.
  /// - Parameter style: A transcript style.
  /// - Returns: The rendering.
  public func outputRendering(for style: TranscriptStyle) -> OutputRendering {
    renderings[style] ?? .defaultValue(for: style)
  }

  /// Stores the output rendering for `style`.
  /// - Parameters:
  ///   - rendering: The rendering.
  ///   - style: A transcript style.
  public func setOutputRendering(_ rendering: OutputRendering, for style: TranscriptStyle) {
    renderings[style] = rendering
    defaults.set(rendering.rawValue, forKey: Self.renderingKey(style))
  }

  /// The content width of the current style.
  public var contentWidth: TranscriptContentWidth {
    get { contentWidth(for: style) }
    set { setContentWidth(newValue, for: style) }
  }

  /// The output rendering of the current style.
  public var outputRendering: OutputRendering {
    get { outputRendering(for: style) }
    set { setOutputRendering(newValue, for: style) }
  }

  /// The appearance to render with, optionally with a window's own style.
  /// - Parameters:
  ///   - override: A per-window style; the stored style when `nil`.
  ///   - hasHinge: Whether the device has a hinge.
  /// - Returns: The resolved appearance.
  public func appearance(style override: TranscriptStyle? = nil, hasHinge: Bool = false)
    -> TranscriptAppearance
  {
    let style = override ?? style
    return TranscriptAppearance(
      style: style, contentWidth: contentWidth(for: style, hasHinge: hasHinge),
      outputRendering: outputRendering(for: style), fontSize: fontSize,
      chatFontSize: chatFontSize)
  }
}

// MARK: - TranscriptAppearance

/// How the transcript lays out turns.
nonisolated public enum TranscriptStyle: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// User bubbles on the right, prose on the left (the default).
  case chat
  /// A terminal look: user input in full-width bands, `•` output blocks, monospaced text.
  case cli

  /// The style itself.
  public var id: Self { self }

  /// The display title.
  public var title: String {
    switch self {
    case .chat: "Chat"
    case .cli: "CLI"
    }
  }

  /// The other style.
  public var toggled: Self { self == .chat ? .cli : .chat }
}

/// How wide the transcript, dock and composer may grow.
nonisolated public enum TranscriptContentWidth: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// A comfortable reading column.
  case reading
  /// A wider column for tables and code.
  case wide
  /// The full width of the window, with modest padding.
  case edgeToEdge

  /// The width itself.
  public var id: Self { self }

  /// The display title.
  public var title: String {
    switch self {
    case .reading: "Reading column"
    case .wide: "Wide"
    case .edgeToEdge: "Edge to edge"
    }
  }

  /// The column's maximum width.
  @MainActor public var maxWidth: CGFloat {
    switch self {
    case .reading: Theme.transcriptWidth
    case .wide: 1_080
    case .edgeToEdge: .infinity
    }
  }

  /// The default for `style`.
  /// - Parameter style: A transcript style.
  /// - Returns: Reading column for chat, edge to edge for CLI.
  public static func defaultValue(for style: TranscriptStyle) -> Self {
    style == .cli ? .edgeToEdge : .reading
  }
}

/// How agent output text renders.
nonisolated public enum OutputRendering: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// The text exactly as emitted, monospaced, with light syntax tinting only.
  case plain
  /// Terminal-style markdown: literal heading markers, accent colors, ruled tables.
  case styled
  /// The chat view's rich markdown: code cards, tables, typeset headings.
  case rich

  /// The rendering itself.
  public var id: Self { self }

  /// The display title.
  public var title: String {
    switch self {
    case .plain: "Plain"
    case .styled: "Styled"
    case .rich: "Rich"
    }
  }

  /// A one-line explanation for Settings.
  public var detail: String {
    switch self {
    case .plain: "Exactly as the agent wrote it, with light syntax tinting."
    case .styled: "Terminal-style formatting: accent headings, colored code, ruled tables."
    case .rich: "Formatted like chat: typeset headings, code cards and tables."
    }
  }

  /// The default for `style`.
  /// - Parameter style: A transcript style.
  /// - Returns: Styled for CLI, as a terminal agent renders markdown; rich for chat.
  public static func defaultValue(for style: TranscriptStyle) -> Self {
    style == .cli ? .styled : .rich
  }
}

/// The resolved transcript presentation a window renders with.
nonisolated public struct TranscriptAppearance: Hashable, Sendable {
  /// The CLI font size range, in points.
  public static let fontSizes: ClosedRange<Double> = 10...22
  #if os(macOS)
    /// The default CLI font size: the Mac terminal's.
    public static let defaultFontSize: Double = 13
  #else
    /// The default CLI font size, before Dynamic Type.
    public static let defaultFontSize: Double = 15
  #endif

  /// The chat text size range, in points.
  public static let chatFontSizes: ClosedRange<Double> = 12...24
  /// The default chat text size, before Dynamic Type.
  public static let defaultChatFontSize = Double(TypeRamp.defaultBody)

  /// The CLI monospaced font size, in points.
  public var fontSize: Double
  /// The chat prose size, in points; headings and code scale with it (``TypeRamp``).
  public var chatFontSize: Double
  /// Chat or CLI.
  public var style: TranscriptStyle
  /// The column width.
  public var contentWidth: TranscriptContentWidth
  /// How agent output renders.
  public var outputRendering: OutputRendering

  /// Creates an appearance; widths and renderings default per style.
  /// - Parameters:
  ///   - style: Chat or CLI.
  ///   - contentWidth: Column width; the style's default when `nil`.
  ///   - outputRendering: Output rendering; the style's default when `nil`.
  ///   - fontSize: CLI font size.
  ///   - chatFontSize: Chat text size.
  public init(
    style: TranscriptStyle = .chat, contentWidth: TranscriptContentWidth? = nil,
    outputRendering: OutputRendering? = nil, fontSize: Double = Self.defaultFontSize,
    chatFontSize: Double = Self.defaultChatFontSize
  ) {
    self.style = style
    self.contentWidth = contentWidth ?? .defaultValue(for: style)
    self.outputRendering = outputRendering ?? .defaultValue(for: style)
    self.fontSize = min(max(fontSize, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
    self.chatFontSize = min(
      max(chatFontSize, Self.chatFontSizes.lowerBound), Self.chatFontSizes.upperBound)
  }

  /// CLI style is on.
  public var isCLI: Bool { style == .cli }
}

extension NativeViewContext {
  private enum AppearanceKey: NativeContextKey {
    static let defaultValue = TranscriptAppearance()
  }

  /// Typography, content width and chat or CLI style selected for this pane.
  public var transcriptAppearance: TranscriptAppearance {
    get { self[AppearanceKey.self] }
    set { self[AppearanceKey.self] = newValue }
  }
}

// MARK: - TranscriptSettings

/// The key window's controls, shared by the View and session title menus.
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

extension NativeViewContext {
  /// Opens Settings › Appearance. Supplied by the window, `nil`
  /// hides the menu items.
  public var openAppearanceSettings: OpenAppearanceSettingsAction? {
    get { self[OpenAppearanceSettingsOption.self] }
    set { self[OpenAppearanceSettingsOption.self] = newValue }
  }

  private enum OpenAppearanceSettingsOption: NativeContextKey {
    static let defaultValue: OpenAppearanceSettingsAction? = nil
  }
  /// The current device preferences used by the Settings screen.
  public var themePreferences: ThemePreferences? {
    get { self[ThemePreferencesOption.self] }
    set { self[ThemePreferencesOption.self] = newValue }
  }

  private enum ThemePreferencesOption: NativeContextKey {
    static let defaultValue: ThemePreferences? = nil
  }
}

extension NativeViewContext {
  /// Applies this window's transcript settings and connects its Appearance command.
  public mutating func appearanceSettings(_ preferences: ThemePreferences) {
    transcriptAppearance(from: preferences.transcript)
    themePreferences = preferences
    let presenter = openAppearanceSettings?.presenter ?? AppearanceSettingsPresenter()
    #if os(macOS)
      presenter.open = { [openSettingsPage] in openSettingsPage?() }
    #else
      var context = self
      context.openAppearanceSettings = nil
      presenter.open = {
        context.presentSheet("Appearance") { sheet in
          AppearanceSettingsView(preferences: preferences).makeView(in: sheet)
        }
      }
    #endif
    openAppearanceSettings = OpenAppearanceSettingsAction(presenter: presenter)
  }
}

/// Transcript actions for the session title menu.
struct TranscriptTitleMenu: Equatable {
  let window: TranscriptWindowControls?
  let openAppearance: OpenAppearanceSettingsAction?
}

@MainActor
func transcriptTitleMenuItems(_ menu: TranscriptTitleMenu) -> [TabMenuEntry] {
  var entries: [TabMenuEntry] = []
  if let window = menu.window {
    let next = window.style.toggled
    entries.append(
      .action(
        .init(
          title: next == .cli ? "Use CLI Style" : "Use Chat Style",
          symbol: next == .cli ? "apple.terminal" : "bubble.left.and.text.bubble.right",
          identifier: "title-menu-transcript-style", run: { window.setStyle(next) })))
  }
  if let openAppearance = menu.openAppearance {
    entries.append(
      .action(
        .init(
          title: "Appearance…", symbol: "paintpalette",
          identifier: "title-menu-appearance", run: { openAppearance() })))
  }
  return entries
}

// MARK: - TranscriptSettingsSection

/// Transcript options for each style, including its own output, width and type size.
public struct TranscriptSettingsSection: SettingsContent {
  private let preferences: TranscriptPreferences

  /// Binds the transcript controls to the supplied device preferences.
  public init(preferences: TranscriptPreferences) {
    self.preferences = preferences
  }

  /// Creates the transcript style, width, output and type controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let column = SettingsColumn(in: context)
    let options = NativeValue.constant(preferences)
    let style = column.choice(
      "Style", identifier: "settings.transcript-style",
      selection: options.style, segmented: true, choices: TranscriptStyle.allCases, title: \.title)
    let rendering = column.choice(
      "Output rendering", identifier: "settings.output-rendering",
      selection: options.outputRendering, choices: OutputRendering.allCases, title: \.title)
    let width = NativeValue(
      get: { preferences.contentWidth(for: preferences.style, hasHinge: context.hasDeviceHinge) },
      set: { preferences.contentWidth = $0 })
    let contentWidth = column.choice(
      "Content width", identifier: "settings.content-width",
      selection: width, choices: TranscriptContentWidth.allCases, title: \.title)
    let cli = column.pointSize(
      "CLI font size", identifier: "settings.cli-font-size",
      value: options.fontSize, range: TranscriptAppearance.fontSizes)
    let chat = column.pointSize(
      "Text size", identifier: "settings.chat-font-size",
      value: options.chatFontSize, range: TranscriptAppearance.chatFontSizes)
    let size = NativeSlot(frame: .zero)
    let footer = contentLabel("", font: context.font(.caption1), color: .secondaryText)
    let group = settingsGroup(
      "Transcript", in: context, rows: [style, rendering, contentWidth, size])
    group.append(footer)
    let warnings = NativeSlot(frame: .zero)
    group.append(warnings)
    column.onUpdate { values in
      let isCLI = preferences.style == .cli
      size.content = isCLI ? cli : chat
      let message =
        isCLI
        ? "CLI shows the conversation like a terminal. Copy, Fork and other actions appear on \(Self.revealGesture)."
        : "Chat shows your messages in bubbles on the right."
      footer.setContent(
        [
          message, preferences.outputRendering.detail,
          "Output rendering and width are remembered separately for each style.",
        ].joined(separator: "\n"))
      values.showSettingsErrors(preferences.readErrors, in: warnings)
    }
    column.stack.append(group)
    column.apply(context)
    return column
  }

  /// Applies the current preferences to the existing transcript controls.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SettingsColumn)?.apply(context)
  }

  static var revealGesture: String {
    #if os(macOS)
      "hover"
    #else
      "long press"
    #endif
  }
}

extension NativeViewContext {
  func showSettingsErrors(_ errors: [ThemePreferences.ReadError], in slot: NativeSlot) {
    slot.isHidden = errors.isEmpty
    if !errors.isEmpty {
      slot.content = NativeStack(
        spacing: 4,
        views: errors.map {
          contentCaption(
            $0.description, symbol: "exclamationmark.triangle", in: self,
            color: .systemOrange)
        })
    }
  }
}

/// The standalone Appearance page, presented in a sheet or embedded beside the Mac sidebar.
public struct AppearanceSettingsView: SettingsContent {
  private let theme: ThemeSettingsView

  /// Creates an appearance page with optional settings import and export.
  public init(preferences: ThemePreferences, includesData: Bool = false) {
    theme = ThemeSettingsView(preferences: preferences, includesData: includesData)
  }

  /// Builds a scrollable page of theme controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let content = theme.makeView(in: context)
    let body = NativeStack(insets: ContentInsets(20), views: [content])
    let scroll = NativeScrollPane(content: body)
    scroll.identify("appearance-settings")
    return scroll
  }

  /// Refreshes the theme controls in the existing scroll view.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let scroll = view as? NativeScrollPane, let content = scroll.content.subviews.first else {
      return
    }
    theme.update(content, in: context)
  }
}

// MARK: - TranscriptWindowStyle

/// Writes a window's style to its owner's storage.
@MainActor @Observable
final class TranscriptWindowStyleStore {
  /// The storage binding, refreshed by the host on each update.
  @ObservationIgnored var storage: NativeValue<String>?
  private var localStyle = ""

  var style: String { storage?.value ?? localStyle }

  func setStyle(_ rawValue: String) {
    if let storage { storage.value = rawValue } else { localStyle = rawValue }
  }
}

extension NativeViewContext {
  /// This window's transcript controls, for in-window menus (the session title menu).
  public var transcriptWindow: TranscriptWindowControls? {
    get { self[TranscriptWindowOption.self] }
    set { self[TranscriptWindowOption.self] = newValue }
  }

  private enum TranscriptWindowOption: NativeContextKey {
    static let defaultValue: TranscriptWindowControls? = nil
  }
  /// Persisted by the owning window as part of restoration.
  public var windowTranscriptStyle: NativeValue<String>? {
    get { self[WindowTranscriptStyleOption.self] }
    set { self[WindowTranscriptStyleOption.self] = newValue }
  }

  private enum WindowTranscriptStyleOption: NativeContextKey {
    static let defaultValue: NativeValue<String>? = nil
  }
}

extension NativeViewContext {
  /// Publishes the style and controls for one window without changing the device default.
  public mutating func transcriptAppearance(from preferences: TranscriptPreferences) {
    let store = transcriptWindow?.window ?? TranscriptWindowStyleStore()
    store.storage = windowTranscriptStyle
    let style = TranscriptStyle(rawValue: store.style)
    let next = preferences.appearance(style: style, hasHinge: hasDeviceHinge)
    transcriptAppearance = next
    let controls = TranscriptWindowControls(
      style: next.style, preferences: preferences, window: store, hasHinge: hasDeviceHinge)
    if controls != transcriptWindow { transcriptWindow = controls }
  }
}

// MARK: - TranscriptMenuItems

#if os(macOS)
  /// Native View menu groups for the key window's transcript.
  public struct TranscriptCommands {
    @WindowCommandValue(\.transcriptWindow) private var window
    private let textSizeShortcuts: Bool

    /// Leave Command-Plus and Command-Minus to a browser while it owns zoom.
    public init(textSizeShortcuts: Bool = true) {
      self.textSizeShortcuts = textSizeShortcuts
    }

    /// Rebuilds the choices from the currently selected window.
    public func append(to menu: NSMenu) {
      guard let window else { return }
      TranscriptMenuItems(window: window, textSizeShortcuts: textSizeShortcuts).append(to: menu)
    }
  }

  private protocol TranscriptMenuChoice: Equatable {
    var title: String { get }
  }

  extension TranscriptStyle: TranscriptMenuChoice {}
  extension OutputRendering: TranscriptMenuChoice {}
  extension TranscriptContentWidth: TranscriptMenuChoice {}

  struct TranscriptMenuItems {
    let window: TranscriptWindowControls
    var textSizeShortcuts = true

    func append(to menu: NSMenu) {
      let preferences = window.preferences
      addPicker(
        "Transcript Style", to: menu, options: TranscriptStyle.allCases,
        selected: window.style, set: window.setStyle)
      addPicker(
        "Output Rendering", to: menu, options: OutputRendering.allCases,
        selected: preferences.outputRendering(for: window.style),
        set: { preferences.setOutputRendering($0, for: window.style) })
      addPicker(
        "Content Width", to: menu, options: TranscriptContentWidth.allCases,
        selected: preferences.contentWidth(for: window.style, hasHinge: window.hasHinge),

        set: { preferences.setContentWidth($0, for: window.style) })
      menu.addItem(.separator())
      add("Increase Text Size", to: menu, key: textSizeShortcuts ? "+" : "") {
        window.adjustTextSize(by: 1)
      }
      add("Decrease Text Size", to: menu, key: textSizeShortcuts ? "-" : "") {
        window.adjustTextSize(by: -1)
      }
      menu.addItem(.separator())
    }

    private func addPicker<Value: TranscriptMenuChoice>(
      _ title: String, to menu: NSMenu, options: [Value], selected: Value,
      set: @escaping @MainActor (Value) -> Void
    ) {
      let submenu = NSMenu(title: title)
      for option in options {
        let item = add(option.title, to: submenu) { set(option) }
        item.state = option == selected ? .on : .off
      }
      menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
    }

    @discardableResult
    private func add(
      _ title: String, to menu: NSMenu, key: String = "",
      action: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      let target = TranscriptMenuAction(action)
      let item = menu.addItem(
        withTitle: title, action: #selector(TranscriptMenuAction.performAction(_:)),
        keyEquivalent: key)
      item.target = target
      item.representedObject = target
      return item
    }
  }
#endif
