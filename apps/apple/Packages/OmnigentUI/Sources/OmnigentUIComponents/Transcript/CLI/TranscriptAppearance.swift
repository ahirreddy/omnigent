public import Foundation
public import OmnigentPlatform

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
