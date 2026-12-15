public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
