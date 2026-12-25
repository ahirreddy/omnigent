public import Foundation
public import Observation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Device-local transcript preferences stored in `UserDefaults`.
@Observable public final class TranscriptPreferences {
  /// `omnigent:transcript-style`: `chat` or `cli`.
  public static let styleKey = "omnigent:transcript-style"
  /// `omnigent:cli-font-size`: points.
  public static let fontSizeKey = "omnigent:cli-font-size"
  /// `omnigent:chat-font-size`: points.
  public static let chatFontSizeKey = "omnigent:chat-font-size"
  /// Content width preference key for `style`.
  public static func widthKey(_ val: TranscriptStyle) -> String {
    "omnigent:\(val.rawValue)-content-width"
  }
  /// Output rendering preference key for `style`.
  public static func renderingKey(_ val: TranscriptStyle) -> String {
    "omnigent:\(val.rawValue)-output-rendering"
  }
  /// Chat or CLI.
  public var style: TranscriptStyle {
    didSet { defaults.set(style.rawValue, forKey: Self.styleKey) }
  }
  /// CLI font size in points.
  public var fontSize: Double { didSet { defaults.set(fontSize, forKey: Self.fontSizeKey) } }
  /// Chat text size in points.
  public var chatFontSize: Double {
    didSet { defaults.set(chatFontSize, forKey: Self.chatFontSizeKey) }
  }
  /// Problems found reading stored values, for Settings to show.
  public private(set) var readErrors: [ThemePreferences.ReadError] = []
  private var widths: [TranscriptStyle: TranscriptContentWidth]
  private var renderings: [TranscriptStyle: OutputRendering]
  private let defaults: UserDefaults
  /// Loads transcript preferences from `defaults`.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    var errors: [ThemePreferences.ReadError] = []
    func read<Value: RawRepresentable<String>>(_ key: String, as _: Value.Type) -> Value? {
      guard let stored = defaults.string(forKey: key) else { return nil }
      if let value = Value(rawValue: stored) { return value }
      errors.append(.malformed(key: key))
      return nil
    }
    func readSize(_ key: String, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
      guard let stored = defaults.object(forKey: key) else { return fallback }
      if let size = stored as? Double, range.contains(size) { return size }
      errors.append(.malformed(key: key))
      return fallback
    }
    style = read(Self.styleKey, as: TranscriptStyle.self) ?? .chat
    var widths: [TranscriptStyle: TranscriptContentWidth] = [:]
    var renderings: [TranscriptStyle: OutputRendering] = [:]
    for style in TranscriptStyle.allCases {
      widths[style] = read(Self.widthKey(style), as: TranscriptContentWidth.self)
      renderings[style] = read(Self.renderingKey(style), as: OutputRendering.self)
    }
    (self.widths, self.renderings) = (widths, renderings)
    let app = TranscriptAppearance.self
    fontSize = readSize(Self.fontSizeKey, app.fontSizes, app.defaultFontSize)
    chatFontSize = readSize(Self.chatFontSizeKey, app.chatFontSizes, app.defaultChatFontSize)
    readErrors = errors
  }
  /// Content width for `style`: the stored choice or the style's default.
  public func contentWidth(for style: TranscriptStyle, hasHinge: Bool = false)
    -> TranscriptContentWidth
  { widths[style] ?? (hasHinge ? .edgeToEdge : .defaultValue(for: style)) }
  /// Stores the content width for `style`.
  public func setContentWidth(_ width: TranscriptContentWidth, for style: TranscriptStyle) {
    widths[style] = width
    defaults.set(width.rawValue, forKey: Self.widthKey(style))
  }
  /// Output rendering for `style`: the stored choice or the style's default.
  public func outputRendering(for style: TranscriptStyle) -> OutputRendering {
    renderings[style] ?? .defaultValue(for: style)
  }
  /// Stores the output rendering for `style`.
  public func setOutputRendering(_ rendering: OutputRendering, for style: TranscriptStyle) {
    renderings[style] = rendering
    defaults.set(rendering.rawValue, forKey: Self.renderingKey(style))
  }
  /// Content width of the current style.
  public var contentWidth: TranscriptContentWidth {
    get { contentWidth(for: style) }
    set { setContentWidth(newValue, for: style) }
  }
  /// Output rendering of the current style.
  public var outputRendering: OutputRendering {
    get { outputRendering(for: style) }
    set { setOutputRendering(newValue, for: style) }
  }
  /// Resolved appearance, optionally overriding the style for a single window.
  public func appearance(style override: TranscriptStyle? = nil, hasHinge: Bool = false)
    -> TranscriptAppearance
  {
    let resolved = override ?? style
    return TranscriptAppearance(
      style: resolved, contentWidth: contentWidth(for: resolved, hasHinge: hasHinge),
      outputRendering: outputRendering(for: resolved), fontSize: fontSize,
      chatFontSize: chatFontSize)
  }
}
/// Visual presentation style for a conversation transcript.
nonisolated public enum TranscriptStyle: String, Hashable, Sendable, CaseIterable, Identifiable {
  case chat, cli
  /// The style itself.
  public var id: Self { self }
  /// Display title.
  public var title: String { self == .chat ? "Chat" : "CLI" }
  /// The other style.
  public var toggled: Self { self == .chat ? .cli : .chat }
}
/// Column width preference for chat and CLI transcripts.
nonisolated public enum TranscriptContentWidth: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  case reading, wide, edgeToEdge
  /// The width itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    self == .reading ? "Reading column" : (self == .wide ? "Wide" : "Edge to edge")
  }
  /// Maximum column width in points for this setting.
  @MainActor public var maxWidth: CGFloat {
    self == .reading ? Theme.transcriptWidth : (self == .wide ? 1_080 : .infinity)
  }
  /// Default content width for `style`.
  public static func defaultValue(for style: TranscriptStyle) -> Self {
    style == .cli ? .edgeToEdge : .reading
  }
}
/// Markdown rendering mode used for assistant output.
nonisolated public enum OutputRendering: String, Hashable, Sendable, CaseIterable, Identifiable {
  case plain, styled, rich
  /// The rendering itself.
  public var id: Self { self }
  /// Display title.
  public var title: String { self == .plain ? "Plain" : (self == .styled ? "Styled" : "Rich") }
  /// One-line explanation for Settings.
  public var detail: String {
    self == .plain
      ? "Exactly as the agent wrote it, with light syntax tinting."
      : self == .styled
        ? "Terminal-style formatting: accent headings, colored code, ruled tables."
        : "Formatted like chat: typeset headings, code cards and tables."
  }
  /// Default output rendering for `style`.
  public static func defaultValue(for style: TranscriptStyle) -> Self {
    style == .cli ? .styled : .rich
  }
}
/// Resolved typography, style, and layout settings for a transcript.
nonisolated public struct TranscriptAppearance: Hashable, Sendable {
  /// Default CLI font size for the current platform.
  public static let defaultFontSize: Double = platformValue(mac: 13, ios: 15)
  /// CLI font size range in points.
  public static let fontSizes: ClosedRange<Double> = 10...22
  /// Chat text size range in points.
  public static let chatFontSizes: ClosedRange<Double> = 12...24
  /// Default chat text size before Dynamic Type.
  public static let defaultChatFontSize = Double(TypeRamp.defaultBody)
  /// CLI monospaced font size in points.
  public var fontSize: Double
  /// Chat prose size in points.
  public var chatFontSize: Double
  /// Chat or CLI.
  public var style: TranscriptStyle
  /// Column width.
  public var contentWidth: TranscriptContentWidth
  /// How agent output renders.
  public var outputRendering: OutputRendering
  /// Creates an appearance; widths and renderings default per style.
  public init(
    style: TranscriptStyle = .chat, contentWidth: TranscriptContentWidth? = nil,
    outputRendering: OutputRendering? = nil, fontSize: Double = Self.defaultFontSize,
    chatFontSize: Double = Self.defaultChatFontSize
  ) {
    self.style = style
    self.contentWidth = contentWidth ?? .defaultValue(for: style)
    self.outputRendering = outputRendering ?? .defaultValue(for: style)
    self.fontSize = Self.clamp(fontSize, to: Self.fontSizes)
    self.chatFontSize = Self.clamp(chatFontSize, to: Self.chatFontSizes)
  }
  static func clamp(_ val: Double, to range: ClosedRange<Double>) -> Double {
    min(max(val, range.lowerBound), range.upperBound)
  }
  /// Whether CLI style is active.
  public var isCLI: Bool { style == .cli }
}
/// Key window transcript controls shared by the View and session title menus.
public final class TranscriptWindowControls: Equatable {
  /// The window's style.
  public let style: TranscriptStyle
  /// Device preferences (output rendering, width).
  public let preferences: TranscriptPreferences
  let window: TranscriptWindowStyleStore
  let hasHinge: Bool
  init(
    style: TranscriptStyle, preferences: TranscriptPreferences, window: TranscriptWindowStyleStore,
    hasHinge: Bool = false
  ) {
    (self.style, self.preferences) = (style, preferences)
    (self.window, self.hasHinge) = (window, hasHinge)
  }
  func adjustTextSize(by delta: Double) {
    let app = TranscriptAppearance.self
    let path = style == .cli ? \TranscriptPreferences.fontSize : \.chatFontSize
    let range = style == .cli ? app.fontSizes : app.chatFontSizes
    preferences[keyPath: path] = app.clamp(preferences[keyPath: path] + delta, to: range)
  }
  /// Restores the default size for this window's active transcript style.
  public func resetTextSize() {
    let (cli, app) = (style == .cli, TranscriptAppearance.self)
    let path: ReferenceWritableKeyPath<TranscriptPreferences, Double> =
      cli ? \.fontSize : \.chatFontSize
    preferences[keyPath: path] = cli ? app.defaultFontSize : app.defaultChatFontSize
  }
  /// Overrides the window's transcript style, or clears it when matching default.
  @MainActor public func setStyle(_ style: TranscriptStyle) {
    window.setStyle(style == preferences.style ? "" : style.rawValue)
  }
  /// Equal when targeting the same style, window, and preferences.
  public static func == (lhs: TranscriptWindowControls, rhs: TranscriptWindowControls) -> Bool {
    lhs.style == rhs.style && lhs.preferences === rhs.preferences && lhs.window === rhs.window
      && lhs.hasHinge == rhs.hasHinge
  }
}
/// Value-equal action opening Settings › Appearance.
public struct OpenAppearanceSettingsAction: Equatable {
  let presenter: AppearanceSettingsPresenter
  /// Creates the action for a host that presents Appearance settings.
  public init(presenter: AppearanceSettingsPresenter) { self.presenter = presenter }
  /// Opens the transcript appearance settings presenter.
  @MainActor public func callAsFunction() { presenter.open?() }
  /// Equal for the same scene's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}
/// Presents a scene's Appearance settings.
@MainActor public final class AppearanceSettingsPresenter {
  /// Shows the settings.
  public var open: (@MainActor () -> Void)?
  /// Creates a presenter.
  public init() {}
}
extension NativeViewContext {
  private enum AppearanceKey: NativeContextKey { static let defaultValue = TranscriptAppearance() }
  private enum StyleTag {}
  /// Typography, content width, and chat or CLI style selected for this pane.
  public var transcriptAppearance: TranscriptAppearance {
    get { self[AppearanceKey.self] }
    set { self[AppearanceKey.self] = newValue }
  }
  /// Opens Settings › Appearance; `nil` hides the menu items.
  public var openAppearanceSettings: OpenAppearanceSettingsAction? {
    get { self[TypeKey<OpenAppearanceSettingsAction>.self] }
    set { self[TypeKey<OpenAppearanceSettingsAction>.self] = newValue }
  }
  /// Current device preferences used by the Settings screen.
  public var themePreferences: ThemePreferences? {
    get { self[TypeKey<ThemePreferences>.self] }
    set { self[TypeKey<ThemePreferences>.self] = newValue }
  }
  /// This window's transcript controls for in-window menus.
  public var transcriptWindow: TranscriptWindowControls? {
    get { self[TypeKey<TranscriptWindowControls>.self] }
    set { self[TypeKey<TranscriptWindowControls>.self] = newValue }
  }
  /// Window style override persisted during state restoration.
  public var windowTranscriptStyle: NativeValue<String>? {
    get { self[NilContextKey<StyleTag, NativeValue<String>>.self] }
    set { self[NilContextKey<StyleTag, NativeValue<String>>.self] = newValue }
  }
  /// Applies this window's transcript settings and connects its Appearance command.
  public mutating func appearanceSettings(_ preferences: ThemePreferences) {
    transcriptAppearance(from: preferences.transcript)
    themePreferences = preferences
    let presenter = openAppearanceSettings?.presenter ?? AppearanceSettingsPresenter()
    #if os(macOS)
      presenter.open = { [openSettingsPage] in openSettingsPage?() }
    #else
      var ctx = self
      ctx.openAppearanceSettings = nil
      presenter.open = {
        ctx.presentSheet("Appearance") {
          AppearanceSettingsView(preferences: preferences).makeView(in: $0)
        }
      }
    #endif
    openAppearanceSettings = OpenAppearanceSettingsAction(presenter: presenter)
  }
  /// Publishes the style and controls for one window without changing the device default.
  public mutating func transcriptAppearance(from preferences: TranscriptPreferences) {
    let store = transcriptWindow?.window ?? TranscriptWindowStyleStore()
    store.storage = windowTranscriptStyle
    let next = preferences.appearance(
      style: TranscriptStyle(rawValue: store.style), hasHinge: hasDeviceHinge)
    transcriptAppearance = next
    let controls = TranscriptWindowControls(
      style: next.style, preferences: preferences, window: store, hasHinge: hasDeviceHinge)
    if controls != transcriptWindow { transcriptWindow = controls }
  }
  func showSettingsErrors(_ errors: [ThemePreferences.ReadError], in slot: NativeSlot) {
    slot.display(errors.isEmpty ? nil : vCol(4, errors.map { warningView($0.description) }))
  }
}
@MainActor func transcriptTitleMenuItems(in ctx: TabCtx) -> [TabMenuEntry] {
  [
    ctx.transcriptWindow.map { win in
      let next = win.style.toggled
      return TabMenuEntry.item(
        next == .cli ? "Use CLI Style" : "Use Chat Style",
        symbol: next == .cli ? "apple.terminal" : "bubble.left.and.text.bubble.right",
        id: "title-menu-transcript-style"
      ) { win.setStyle(next) }
    },
    ctx.openAppearanceSettings.map { open in
      .item(
        "Appearance…", symbol: "paintpalette", id: "title-menu-appearance", run: open.callAsFunction
      )
    },
  ].compactMap(\.self)
}
/// Transcript options for each style, including output rendering, width, and type size.
public struct TranscriptSettingsSection: SettingsContent {
  static let revealGesture = platformValue(mac: "hover", ios: "long press")
  private let preferences: TranscriptPreferences
  /// Binds transcript controls to the supplied device preferences.
  public init(preferences: TranscriptPreferences) { self.preferences = preferences }
  /// Creates the transcript style, width, output, and type controls.
  public func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let (col, opts) = (SettingsColumn(in: ctx), NativeValue.constant(preferences))
    let style = col.choice(
      "Style", identifier: "settings.transcript-style", selection: opts.style, segmented: true,
      choices: TranscriptStyle.allCases, title: \.title)
    let rendering = col.choice(
      "Output rendering", identifier: "settings.output-rendering", selection: opts.outputRendering,
      choices: OutputRendering.allCases, title: \.title)
    let width = NativeValue(
      { preferences.contentWidth(for: preferences.style, hasHinge: ctx.hasDeviceHinge) },
      { preferences.contentWidth = $0 })
    let contentWidth = col.choice(
      "Content width", identifier: "settings.content-width", selection: width,
      choices: TranscriptContentWidth.allCases, title: \.title)
    let cli = col.pointSize(
      "CLI font size", identifier: "settings.cli-font-size", value: opts.fontSize,
      range: TranscriptAppearance.fontSizes)
    let chat = col.pointSize(
      "Text size", identifier: "settings.chat-font-size", value: opts.chatFontSize,
      range: TranscriptAppearance.chatFontSizes)
    let (size, warnings, footer) = (NativeSlot(), NativeSlot(), ctx.muted("", style: .caption1))
    let group = settingsGroup("Transcript", in: ctx, rows: [style, rendering, contentWidth, size])
    for view in [footer, warnings] { group.append(view) }
    col.onUpdate { values in
      let isCLI = preferences.style == .cli
      size.content = isCLI ? cli : chat
      let msg =
        isCLI
        ? "CLI shows the conversation like a terminal. Copy, Fork and other actions appear on \(Self.revealGesture)."
        : "Chat shows your messages in bubbles on the right."
      let note = "Output rendering and width are remembered separately for each style."
      footer.setContent([msg, preferences.outputRendering.detail, note].nlJoined)
      values.showSettingsErrors(preferences.readErrors, in: warnings)
    }
    col.stack.append(group)
    col.apply(ctx)
    return col
  }
  /// Applies current preferences to existing transcript controls.
  public func update(_ view: NativeView, in ctx: NativeViewContext) {
    (view as? SettingsColumn)?.apply(ctx)
  }
}
/// Standalone Appearance page presented in a sheet or embedded beside the Mac sidebar.
public struct AppearanceSettingsView: SettingsContent {
  private let theme: ThemeSettingsView
  /// Creates an appearance page with optional settings import and export.
  public init(preferences: ThemePreferences, includesData: Bool = false) {
    theme = ThemeSettingsView(preferences: preferences, includesData: includesData)
  }
  /// Builds a scrollable page of theme controls.
  public func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    NativeScrollPane(content: vCol(0, insets: ContentInsets(20), [theme.makeView(in: ctx)]))
      .named("appearance-settings")
  }
  /// Refreshes theme controls in the existing scroll view.
  public func update(_ view: NativeView, in ctx: NativeViewContext) {
    if let sub = (view as? NativeScrollPane)?.content.subviews.first { theme.update(sub, in: ctx) }
  }
}
@MainActor @Observable final class TranscriptWindowStyleStore {
  @ObservationIgnored var storage: NativeValue<String>?
  private var localStyle = ""
  var style: String { storage?.value ?? localStyle }
  func setStyle(_ raw: String) { if let storage { storage.value = raw } else { localStyle = raw } }
}
#if os(macOS)
  /// Native View menu groups for the key window's transcript.
  public struct TranscriptCommands {
    @WindowCommandValue(\.transcriptWindow) private var window
    private let textSizeShortcuts: Bool
    /// Creates transcript menu commands, optionally enabling text-size shortcuts.
    public init(textSizeShortcuts: Bool = true) { self.textSizeShortcuts = textSizeShortcuts }
    /// Rebuilds the choices from the currently selected window.
    public func append(to menu: NSMenu) {
      guard let win = window else { return }
      let (prefs, sty) = (win.preferences, win.style)
      addPicker("Transcript Style", to: menu, TranscriptStyle.allCases, sty, win.setStyle)
      addPicker(
        "Output Rendering", to: menu, OutputRendering.allCases, prefs.outputRendering(for: sty)
      ) {
        prefs.setOutputRendering($0, for: sty)
      }
      let curW = prefs.contentWidth(for: sty, hasHinge: win.hasHinge)
      addPicker("Content Width", to: menu, TranscriptContentWidth.allCases, curW) {
        prefs.setContentWidth($0, for: sty)
      }
      menu.addItem(.separator())
      for (title, key, delta) in [
        ("Increase Text Size", "+", 1.0), ("Decrease Text Size", "-", -1.0),
      ] {
        add(title, to: menu, key: textSizeShortcuts ? key : "") { win.adjustTextSize(by: delta) }
      }
      menu.addItem(.separator())
    }
    private func addPicker<Value: TranscriptMenuChoice>(
      _ title: String, to menu: NSMenu, _ opts: [Value], _ sel: Value,
      _ set: @escaping @MainActor (Value) -> Void
    ) {
      let sub = NSMenu(title: title)
      for opt in opts { add(opt.title, to: sub) { set(opt) }.state = opt == sel ? .on : .off }
      menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = sub
    }
    @discardableResult private func add(
      _ title: String, to menu: NSMenu, key: String = "", action: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      let item = NSMenuItem.action(title: title, keyEquivalent: key, perform: action)
      menu.addItem(item)
      return item
    }
  }
  private protocol TranscriptMenuChoice: Equatable { var title: String { get } }
  extension TranscriptStyle: TranscriptMenuChoice {}
  extension OutputRendering: TranscriptMenuChoice {}
  extension TranscriptContentWidth: TranscriptMenuChoice {}
#endif
