public import SwiftUI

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

  // The `Double`s come first so the one-byte enums leave no padding between fields: SwiftUI
  // compares plain-data environment values bytewise (see ``SRGB``).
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

extension EnvironmentValues {
  /// The transcript presentation. Set it with ``SwiftUICore/View/transcriptAppearance(_:)``.
  @Entry public var transcriptAppearance = TranscriptAppearance()
}

extension View {
  /// Applies a transcript presentation to the conversation views below.
  /// - Parameter appearance: The presentation.
  /// - Returns: The view.
  public func transcriptAppearance(_ appearance: TranscriptAppearance) -> some View {
    environment(\.transcriptAppearance, appearance)
  }

  /// The transcript, dock and composer column for the current appearance: the chat reading
  /// column, or the configured width.
  func transcriptColumn() -> some View { modifier(TranscriptColumn()) }

  /// The column for a whole transcript stack in chat style; CLI rows set their own.
  func transcriptStackColumn() -> some View { modifier(TranscriptStackColumn()) }
}

private struct TranscriptStackColumn: ViewModifier {
  @Environment(\.transcriptAppearance) private var appearance

  func body(content: Content) -> some View {
    if appearance.isCLI {
      content.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    } else {
      content.transcriptColumn()
    }
  }
}

/// Bounds content to the configured width with the gutter, centered in the available space.
struct TranscriptColumn: ViewModifier {
  @Environment(\.layoutWidth) private var layoutWidth
  @Environment(\.hasDeviceHinge) private var hasHinge
  @Environment(\.transcriptAppearance) private var appearance
  private let size = CLIFontSize()

  func body(content: Content) -> some View {
    // Compact width is always edge to edge; there is no room for a narrower column.
    let maxWidth = layoutWidth == .compact ? .infinity : appearance.contentWidth.maxWidth
    let sides = TranscriptColumnInsets(
      layoutWidth: layoutWidth, hasHinge: hasHinge, cliPoints: appearance.isCLI ? size.points : nil)
    return
      content
      .frame(minWidth: 0, maxWidth: maxWidth, alignment: .leading)
      .padding(.leading, sides.leading)
      .padding(.trailing, sides.trailing)
      .frame(minWidth: 0, maxWidth: .infinity)
  }
}

/// The CLI's hanging markers and turn ticks occupy only the leading edge.
struct TranscriptColumnInsets {
  let leading: CGFloat
  let trailing: CGFloat

  init(layoutWidth: LayoutWidth, hasHinge: Bool, cliPoints: CGFloat? = nil) {
    let gutter: CGFloat
    if let cliPoints {
      gutter = CLIMetrics.gutter(points: cliPoints, layoutWidth: layoutWidth)
      leading = gutter + (layoutWidth == .regular ? TurnRail.restingEdge : 0)
    } else {
      gutter = Theme.Spacing.chatGutter(layoutWidth, hasHinge: hasHinge)
      leading = gutter
    }
    trailing = hasHinge ? Theme.Spacing.small : gutter
  }
}

/// CLI layout metrics, in points.
nonisolated enum CLIMetrics {
  @MainActor static func gutter(points: CGFloat, layoutWidth: LayoutWidth) -> CGFloat {
    let markers = points * CLIFontSize.characterRatio * CGFloat(markerColumns)
    return max(layoutWidth == .compact ? compactGutter : gutter, markers + Theme.Spacing.extraSmall)
  }

  /// Horizontal padding at regular width.
  static let gutter: CGFloat = 16
  /// Horizontal padding at compact width.
  static let compactGutter: CGFloat = 10
  /// The vertical gap between blocks: one blank terminal line.
  static let blockGap: CGFloat = 14
  /// The user band's vertical padding.
  static let bandPadding: CGFloat = 14
  /// The width of the `•` / `›` marker column, in character widths.
  static let markerColumns = 2
}

/// The native CLI text column, including space for turn markers and the regular-width rail.
struct TranscriptTableCLIColumn: Equatable {
  let leading: CGFloat
  let width: CGFloat

  init(
    rowWidth: CGFloat, points: CGFloat, layoutWidth: LayoutWidth, maxWidth: CGFloat,
    scale: CGFloat, snap: CGFloat? = nil, contentCeiling: CGFloat? = nil, hasHinge: Bool = false
  ) {
    let sides = TranscriptColumnInsets(
      layoutWidth: layoutWidth, hasHinge: hasHinge, cliPoints: points)
    let limit = layoutWidth == .compact ? CGFloat.infinity : maxWidth
    var content = max(0, min(limit, rowWidth - sides.leading - sides.trailing))
    var placed = content
    if let snap {
      if let contentCeiling, content >= contentCeiling {
        content = contentCeiling
      } else if content < limit {
        content = (content / snap).rounded(.down) * snap
        placed = content
      }
    }
    let padded = placed + sides.leading + sides.trailing
    let origin = max(0, (rowWidth - padded) / 2) + sides.leading
    let scale = max(1, scale)
    leading = (origin * scale).rounded() / scale
    width = content
  }
}
