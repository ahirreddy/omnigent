import CoreGraphics
import CoreText
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The label, tint and glyph for a harness id. Glyphs are SF Symbols and monograms, not brand
/// logos; brand vectors (MIT, `@lobehub/icons`) can replace the monogram later, with that
/// package's license notice.
nonisolated public struct HarnessAppearance: Hashable, Sendable {
  /// A stable identifier, for example `codex` or `claude`.
  public let identifier: String
  /// The display label.
  public let label: String

  /// The name to show for an agent: a built-in native agent (`codex-native-ui`) by its harness's
  /// label, any other by its own name.
  /// - Parameters:
  ///   - name: The agent's name.
  ///   - harness: The agent's harness.
  /// - Returns: The name to show.
  public static func agentName(_ name: String, harness: String?) -> String {
    guard name.hasSuffix("-native-ui") else { return name }
    return Self(harness: harness ?? String(name.dropLast("-ui".count))).label
  }

  /// Resolves the appearance of a harness id or alias.
  /// - Parameter harness: The harness as sent, for example `codex-native`.
  public init(harness: String?) {
    let raw = harness?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    let known: [KnownHarness] = [
      KnownHarness(prefixes: ["codex"], id: "codex", label: "Codex"),
      KnownHarness(prefixes: ["claude-sdk"], id: "claude-sdk", label: "Claude SDK"),
      KnownHarness(prefixes: ["claude"], id: "claude", label: "Claude Code"),
      KnownHarness(prefixes: ["cursor"], id: "cursor", label: "Cursor"),
      KnownHarness(prefixes: ["kiro"], id: "kiro", label: "Kiro"),
      KnownHarness(prefixes: ["opencode"], id: "opencode", label: "OpenCode"),
      KnownHarness(prefixes: ["kimi", "native-kimi"], id: "kimi", label: "Kimi"),
      KnownHarness(prefixes: ["antigravity", "agy"], id: "antigravity", label: "Antigravity"),
      KnownHarness(prefixes: ["goose", "native-goose"], id: "goose", label: "Goose"),
      KnownHarness(prefixes: ["pi"], id: "pi", label: "Pi"),
      KnownHarness(prefixes: ["devin"], id: "devin", label: "Devin"),
      KnownHarness(prefixes: ["qwen"], id: "qwen", label: "Qwen"),
      KnownHarness(prefixes: ["hermes"], id: "hermes", label: "Hermes"),
      KnownHarness(prefixes: ["openai-agents"], id: "openai-agents", label: "OpenAI Agents"),
    ]
    if let match = known.first(where: { entry in
      entry.prefixes.contains { raw == $0 || raw.hasPrefix("\($0)-") }
    }) {
      identifier = match.id
      label = match.label
    } else {
      identifier = "fallback"
      // Spaces at either end would leave a blank monogram.
      let words = raw.replacingOccurrences(of: "-", with: " ")
        .trimmingCharacters(in: .whitespaces)
      label = words.isEmpty ? "Agent" : words.capitalized
    }
  }

  private struct KnownHarness {
    let prefixes: [String]
    let id: String
    let label: String
  }

  /// The brand tint (Claude's `#D97757`); `nil` for monochrome marks, as on the web.
  public var tint: NativeColor? {
    switch identifier {
    case "claude", "claude-sdk": NativeColor(hex: 0xD97757)
    default: nil
    }
  }

  /// Codex and OpenAI Agents use the web's vertical gradient.
  var usesCodexGradient: Bool { identifier == "codex" || identifier == "openai-agents" }

  static let codexGradient = [
    NativeColor(hex: 0xB1A7FF), NativeColor(hex: 0x7A9DFF), NativeColor(hex: 0x3941FF),
  ]

  /// A one- or two-letter monogram.
  public var monogram: String {
    switch identifier {
    case "fallback": String(label.prefix(1)).uppercased()
    case "opencode": "OC"
    case "openai-agents": "OA"
    case "claude-sdk": "C"
    default: String(label.prefix(1)).uppercased()
    }
  }
}

struct HarnessGlyph {
  let harness: String?
  var size: CGFloat = 18
  var isMonochrome = false

  func makeView(in context: NativeViewContext) -> NativeView {
    HarnessIcon(harness: harness, style: isMonochrome ? .monochrome : .color, size: size)
      .makeView(in: context, monogram: true)
  }
}

/// How a turn or list status reads.
struct StatusPresentation: Hashable {
  let label: String
  let systemImage: String
  let tint: ThemeColor

  static func session(
    status: SessionListStatus, isReadOnly: Bool, failure: String?, pending: Int = 0
  ) -> Self {
    if pending > 0 || status == .needsResponse {
      return Self(label: "Needs you", systemImage: "hand.raised.fill", tint: Theme.attention)
    }
    if status == .running {
      return Self(label: "Running", systemImage: "circle.dotted.circle", tint: Theme.running)
    }
    if failure != nil {
      return Self(
        label: "Needs attention", systemImage: "exclamationmark.triangle.fill", tint: Theme.failure)
    }
    if isReadOnly {
      return Self(label: "Read only", systemImage: "eye", tint: Theme.secondary)
    }
    return Self(label: "Idle", systemImage: "checkmark.circle", tint: Theme.secondary)
  }

  static func turn(_ header: SessionHeader, pending: Int) -> Self {
    let status: SessionListStatus =
      switch header.status {
      case .idle: .idle
      case .running: .running
      case .needsResponse: .needsResponse
      }
    return session(
      status: status, isReadOnly: header.readOnly, failure: header.failureMessage,
      pending: pending)
  }
}

/// How a session row shows the harness that runs it.
nonisolated public enum HarnessIconStyle: String, Hashable, Sendable, CaseIterable, Codable {
  /// Brand colors while the session or its sandbox is alive, the text color otherwise.
  case colorWhileActive = "color-while-active"
  /// The harness's mark in its brand colors, where it has them.
  case color
  /// The mark in the text color.
  case monochrome
  /// No mark.
  case hidden

  /// The style until one is chosen.
  public static let `default` = Self.colorWhileActive

  /// The menu title.
  public var title: String {
    switch self {
    case .colorWhileActive: "Color while active"
    case .color: "Always color"
    case .monochrome: "Always monochrome"
    case .hidden: "No icon"
    }
  }

  /// The style to draw for a mark whose session is alive or not: Color while active picks color
  /// or monochrome, and every other style stays as it is.
  /// - Parameter isActive: The session or its sandbox is alive.
  /// - Returns: Color, monochrome or hidden.
  public func resolved(isActive: Bool) -> Self {
    guard self == .colorWhileActive else { return self }
    return isActive ? .color : .monochrome
  }
}

/// A harness's mark as vector parts in a 24-unit square: the one-color glyph, and the brand's
/// colored one where it has one.
nonisolated struct HarnessMark: Sendable {
  enum Paint: Sendable {
    /// The text color around the mark.
    case foreground
    case color(UInt32)
    /// Top to bottom.
    case gradient([UInt32])
    /// Leading to trailing.
    case sweep([UInt32], opacity: Double)
  }

  struct Part: Sendable {
    let path: String
    let paint: Paint
    var evenOdd = true
    /// The line width of a part that is drawn as a line rather than filled.
    var stroke: CGFloat?
    /// The blur of a soft color field, in the mark's units.
    var blur: CGFloat?
  }

  static let side: CGFloat = 24

  let mono: [Part]
  /// The brand's colored parts; empty for a mark that has none.
  var color: [Part] = []
  /// The outline the colored parts are cut to.
  var clip: String?

  /// The parts to draw for `style`: the colored ones when the mark has them and color is on.
  func parts(_ style: HarnessIconStyle) -> [Part] {
    style == .color && !color.isEmpty ? color : mono
  }
}

/// Parsed harness marks, built once each.
@MainActor
final class HarnessMarkPaths {
  static let shared = HarnessMarkPaths()

  struct Drawing {
    let parts: [(part: HarnessMark.Part, path: CGPath)]
    let clip: CGPath?
  }

  private struct Key: Hashable {
    let identifier: String
    let style: HarnessIconStyle
  }

  private var drawings: [Key: Drawing] = [:]

  func drawing(_ identifier: String, _ style: HarnessIconStyle) -> Drawing? {
    let key = Key(identifier: identifier, style: style)
    if let known = drawings[key] { return known }
    guard let mark = HarnessMark.marks[identifier] else { return nil }
    let isColored = style == .color && !mark.color.isEmpty
    let drawing = Drawing(
      parts: mark.parts(style).map { ($0, SVGPath.parse($0.path)) },
      clip: isColored ? mark.clip.map(SVGPath.parse) : nil)
    drawings[key] = drawing
    return drawing
  }
}

/// A cached, display-scale bitmap of the brand mark or an unknown harness's monogram.
struct HarnessIcon {
  let harness: String?
  var style = HarnessIconStyle.color
  var size: CGFloat = 16
  var foreground: NativeColor?

  func makeView(in context: NativeViewContext, monogram: Bool = false) -> NativeView {
    let image = AgentHarnessImageKey(
      identifier: harness, style: style, scheme: context.colorScheme,
      scale: context.displayScale, side: size, monogram: monogram,
      rightToLeft: context.isRightToLeft, foreground: foreground
    ).image()
    let title = HarnessAppearance(harness: harness).label
    #if os(macOS)
      let view = NSImageView()
      view.setAccessibilityLabel(title)
      view.imageScaling = .scaleProportionallyUpOrDown
    #else
      let view = UIImageView()
      view.contentMode = .scaleAspectFit
      view.isAccessibilityElement = true
      view.accessibilityLabel = title
    #endif
    view.image = image
    view.isHidden = style == .hidden
    return view
  }
}

// Harness marks, 24-unit viewBox. Path data from @lobehub/icons 5.23.0 (MIT, Copyright (c)
// 2023 LobeHub), the set the web app draws, rewritten as absolute move, line, curve and close
// commands; Hermes is the web's own glyph. See THIRD_PARTY_NOTICES.md. The marks are their
// owners' trademarks: they only label a session with the harness that runs it.
// swiftlint:disable line_length

nonisolated extension HarnessMark {
  /// The mark for each harness id that has one.
  static let marks: [String: HarnessMark] = [
    "antigravity": .antigravityMark,
    "claude": .claudeMark,
    "codex": .codexMark,
    "cursor": .cursorMark,
    "devin": .devinMark,
    "goose": .gooseMark,
    "hermes": .hermesMark,
    "kimi": .kimiMark,
    "kiro": .kiroMark,
    "opencode": .opencodeMark,
    "pi": .piMark,
    "qwen": .qwenMark,
  ]

  // Computed and read once, into `marks`: line coverage can't see a stored constant's
  // initializer, and these are most of the file.
  private static var antigravityMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M21.751 22.607C23.091 23.612 25.101 22.942 23.259 21.099C17.73 15.74 18.904 1 12.037 1C5.17 1 6.342 15.74 0.815 21.1C-1.195 23.109 0.982 23.611 2.322 22.606C7.514 19.089 7.179 12.892 12.037 12.892C16.894 12.892 16.559 19.089 21.751 22.607Z",
          paint: .foreground)
      ],
      color: [
        Part(
          path:
            "M-1.018 -3.992C-1.426 -0.401 1.668 2.898 5.892 3.378C10.117 3.858 13.872 1.335 14.279 -2.255C14.687 -5.845 11.593 -9.145 7.369 -9.625C3.144 -10.104 -0.611 -7.582 -1.018 -3.992Z",
          paint: .color(0xFFE432), evenOdd: false, blur: 1.117),
        Part(
          path:
            "M15.269 7.747C16.327 12.304 20.96 15.121 25.617 14.04C30.274 12.958 33.192 8.387 32.133 3.83C31.075 -0.726 26.442 -3.544 21.785 -2.462C17.128 -1.38 14.21 3.191 15.269 7.748Z",
          paint: .color(0xFC413D), evenOdd: false, blur: 5.4),
        Part(
          path:
            "M-12.443 10.804C-11.105 15.507 -5.083 17.914 1.01 16.182C7.102 14.449 10.957 9.232 9.62 4.53C8.282 -0.173 2.26 -2.58 -3.833 -0.848C-9.925 0.884 -13.78 6.1 -12.443 10.804Z",
          paint: .color(0x00B95C), evenOdd: false, blur: 4.591),
        Part(
          path:
            "M-12.443 10.804C-11.105 15.507 -5.083 17.914 1.01 16.182C7.102 14.449 10.957 9.232 9.62 4.53C8.282 -0.173 2.26 -2.58 -3.833 -0.848C-9.925 0.884 -13.78 6.1 -12.443 10.804Z",
          paint: .color(0x00B95C), evenOdd: false, blur: 4.591),
        Part(
          path:
            "M-7.608 14.703C-4.256 18.127 1.518 17.911 5.288 14.22C9.058 10.53 9.396 4.761 6.044 1.337C2.69 -2.087 -3.083 -1.871 -6.853 1.82C-10.623 5.51 -10.961 11.278 -7.608 14.703Z",
          paint: .color(0x00B95C), evenOdd: false, blur: 4.591),
        Part(
          path:
            "M9.932 27.617C10.972 32.099 15.316 34.92 19.632 33.917C23.948 32.915 26.603 28.469 25.562 23.987C24.522 19.504 20.178 16.683 15.862 17.686C11.546 18.688 8.891 23.134 9.932 27.616Z",
          paint: .color(0x3186FF), evenOdd: false, blur: 4.363),
        Part(
          path:
            "M2.572 -8.185C0.392 -3.329 2.778 2.472 7.9 4.771C13.022 7.071 18.942 4.998 21.122 0.141C23.302 -4.714 20.917 -10.515 15.795 -12.814C10.673 -15.114 4.753 -13.041 2.573 -8.184Z",
          paint: .color(0xFBBC04), evenOdd: false, blur: 3.954),
        Part(
          path:
            "M-3.267 38.686C-8.544 36.614 0.475 19.569 2.717 13.856C4.96 8.144 11.057 5.192 16.333 7.264C21.611 9.335 27.866 20.746 25.623 26.459C23.381 32.172 2.01 40.757 -3.267 38.686Z",
          paint: .color(0x3186FF), evenOdd: false, blur: 3.531),
        Part(
          path:
            "M28.71 17.471C27.297 19.12 23.61 18.279 20.474 15.593C17.339 12.906 15.943 9.392 17.356 7.743C18.768 6.094 22.456 6.935 25.591 9.621C28.726 12.307 30.123 15.821 28.71 17.471Z",
          paint: .color(0x749BFF), evenOdd: false, blur: 3.159),
        Part(
          path:
            "M18.163 9.077C23.973 13.007 30.665 13.267 33.109 9.654C35.552 6.042 32.822 -0.073 27.011 -4.004C21.201 -7.935 14.509 -8.194 12.065 -4.581C9.622 -0.969 12.352 5.146 18.163 9.077Z",
          paint: .color(0xFC413D), evenOdd: false, blur: 2.669),
        Part(
          path:
            "M-0.915 2.684C-2.355 6.157 -1.885 9.651 0.135 10.488C2.155 11.325 4.959 9.188 6.399 5.716C7.839 2.243 7.369 -1.251 5.349 -2.088C3.329 -2.925 0.525 -0.788 -0.915 2.684Z",
          paint: .color(0xFFEE48), evenOdd: false, blur: 3.303),
      ],
      clip:
        "M21.751 22.607C23.091 23.612 25.101 22.942 23.259 21.099C17.73 15.74 18.904 1 12.037 1C5.17 1 6.342 15.74 0.815 21.1C-1.195 23.109 0.982 23.611 2.322 22.606C7.514 19.089 7.179 12.892 12.037 12.892C16.894 12.892 16.559 19.089 21.751 22.607Z"
    )
  }

  private static var claudeMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M20.998 10.949L24 10.949L24 14.051L21 14.051L21 17.079L19.513 17.079L19.513 20L18 20L18 17.079L16.513 17.079L16.513 20L15 20L15 17.079L9 17.079L9 20L7.488 20L7.488 17.079L6 17.079L6 20L4.487 20L4.487 17.079L3 17.079L3 14.05L0 14.05L0 10.95L3 10.95L3 5L20.998 5L20.998 10.949ZM6 10.949L7.488 10.949L7.488 8.102L6 8.102L6 10.949ZM16.51 10.949L18 10.949L18 8.102L16.51 8.102L16.51 10.949Z",
          paint: .foreground)
      ],
      color: [
        Part(
          path:
            "M20.998 10.949L24 10.949L24 14.051L21 14.051L21 17.079L19.513 17.079L19.513 20L18 20L18 17.079L16.513 17.079L16.513 20L15 20L15 17.079L9 17.079L9 20L7.488 20L7.488 17.079L6 17.079L6 20L4.487 20L4.487 17.079L3 17.079L3 14.05L0 14.05L0 10.95L3 10.95L3 5L20.998 5L20.998 10.949ZM6 10.949L7.488 10.949L7.488 8.102L6 8.102L6 10.949ZM16.51 10.949L18 10.949L18 8.102L16.51 8.102L16.51 10.949Z",
          paint: .color(0xD97757))
      ])
  }

  private static var codexMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M9.205 8.658L9.205 6.398C9.205 6.208 9.277 6.065 9.443 5.97L13.986 3.354C14.605 2.997 15.342 2.831 16.103 2.831C18.957 2.831 20.765 5.043 20.765 7.397C20.765 7.564 20.765 7.754 20.741 7.944L16.031 5.185C15.77 5.019 15.436 5.019 15.175 5.185L9.205 8.658ZM19.814 17.458L19.814 12.06C19.814 11.727 19.671 11.49 19.385 11.323L13.415 7.85L15.365 6.732C15.509 6.637 15.697 6.637 15.841 6.732L20.384 9.349C21.693 10.109 22.573 11.727 22.573 13.297C22.573 15.105 21.503 16.77 19.813 17.46ZM7.802 12.703L5.852 11.561C5.685 11.466 5.613 11.323 5.613 11.133L5.613 5.899C5.613 3.354 7.563 1.427 10.204 1.427C11.204 1.427 12.131 1.76 12.916 2.355L8.23 5.067C7.945 5.233 7.802 5.471 7.802 5.804L7.802 12.702ZM12 15.128L9.205 13.558L9.205 10.228L12 8.658L14.795 10.228L14.795 13.558L12 15.128ZM13.796 22.358C12.796 22.358 11.869 22.026 11.084 21.431L15.77 18.719C16.055 18.553 16.198 18.315 16.198 17.982L16.198 11.084L18.172 12.226C18.339 12.321 18.41 12.464 18.41 12.654L18.41 17.887C18.41 20.432 16.436 22.359 13.796 22.359ZM8.159 17.055L3.615 14.438C2.307 13.677 1.427 12.06 1.427 10.49C1.421 8.665 2.521 7.019 4.21 6.327L4.21 11.75C4.21 12.083 4.353 12.321 4.638 12.488L10.585 15.937L8.635 17.055C8.491 17.15 8.303 17.15 8.159 17.055ZM7.897 20.955C5.209 20.955 3.235 18.934 3.235 16.436C3.235 16.246 3.259 16.056 3.282 15.866L7.968 18.576C8.254 18.743 8.539 18.743 8.824 18.576L14.794 15.128L14.794 17.388C14.794 17.578 14.724 17.721 14.557 17.816L10.014 20.432C9.395 20.789 8.658 20.955 7.897 20.955ZM13.796 23.785C16.622 23.785 19.057 21.797 19.623 19.029C22.287 18.339 24 15.84 24 13.296C24 11.631 23.287 10.014 22.002 8.848C22.121 8.348 22.192 7.849 22.192 7.35C22.192 3.949 19.433 1.403 16.246 1.403C15.604 1.403 14.986 1.498 14.366 1.713C13.256 0.62 11.763 0.006 10.205 0C7.379 0 4.943 1.988 4.378 4.757C1.713 5.447 0 7.945 0 10.49C0 12.156 0.713 13.773 1.998 14.938C1.879 15.438 1.808 15.938 1.808 16.437C1.808 19.838 4.567 22.383 7.754 22.383C8.396 22.383 9.014 22.288 9.634 22.074C10.744 23.167 12.238 23.782 13.796 23.787Z",
          paint: .foreground)
      ],
      color: [
        Part(
          path:
            "M9.205 8.658L9.205 6.398C9.205 6.208 9.277 6.065 9.443 5.97L13.986 3.354C14.605 2.997 15.342 2.831 16.103 2.831C18.957 2.831 20.765 5.043 20.765 7.397C20.765 7.564 20.765 7.754 20.741 7.944L16.031 5.185C15.77 5.019 15.436 5.019 15.175 5.185L9.205 8.658ZM19.814 17.458L19.814 12.06C19.814 11.727 19.671 11.49 19.385 11.323L13.415 7.85L15.365 6.732C15.509 6.637 15.697 6.637 15.841 6.732L20.384 9.349C21.693 10.109 22.573 11.727 22.573 13.297C22.573 15.105 21.503 16.77 19.813 17.46ZM7.802 12.703L5.852 11.561C5.685 11.466 5.613 11.323 5.613 11.133L5.613 5.899C5.613 3.354 7.563 1.427 10.204 1.427C11.204 1.427 12.131 1.76 12.916 2.355L8.23 5.067C7.945 5.233 7.802 5.471 7.802 5.804L7.802 12.702ZM12 15.128L9.205 13.558L9.205 10.228L12 8.658L14.795 10.228L14.795 13.558L12 15.128ZM13.796 22.358C12.796 22.358 11.869 22.026 11.084 21.431L15.77 18.719C16.055 18.553 16.198 18.315 16.198 17.982L16.198 11.084L18.172 12.226C18.339 12.321 18.41 12.464 18.41 12.654L18.41 17.887C18.41 20.432 16.436 22.359 13.796 22.359ZM8.159 17.055L3.615 14.438C2.307 13.677 1.427 12.06 1.427 10.49C1.421 8.665 2.521 7.019 4.21 6.327L4.21 11.75C4.21 12.083 4.353 12.321 4.638 12.488L10.585 15.937L8.635 17.055C8.491 17.15 8.303 17.15 8.159 17.055ZM7.897 20.955C5.209 20.955 3.235 18.934 3.235 16.436C3.235 16.246 3.259 16.056 3.282 15.866L7.968 18.576C8.254 18.743 8.539 18.743 8.824 18.576L14.794 15.128L14.794 17.388C14.794 17.578 14.724 17.721 14.557 17.816L10.014 20.432C9.395 20.789 8.658 20.955 7.897 20.955ZM13.796 23.785C16.622 23.785 19.057 21.797 19.623 19.029C22.287 18.339 24 15.84 24 13.296C24 11.631 23.287 10.014 22.002 8.848C22.121 8.348 22.192 7.849 22.192 7.35C22.192 3.949 19.433 1.403 16.246 1.403C15.604 1.403 14.986 1.498 14.366 1.713C13.256 0.62 11.763 0.006 10.205 0C7.379 0 4.943 1.988 4.378 4.757C1.713 5.447 0 7.945 0 10.49C0 12.156 0.713 13.773 1.998 14.938C1.879 15.438 1.808 15.938 1.808 16.437C1.808 19.838 4.567 22.383 7.754 22.383C8.396 22.383 9.014 22.288 9.634 22.074C10.744 23.167 12.238 23.782 13.796 23.787Z",
          paint: .gradient([0xB1A7FF, 0x7A9DFF, 0x3941FF]))
      ])
  }

  private static var cursorMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M22.106 5.68L12.5 0.135C12.191 -0.043 11.811 -0.043 11.502 0.135L1.893 5.68C1.634 5.83 1.474 6.107 1.474 6.406L1.474 17.592C1.474 17.892 1.634 18.169 1.894 18.319L11.501 23.866C11.81 24.044 12.19 24.044 12.499 23.866L22.107 18.319C22.367 18.169 22.527 17.892 22.527 17.592L22.527 6.407C22.526 6.107 22.366 5.831 22.107 5.681ZM21.503 6.856L12.228 22.92C12.165 23.028 12 22.984 12 22.859L12 12.34C12 12.13 11.887 11.935 11.705 11.83L2.595 6.57C2.488 6.508 2.532 6.342 2.657 6.342L21.207 6.342C21.471 6.342 21.635 6.628 21.503 6.856Z",
          paint: .foreground)
      ])
  }

  private static var devinMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M2.033 9.867L4.587 11.35C4.77 11.456 4.996 11.456 5.179 11.35L7.733 9.867L7.743 9.859C7.783 9.835 7.82 9.807 7.853 9.775L7.866 9.76C7.895 9.729 7.92 9.696 7.942 9.66C7.945 9.655 7.95 9.65 7.952 9.644C7.974 9.605 7.992 9.563 8.004 9.519L8.011 9.491C8.023 9.445 8.029 9.398 8.03 9.351L8.03 7.868C8.03 7.296 8.337 6.763 8.83 6.476C9.324 6.19 9.934 6.19 10.428 6.476L11.705 7.218C11.746 7.241 11.789 7.259 11.834 7.271L11.862 7.281C11.906 7.291 11.95 7.296 11.995 7.297L12.001 7.297L12.014 7.295C12.109 7.292 12.201 7.267 12.284 7.221L12.295 7.217L14.849 5.734C15.033 5.627 15.146 5.431 15.146 5.218L15.146 2.253C15.146 2.04 15.033 1.844 14.849 1.737L12.293 0.257C12.11 0.151 11.885 0.151 11.702 0.257L9.148 1.737L9.138 1.747C9.099 1.77 9.062 1.798 9.029 1.83L9.015 1.845C8.986 1.876 8.961 1.909 8.939 1.945C8.936 1.95 8.931 1.955 8.929 1.961C8.907 2 8.889 2.042 8.877 2.085L8.87 2.113C8.859 2.159 8.853 2.206 8.852 2.253L8.852 3.736C8.852 4.308 8.545 4.841 8.052 5.129C7.557 5.415 6.948 5.415 6.453 5.129L5.177 4.387C5.136 4.364 5.092 4.347 5.047 4.334L5.019 4.326C4.975 4.315 4.931 4.309 4.886 4.308L4.866 4.308C4.772 4.31 4.679 4.335 4.597 4.382C4.594 4.384 4.589 4.384 4.585 4.387L2.033 5.872C1.849 5.979 1.736 6.175 1.736 6.387L1.736 9.353C1.736 9.566 1.849 9.763 2.033 9.868Z",
          paint: .foreground),
        Part(
          path:
            "M15.943 10.607C16.438 10.321 17.047 10.321 17.542 10.607L18.818 11.347C18.859 11.372 18.903 11.387 18.948 11.402L18.976 11.41C19.019 11.42 19.064 11.426 19.109 11.428L19.114 11.428C19.119 11.428 19.124 11.426 19.128 11.425C19.169 11.425 19.21 11.42 19.25 11.409L19.271 11.404C19.315 11.391 19.357 11.374 19.397 11.352C19.401 11.35 19.406 11.35 19.41 11.347L21.964 9.865C22.148 9.758 22.261 9.562 22.261 9.349L22.261 6.383C22.261 6.171 22.148 5.975 21.964 5.868L19.412 4.385C19.229 4.278 19.003 4.278 18.82 4.385L16.267 5.867L16.256 5.875C16.217 5.899 16.181 5.927 16.148 5.959L16.134 5.975C16.105 6.006 16.08 6.039 16.058 6.075C16.055 6.08 16.05 6.085 16.048 6.091C16.026 6.13 16.008 6.172 15.996 6.215L15.989 6.244C15.978 6.29 15.972 6.337 15.971 6.384L15.971 7.866C15.971 8.438 15.664 8.971 15.171 9.259C14.676 9.545 14.067 9.545 13.572 9.259L12.296 8.517C12.255 8.494 12.211 8.476 12.166 8.464L12.138 8.456C12.094 8.445 12.05 8.439 12.005 8.438L11.985 8.438C11.891 8.441 11.798 8.466 11.716 8.512L11.704 8.516L9.15 10C8.966 10.107 8.854 10.304 8.854 10.516L8.854 13.482C8.854 13.694 8.966 13.891 9.15 13.997L11.704 15.48C11.704 15.48 11.712 15.482 11.716 15.485C11.756 15.507 11.798 15.525 11.842 15.537L11.862 15.541C11.902 15.551 11.944 15.557 11.985 15.558L11.999 15.56L12.005 15.56C12.059 15.56 12.113 15.55 12.165 15.535C12.21 15.522 12.254 15.504 12.295 15.481L13.572 14.74C14.068 14.453 14.679 14.453 15.175 14.74C15.67 15.028 15.974 15.559 15.97 16.132L15.97 17.614C15.97 17.663 15.977 17.709 15.989 17.754L15.996 17.782C16.008 17.825 16.025 17.867 16.047 17.907C16.051 17.913 16.055 17.917 16.057 17.923C16.079 17.959 16.104 17.992 16.133 18.023L16.147 18.038C16.18 18.07 16.216 18.098 16.255 18.122C16.259 18.124 16.261 18.128 16.266 18.13L18.82 19.613C19.003 19.72 19.23 19.72 19.413 19.613L21.967 18.13C22.15 18.023 22.263 17.826 22.263 17.614L22.263 14.649C22.264 14.436 22.151 14.24 21.967 14.133L19.413 12.65C19.413 12.65 19.405 12.648 19.401 12.645C19.361 12.623 19.319 12.606 19.275 12.594C19.268 12.591 19.262 12.591 19.255 12.589C19.214 12.579 19.172 12.574 19.13 12.572L19.112 12.572C19.058 12.573 19.004 12.582 18.952 12.598C18.907 12.61 18.863 12.628 18.822 12.651L17.546 13.393C17.052 13.679 16.442 13.679 15.948 13.393C15.454 13.103 15.151 12.573 15.151 12C15.151 11.428 15.454 10.898 15.948 10.608L15.943 10.607Z",
          paint: .foreground),
        Part(
          path:
            "M14.848 18.265L12.294 16.783L12.282 16.778C12.242 16.755 12.2 16.738 12.156 16.726C12.149 16.724 12.142 16.724 12.136 16.721C12.095 16.711 12.054 16.706 12.012 16.704L11.992 16.704C11.938 16.705 11.884 16.714 11.832 16.73C11.787 16.742 11.743 16.76 11.702 16.783L10.426 17.525C9.932 17.811 9.322 17.811 8.828 17.525C8.335 17.239 8.028 16.705 8.028 16.132L8.028 14.65C8.028 14.603 8.022 14.556 8.01 14.51L8.002 14.482C7.99 14.439 7.973 14.397 7.951 14.358L7.941 14.341C7.919 14.305 7.894 14.272 7.865 14.241L7.851 14.226C7.818 14.194 7.781 14.166 7.742 14.142C7.739 14.14 7.737 14.136 7.732 14.134L5.178 12.65C4.995 12.544 4.77 12.544 4.587 12.65L2.033 14.133C1.849 14.24 1.736 14.436 1.736 14.649L1.736 17.614C1.736 17.827 1.849 18.024 2.033 18.13L4.587 19.613L4.599 19.617C4.681 19.662 4.773 19.687 4.866 19.691L4.882 19.693L4.889 19.693C4.943 19.692 4.997 19.684 5.049 19.667C5.094 19.655 5.137 19.637 5.178 19.614L6.455 18.872C6.951 18.585 7.563 18.585 8.058 18.873C8.554 19.161 8.857 19.692 8.853 20.265L8.853 21.747C8.853 21.797 8.86 21.842 8.872 21.887L8.879 21.915C8.892 21.959 8.909 22 8.93 22.04L8.94 22.056C8.962 22.092 8.987 22.126 9.016 22.156L9.03 22.171C9.062 22.203 9.099 22.231 9.139 22.255L9.149 22.263L11.703 23.746C11.886 23.853 12.113 23.853 12.296 23.746L14.85 22.263C15.033 22.156 15.146 21.96 15.146 21.748L15.146 18.782C15.146 18.57 15.034 18.373 14.85 18.266L14.848 18.266Z",
          paint: .foreground),
      ],
      color: [
        Part(
          path:
            "M2.033 9.867L4.587 11.35C4.77 11.456 4.996 11.456 5.179 11.35L7.733 9.867L7.743 9.859C7.783 9.835 7.82 9.807 7.853 9.775L7.866 9.76C7.895 9.729 7.92 9.696 7.942 9.66C7.945 9.655 7.95 9.65 7.952 9.644C7.974 9.605 7.992 9.563 8.004 9.519L8.011 9.491C8.023 9.445 8.029 9.398 8.03 9.351L8.03 7.868C8.03 7.296 8.337 6.763 8.83 6.476C9.324 6.19 9.934 6.19 10.428 6.476L11.705 7.218C11.746 7.241 11.789 7.259 11.834 7.271L11.862 7.281C11.906 7.291 11.95 7.296 11.995 7.297L12.001 7.297L12.014 7.295C12.109 7.292 12.201 7.267 12.284 7.221L12.295 7.217L14.849 5.734C15.033 5.627 15.146 5.431 15.146 5.218L15.146 2.253C15.146 2.04 15.033 1.844 14.849 1.737L12.293 0.257C12.11 0.151 11.885 0.151 11.702 0.257L9.148 1.737L9.138 1.747C9.099 1.77 9.062 1.798 9.029 1.83L9.015 1.845C8.986 1.876 8.961 1.909 8.939 1.945C8.936 1.95 8.931 1.955 8.929 1.961C8.907 2 8.889 2.042 8.877 2.085L8.87 2.113C8.859 2.159 8.853 2.206 8.852 2.253L8.852 3.736C8.852 4.308 8.545 4.841 8.052 5.129C7.557 5.415 6.948 5.415 6.453 5.129L5.177 4.387C5.136 4.364 5.092 4.347 5.047 4.334L5.019 4.326C4.975 4.315 4.931 4.309 4.886 4.308L4.866 4.308C4.772 4.31 4.679 4.335 4.597 4.382C4.594 4.384 4.589 4.384 4.585 4.387L2.033 5.872C1.849 5.979 1.736 6.175 1.736 6.387L1.736 9.353C1.736 9.566 1.849 9.763 2.033 9.868Z",
          paint: .color(0x3969CA), evenOdd: false),
        Part(
          path:
            "M15.943 10.607C16.438 10.321 17.047 10.321 17.542 10.607L18.818 11.347C18.859 11.372 18.903 11.387 18.948 11.402L18.976 11.41C19.019 11.42 19.064 11.426 19.109 11.428L19.114 11.428C19.119 11.428 19.124 11.426 19.128 11.425C19.169 11.425 19.21 11.42 19.25 11.409L19.271 11.404C19.315 11.391 19.357 11.374 19.397 11.352C19.401 11.35 19.406 11.35 19.41 11.347L21.964 9.865C22.148 9.758 22.261 9.562 22.261 9.349L22.261 6.383C22.261 6.171 22.148 5.975 21.964 5.868L19.412 4.385C19.229 4.278 19.003 4.278 18.82 4.385L16.267 5.867L16.256 5.875C16.217 5.899 16.181 5.927 16.148 5.959L16.134 5.975C16.105 6.006 16.08 6.039 16.058 6.075C16.055 6.08 16.05 6.085 16.048 6.091C16.026 6.13 16.008 6.172 15.996 6.215L15.989 6.244C15.978 6.29 15.972 6.337 15.971 6.384L15.971 7.866C15.971 8.438 15.664 8.971 15.171 9.259C14.676 9.545 14.067 9.545 13.572 9.259L12.296 8.517C12.255 8.494 12.211 8.476 12.166 8.464L12.138 8.456C12.094 8.445 12.05 8.439 12.005 8.438L11.985 8.438C11.891 8.441 11.798 8.466 11.716 8.512L11.704 8.516L9.15 10C8.966 10.107 8.854 10.304 8.854 10.516L8.854 13.482C8.854 13.694 8.966 13.891 9.15 13.997L11.704 15.48C11.704 15.48 11.712 15.482 11.716 15.485C11.756 15.507 11.798 15.525 11.842 15.537L11.862 15.541C11.902 15.551 11.944 15.557 11.985 15.558L11.999 15.56L12.005 15.56C12.059 15.56 12.113 15.55 12.165 15.535C12.21 15.522 12.254 15.504 12.295 15.481L13.572 14.74C14.068 14.453 14.679 14.453 15.175 14.74C15.67 15.028 15.974 15.559 15.97 16.132L15.97 17.614C15.97 17.663 15.977 17.709 15.989 17.754L15.996 17.782C16.008 17.825 16.025 17.867 16.047 17.907C16.051 17.913 16.055 17.917 16.057 17.923C16.079 17.959 16.104 17.992 16.133 18.023L16.147 18.038C16.18 18.07 16.216 18.098 16.255 18.122C16.259 18.124 16.261 18.128 16.266 18.13L18.82 19.613C19.003 19.72 19.23 19.72 19.413 19.613L21.967 18.13C22.15 18.023 22.263 17.826 22.263 17.614L22.263 14.649C22.264 14.436 22.151 14.24 21.967 14.133L19.413 12.65C19.413 12.65 19.405 12.648 19.401 12.645C19.361 12.623 19.319 12.606 19.275 12.594C19.268 12.591 19.262 12.591 19.255 12.589C19.214 12.579 19.172 12.574 19.13 12.572L19.112 12.572C19.058 12.573 19.004 12.582 18.952 12.598C18.907 12.61 18.863 12.628 18.822 12.651L17.546 13.393C17.052 13.679 16.442 13.679 15.948 13.393C15.454 13.103 15.151 12.573 15.151 12C15.151 11.428 15.454 10.898 15.948 10.608L15.943 10.607Z",
          paint: .color(0x21C19A), evenOdd: false),
        Part(
          path:
            "M14.848 18.265L12.294 16.783L12.282 16.778C12.242 16.755 12.2 16.738 12.156 16.726C12.149 16.724 12.142 16.724 12.136 16.721C12.095 16.711 12.054 16.706 12.012 16.704L11.992 16.704C11.938 16.705 11.884 16.714 11.832 16.73C11.787 16.742 11.743 16.76 11.702 16.783L10.426 17.525C9.932 17.811 9.322 17.811 8.828 17.525C8.335 17.239 8.028 16.705 8.028 16.132L8.028 14.65C8.028 14.603 8.022 14.556 8.01 14.51L8.002 14.482C7.99 14.439 7.973 14.397 7.951 14.358L7.941 14.341C7.919 14.305 7.894 14.272 7.865 14.241L7.851 14.226C7.818 14.194 7.781 14.166 7.742 14.142C7.739 14.14 7.737 14.136 7.732 14.134L5.178 12.65C4.995 12.544 4.77 12.544 4.587 12.65L2.033 14.133C1.849 14.24 1.736 14.436 1.736 14.649L1.736 17.614C1.736 17.827 1.849 18.024 2.033 18.13L4.587 19.613L4.599 19.617C4.681 19.662 4.773 19.687 4.866 19.691L4.882 19.693L4.889 19.693C4.943 19.692 4.997 19.684 5.049 19.667C5.094 19.655 5.137 19.637 5.178 19.614L6.455 18.872C6.951 18.585 7.563 18.585 8.058 18.873C8.554 19.161 8.857 19.692 8.853 20.265L8.853 21.747C8.853 21.797 8.86 21.842 8.872 21.887L8.879 21.915C8.892 21.959 8.909 22 8.93 22.04L8.94 22.056C8.962 22.092 8.987 22.126 9.016 22.156L9.03 22.171C9.062 22.203 9.099 22.231 9.139 22.255L9.149 22.263L11.703 23.746C11.886 23.853 12.113 23.853 12.296 23.746L14.85 22.263C15.033 22.156 15.146 21.96 15.146 21.748L15.146 18.782C15.146 18.57 15.034 18.373 14.85 18.266L14.848 18.266Z",
          paint: .color(0x0294DE), evenOdd: false),
      ])
  }

  private static var gooseMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M21.595 23.61C22.762 23.356 24 22.666 24 22.666L21.833 20.882C20.762 20 19.851 18.941 19.138 17.751C18.153 16.107 16.793 14.719 15.168 13.702L14.374 13.24C14.098 13.055 13.919 12.756 13.886 12.425C13.866 12.221 13.921 12.017 14.04 11.85C14.453 11.268 16.588 8.735 16.98 8.41C17.483 7.994 18.045 7.648 18.566 7.251C18.64 7.195 18.714 7.139 18.787 7.081C18.79 7.079 18.794 7.077 18.796 7.074C18.963 6.943 19.121 6.802 19.246 6.636C19.699 6.112 19.809 5.648 19.836 5.443C19.775 5.246 19.592 4.804 19.083 4.295C19.402 4.315 19.788 4.567 20.139 4.864C20.374 4.488 20.62 4.091 20.866 3.693C21.031 3.427 20.786 3.228 20.78 3.222L20.779 3.222L20.779 3.22C20.772 3.213 20.573 2.97 20.308 3.134C19.741 3.484 19.174 3.836 18.669 4.155C18.669 4.155 18.072 4.143 17.364 4.754C17.199 4.885 17.052 5.036 16.926 5.204L16.919 5.213C16.861 5.285 16.805 5.36 16.749 5.434C16.352 5.955 16.006 6.517 15.589 7.021C15.266 7.412 12.732 9.547 12.149 9.961C11.983 10.08 11.779 10.134 11.575 10.114C11.244 10.081 10.945 9.902 10.76 9.626L10.298 8.832C9.281 7.207 7.894 5.847 6.249 4.862C5.059 4.149 4.001 3.238 3.119 2.167L1.332 0C1.332 0 0.643 1.238 0.39 2.405C0.742 2.833 1.66 3.895 2.73 4.707C1.58 4.167 0.73 3.75 0.06 3.4C-0.043 4.165 -0.003 5.32 0.103 6.216C0.829 6.533 2.064 7.022 3.322 7.282C2.316 7.518 1.212 7.56 0.361 7.544C0.511 8.098 0.719 8.663 1.001 9.232C1.12 9.495 1.251 9.752 1.391 10.002C1.843 10.127 3.613 10.385 4.555 10.173L2.045 11.07C2.831 12.035 3.681 12.945 4.589 13.796C6.62 12.704 7.083 12.555 8.607 11.558C6.14 13.566 5.499 14.386 4.807 15.228L4.324 15.906C4.074 16.257 3.855 16.631 3.674 17.023C3.064 18.333 2.204 21.123 2.204 21.123C2.05 21.609 2.406 21.965 2.878 21.797C2.878 21.797 5.668 20.936 6.978 20.327C7.37 20.145 7.744 19.927 8.096 19.677L8.773 19.194C9 19.007 9.226 18.824 9.474 18.608C9.474 18.608 11.179 20.628 12.932 21.957L13.828 19.446C13.617 20.388 13.874 22.158 13.998 22.609C14.25 22.751 14.507 22.881 14.77 23.001C15.339 23.281 15.904 23.491 16.458 23.641C16.442 22.788 16.484 21.685 16.719 20.679C16.979 21.937 17.469 23.172 17.786 23.898C18.681 24.004 19.837 24.044 20.602 23.941C20.148 23.06 19.712 22.17 19.294 21.271C20.105 22.341 21.168 23.259 21.596 23.611L21.595 23.611Z",
          paint: .foreground)
      ])
  }

  private static var hermesMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M12 5L12 20",
          paint: .foreground, evenOdd: false, stroke: 1.7),
        Part(
          path:
            "M11.5 5.9C9 4.7 6.4 4.7 4.8 5.7M11.5 7.3C9.4 6.6 7.2 6.8 5.8 7.9",
          paint: .foreground, evenOdd: false, stroke: 1.7),
        Part(
          path:
            "M12.5 5.9C15 4.7 17.6 4.7 19.2 5.7M12.5 7.3C14.6 6.6 16.8 6.8 18.2 7.9",
          paint: .foreground, evenOdd: false, stroke: 1.7),
        Part(
          path:
            "M12 8.2C8.9 9 8.6 11 12 12C15.4 13 15.1 15 12 16C9.9 16.7 9.6 17.6 12 18.2",
          paint: .foreground, evenOdd: false, stroke: 1.7),
        Part(
          path:
            "M12 8.2C15.1 9 15.4 11 12 12C8.6 13 8.9 15 12 16C14.1 16.7 14.4 17.6 12 18.2",
          paint: .foreground, evenOdd: false, stroke: 1.7),
      ])
  }

  private static var kimiMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M21.846 0C22.908 0 23.769 0.861 23.769 1.923C23.769 2.985 22.908 3.846 21.846 3.846L20.15 3.846C20.09 3.846 20.032 3.823 19.99 3.78C19.947 3.738 19.923 3.68 19.923 3.62L19.923 1.923C19.923 0.861 20.784 0 21.846 0Z",
          paint: .foreground),
        Part(
          path:
            "M11.065 11.199L18.322 3.999C18.459 3.863 18.382 3.589 18.206 3.589L14.3 3.589C14.256 3.59 14.214 3.608 14.183 3.64L6.363 11.396C6.241 11.516 6.061 11.409 6.061 11.217L6.061 3.82C6.061 3.693 5.978 3.59 5.876 3.59L3.186 3.59C3.083 3.59 3 3.693 3 3.82L3 19.77C3 19.898 3.083 20 3.186 20L5.876 20C5.979 20 6.062 19.898 6.062 19.77L6.062 16.52C6.062 16.451 6.087 16.385 6.131 16.342L8.555 13.936C8.608 13.879 8.695 13.869 8.76 13.913L15.244 18.685C16.274 19.387 17.459 19.827 18.697 19.968C18.805 19.98 18.897 19.873 18.897 19.738L18.897 16.678C18.897 16.561 18.827 16.466 18.733 16.451C18.006 16.334 17.314 16.058 16.706 15.644L11.093 11.58C10.976 11.502 10.961 11.301 11.065 11.199Z",
          paint: .foreground),
      ],
      color: [
        Part(
          path:
            "M21.846 0C22.908 0 23.769 0.861 23.769 1.923C23.769 2.985 22.908 3.846 21.846 3.846L20.15 3.846C20.09 3.846 20.032 3.823 19.99 3.78C19.947 3.738 19.923 3.68 19.923 3.62L19.923 1.923C19.923 0.861 20.784 0 21.846 0Z",
          paint: .color(0x1783FF), evenOdd: false),
        Part(
          path:
            "M11.065 11.199L18.322 3.999C18.459 3.863 18.382 3.589 18.206 3.589L14.3 3.589C14.256 3.59 14.214 3.608 14.183 3.64L6.363 11.396C6.241 11.516 6.061 11.409 6.061 11.217L6.061 3.82C6.061 3.693 5.978 3.59 5.876 3.59L3.186 3.59C3.083 3.59 3 3.693 3 3.82L3 19.77C3 19.898 3.083 20 3.186 20L5.876 20C5.979 20 6.062 19.898 6.062 19.77L6.062 16.52C6.062 16.451 6.087 16.385 6.131 16.342L8.555 13.936C8.608 13.879 8.695 13.869 8.76 13.913L15.244 18.685C16.274 19.387 17.459 19.827 18.697 19.968C18.805 19.98 18.897 19.873 18.897 19.738L18.897 16.678C18.897 16.561 18.827 16.466 18.733 16.451C18.006 16.334 17.314 16.058 16.706 15.644L11.093 11.58C10.976 11.502 10.961 11.301 11.065 11.199Z",
          paint: .foreground, evenOdd: false),
      ])
  }

  private static var kiroMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M4.594 6.677C6.67 -2.226 18.746 -2.211 21.16 6.632C21.513 7.929 22.885 14.214 19.487 20.379C17.942 23.176 13.646 25.869 12.497 22.262C8.6 25.477 3.315 24.1 5.789 18.609L5.471 18.752C1.901 20.057 1.608 17.544 2.298 16.239C2.748 15.399 3.025 14.904 3.235 14.342C3.588 13.367 3.693 12.774 3.828 11.844C4.098 10.007 4.105 8.237 4.593 6.677ZM12.964 6.687C12.637 6.676 12.329 6.838 12.154 7.115C11.937 7.438 11.824 7.94 11.824 8.577C11.824 9.282 11.974 10.467 12.964 10.467L12.972 10.467C13.729 10.467 14.186 9.762 14.186 8.577C14.186 7.955 14.059 7.452 13.819 7.122C13.625 6.843 13.304 6.679 12.964 6.687ZM17.044 6.687C16.717 6.676 16.409 6.838 16.234 7.115C16.017 7.438 15.904 7.94 15.904 8.577C15.904 9.282 16.054 10.467 17.044 10.467L17.052 10.467C17.809 10.467 18.267 9.762 18.267 8.577C18.267 7.955 18.139 7.452 17.899 7.122C17.705 6.843 17.384 6.679 17.044 6.687Z",
          paint: .foreground)
      ],
      color: [
        Part(
          path:
            "M18.8 0L5.2 0C2.328 0 0 2.328 0 5.2L0 18.8C0 21.672 2.328 24 5.2 24L18.8 24C21.672 24 24 21.672 24 18.8L24 5.2C24 2.328 21.672 0 18.8 0Z",
          paint: .color(0x9046FF), evenOdd: false),
        Part(
          path:
            "M7.97 16.376C6.326 20.018 9.83 20.932 12.413 18.8C13.173 21.19 16.021 19.407 17.044 17.553C19.295 13.469 18.386 9.304 18.152 8.445C16.552 2.586 8.552 2.576 7.176 8.475C6.853 9.508 6.848 10.681 6.669 11.898C6.579 12.515 6.509 12.907 6.276 13.553C6.137 13.926 5.953 14.253 5.656 14.81C5.198 15.675 5.392 17.34 7.757 16.475L7.981 16.375L7.971 16.375L7.97 16.376Z",
          paint: .color(0xFFFFFF), evenOdd: false),
        Part(
          path:
            "M12.722 10.985C12.066 10.985 11.967 10.2 11.967 9.733C11.967 9.31 12.041 8.977 12.185 8.763C12.301 8.58 12.505 8.472 12.722 8.48C12.951 8.48 13.15 8.575 13.289 8.769C13.448 8.987 13.532 9.319 13.532 9.733C13.532 10.518 13.229 10.985 12.727 10.985L12.722 10.985ZM15.425 10.985C14.769 10.985 14.67 10.2 14.67 9.733C14.67 9.31 14.744 8.977 14.889 8.763C15.005 8.58 15.209 8.473 15.425 8.48C15.654 8.48 15.853 8.575 15.992 8.769C16.151 8.987 16.235 9.319 16.235 9.733C16.235 10.518 15.932 10.985 15.43 10.985L15.425 10.985Z",
          paint: .color(0x000000), evenOdd: false),
      ])
  }

  private static var opencodeMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M16 6L8 6L8 18L16 18L16 6ZM20 22L4 22L4 2L20 2L20 22Z",
          paint: .foreground)
      ])
  }

  private static var piMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M1 1L17.5 1L17.5 12L12 12L12 17.5L6.5 17.5L6.5 23L1 23L1 1ZM6.5 6.5L6.5 12L12 12L12 6.5L6.5 6.5Z",
          paint: .foreground),
        Part(
          path:
            "M17.5 12L23 12L23 23L17.5 23L17.5 12Z",
          paint: .foreground),
      ])
  }

  private static var qwenMark: HarnessMark {
    HarnessMark(
      mono: [
        Part(
          path:
            "M12.604 1.34C12.997 2.03 13.388 2.722 13.778 3.415C13.81 3.471 13.87 3.506 13.935 3.506L19.487 3.506C19.661 3.506 19.809 3.616 19.933 3.833L21.387 6.403C21.577 6.74 21.627 6.881 21.411 7.24C21.151 7.67 20.898 8.104 20.651 8.54L20.284 9.198C20.178 9.394 20.061 9.478 20.244 9.71L22.896 14.347C23.068 14.648 23.007 14.841 22.853 15.117C22.416 15.902 21.971 16.681 21.518 17.457C21.359 17.729 21.166 17.832 20.838 17.827C20.061 17.811 19.286 17.817 18.511 17.843C18.477 17.845 18.447 17.864 18.43 17.893C17.536 19.477 16.634 21.057 15.725 22.633C15.556 22.926 15.345 22.996 15 22.997C14.003 23 12.998 23.001 11.983 22.999C11.791 22.998 11.613 22.895 11.518 22.728L10.183 20.405C10.167 20.374 10.135 20.355 10.1 20.356L4.982 20.356C4.697 20.386 4.429 20.355 4.177 20.264L2.574 17.494C2.478 17.327 2.477 17.122 2.572 16.954L3.779 14.834C3.814 14.773 3.814 14.698 3.779 14.637C3.15 13.548 2.525 12.458 1.904 11.365L1.114 9.97C0.954 9.66 0.941 9.474 1.209 9.005C1.674 8.192 2.136 7.38 2.596 6.569C2.728 6.335 2.9 6.235 3.18 6.234C4.043 6.23 4.906 6.23 5.769 6.233C5.813 6.233 5.854 6.209 5.876 6.17L8.682 1.275C8.769 1.123 8.929 1.03 9.104 1.029C9.628 1.028 10.157 1.029 10.687 1.023L11.704 1C12.045 0.997 12.428 1.032 12.604 1.34ZM9.172 1.743C9.151 1.743 9.131 1.754 9.12 1.773L6.254 6.788C6.226 6.836 6.175 6.866 6.119 6.866L3.253 6.866C3.197 6.866 3.183 6.891 3.212 6.94L9.022 17.096C9.047 17.138 9.035 17.158 8.988 17.159L6.193 17.174C6.11 17.171 6.032 17.216 5.993 17.29L4.673 19.6C4.629 19.678 4.652 19.718 4.741 19.718L10.457 19.726C10.503 19.726 10.537 19.746 10.561 19.787L11.964 22.241C12.01 22.322 12.056 22.323 12.103 22.241L17.109 13.481L17.892 12.099C17.902 12.082 17.92 12.071 17.94 12.071C17.96 12.071 17.978 12.082 17.988 12.099L19.412 14.629C19.434 14.668 19.475 14.691 19.519 14.691L22.282 14.671C22.296 14.671 22.31 14.663 22.317 14.651C22.324 14.639 22.324 14.623 22.317 14.611L19.417 9.525C19.396 9.49 19.396 9.447 19.417 9.412L19.71 8.905L20.83 6.928C20.854 6.887 20.842 6.866 20.795 6.866L9.2 6.866C9.141 6.866 9.127 6.84 9.157 6.789L10.591 4.284C10.613 4.249 10.613 4.205 10.591 4.17L9.225 1.774C9.214 1.755 9.194 1.743 9.172 1.743ZM15.462 9.763C15.508 9.763 15.52 9.783 15.496 9.823L14.664 11.288L12.051 15.873C12.041 15.891 12.022 15.902 12.001 15.902C11.98 15.902 11.961 15.891 11.951 15.873L8.498 9.841C8.478 9.807 8.488 9.789 8.526 9.787L8.742 9.775L15.464 9.763Z",
          paint: .foreground)
      ],
      color: [
        Part(
          path:
            "M12.604 1.34C12.997 2.03 13.388 2.722 13.778 3.415C13.81 3.471 13.87 3.506 13.935 3.506L19.487 3.506C19.661 3.506 19.809 3.616 19.933 3.833L21.387 6.403C21.577 6.74 21.627 6.881 21.411 7.24C21.151 7.67 20.898 8.104 20.651 8.54L20.284 9.198C20.178 9.394 20.061 9.478 20.244 9.71L22.896 14.347C23.068 14.648 23.007 14.841 22.853 15.117C22.416 15.902 21.971 16.681 21.518 17.457C21.359 17.729 21.166 17.832 20.838 17.827C20.061 17.811 19.286 17.817 18.511 17.843C18.477 17.845 18.447 17.864 18.43 17.893C17.536 19.477 16.634 21.057 15.725 22.633C15.556 22.926 15.345 22.996 15 22.997C14.003 23 12.998 23.001 11.983 22.999C11.791 22.998 11.613 22.895 11.518 22.728L10.183 20.405C10.167 20.374 10.135 20.355 10.1 20.356L4.982 20.356C4.697 20.386 4.429 20.355 4.177 20.264L2.574 17.494C2.478 17.327 2.477 17.122 2.572 16.954L3.779 14.834C3.814 14.773 3.814 14.698 3.779 14.637C3.15 13.548 2.525 12.458 1.904 11.365L1.114 9.97C0.954 9.66 0.941 9.474 1.209 9.005C1.674 8.192 2.136 7.38 2.596 6.569C2.728 6.335 2.9 6.235 3.18 6.234C4.043 6.23 4.906 6.23 5.769 6.233C5.813 6.233 5.854 6.209 5.876 6.17L8.682 1.275C8.769 1.123 8.929 1.03 9.104 1.029C9.628 1.028 10.157 1.029 10.687 1.023L11.704 1C12.045 0.997 12.428 1.032 12.604 1.34ZM9.172 1.743C9.151 1.743 9.131 1.754 9.12 1.773L6.254 6.788C6.226 6.836 6.175 6.866 6.119 6.866L3.253 6.866C3.197 6.866 3.183 6.891 3.212 6.94L9.022 17.096C9.047 17.138 9.035 17.158 8.988 17.159L6.193 17.174C6.11 17.171 6.032 17.216 5.993 17.29L4.673 19.6C4.629 19.678 4.652 19.718 4.741 19.718L10.457 19.726C10.503 19.726 10.537 19.746 10.561 19.787L11.964 22.241C12.01 22.322 12.056 22.323 12.103 22.241L17.109 13.481L17.892 12.099C17.902 12.082 17.92 12.071 17.94 12.071C17.96 12.071 17.978 12.082 17.988 12.099L19.412 14.629C19.434 14.668 19.475 14.691 19.519 14.691L22.282 14.671C22.296 14.671 22.31 14.663 22.317 14.651C22.324 14.639 22.324 14.623 22.317 14.611L19.417 9.525C19.396 9.49 19.396 9.447 19.417 9.412L19.71 8.905L20.83 6.928C20.854 6.887 20.842 6.866 20.795 6.866L9.2 6.866C9.141 6.866 9.127 6.84 9.157 6.789L10.591 4.284C10.613 4.249 10.613 4.205 10.591 4.17L9.225 1.774C9.214 1.755 9.194 1.743 9.172 1.743ZM15.462 9.763C15.508 9.763 15.52 9.783 15.496 9.823L14.664 11.288L12.051 15.873C12.041 15.891 12.022 15.902 12.001 15.902C11.98 15.902 11.961 15.891 11.951 15.873L8.498 9.841C8.478 9.807 8.488 9.789 8.526 9.787L8.742 9.775L15.464 9.763Z",
          paint: .sweep([0x6336E7, 0x6F69F7], opacity: 0.84))
      ])
  }
}
// swiftlint:enable line_length

struct AgentHarnessImageKey: Hashable {
  let identifier: String?
  var style: HarnessIconStyle = .color
  let scheme: InterfaceScheme
  let scale: CGFloat
  var side: CGFloat = 16
  var monogram = false
  var rightToLeft = false
  var foreground: NativeColor?

  private static var images: [Self: NativeImage] = [:]

  func image() -> NativeImage? {
    guard style != .hidden else { return nil }
    if let image = Self.images[self] { return image }
    guard let rendered = HarnessMarkBitmap.image(for: self) else { return nil }
    #if os(macOS)
      let image = NSImage(cgImage: rendered, size: NSSize(width: side, height: side))
    #else
      let image = UIImage(cgImage: rendered, scale: scale, orientation: .up)
    #endif
    if Self.images.count >= 64 { Self.images.removeAll(keepingCapacity: true) }
    Self.images[self] = image
    return image
  }
}

/// Rasterizes each style once per scale and scheme, including clipped multicolor marks.
@MainActor
enum HarnessMarkBitmap {
  static func image(for key: AgentHarnessImageKey) -> CGImage? {
    let appearance = HarnessAppearance(harness: key.identifier)
    let side = key.side
    guard key.style != .hidden, side.isFinite, key.scale.isFinite, side > 0,
      key.scale > 0, side * key.scale <= 4096
    else { return nil }
    let pixels = Int((side * key.scale).rounded(.up))
    guard pixels > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = unsafe CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    let factor = side * key.scale / HarnessMark.side
    context.translateBy(x: 0, y: CGFloat(pixels))
    context.scaleBy(x: factor, y: -factor)
    context.setFlatness(1)
    var environment = NativeViewContext()
    environment.colorScheme = key.scheme
    environment.isRightToLeft = key.rightToLeft
    guard !key.monogram,
      let drawing = HarnessMarkPaths.shared.drawing(appearance.identifier, key.style)
    else {
      monogram(appearance, style: key.style, context: context, environment: environment)
      return context.makeImage()
    }
    return render(drawing, in: context, environment: environment, key: key, factor: factor)
  }

  private static func render(
    _ drawing: HarnessMarkPaths.Drawing, in context: CGContext,
    environment: NativeViewContext, key: AgentHarnessImageKey, factor: CGFloat
  ) -> CGImage? {
    if let clip = drawing.clip {
      context.addPath(clip)
      context.clip()
    }
    for (part, path) in drawing.parts {
      context.saveGState()
      defer { context.restoreGState() }
      if let blur = part.blur, case .color(let hex) = part.paint {
        // Place the solid path off the bitmap and draw only its soft shadow into the clip.
        let offset = CGFloat(context.width * 4)
        context.setShadow(
          offset: CGSize(width: offset, height: 0), blur: blur * factor,
          color: NativeColor(hex: hex).cgColor)
        context.translateBy(x: -offset / factor, y: 0)
        context.addPath(path)
        context.setFillColor(NativeColor.black.cgColor)
        context.fillPath()
        continue
      }
      context.addPath(path)
      if let stroke = part.stroke {
        context.setLineWidth(stroke)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.replacePathWithStrokedPath()
      }
      let rule: CGPathFillRule = part.evenOdd ? .evenOdd : .winding
      switch part.paint {
      case .foreground:
        context.setFillColor((key.foreground ?? .primaryText).resolved(in: environment).cgColor)
        context.fillPath(using: rule)
      case .color(let hex):
        context.setFillColor(NativeColor(hex: hex).resolved(in: environment).cgColor)
        context.fillPath(using: rule)
      case .gradient(let stops):
        guard fill(stops, end: CGPoint(x: 0, y: HarnessMark.side), in: context, rule: rule)
        else { return nil }
      case .sweep(let stops, let opacity):
        let trailing = CGPoint(x: HarnessMark.side, y: 0)
        let reversed = environment.layoutDirection == .rightToLeft
        guard
          fill(
            stops, opacity: opacity, start: reversed ? trailing : .zero,
            end: reversed ? .zero : trailing, in: context, rule: rule)
        else { return nil }
      }
    }
    return context.makeImage()
  }

  private static func monogram(
    _ appearance: HarnessAppearance, style: HarnessIconStyle, context: CGContext,
    environment: NativeViewContext
  ) {
    let side = HarnessMark.side
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let path = unsafe CGPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: side * 0.28,
      cornerHeight: side * 0.28, transform: nil)
    let plain = style != .color || (appearance.tint == nil && !appearance.usesCodexGradient)
    context.addPath(path)
    if plain {
      context.setStrokeColor(
        NativeColor.secondaryText.resolved(in: environment).applyingOpacity(0.6).cgColor)
      context.strokePath()
    } else if appearance.usesCodexGradient {
      _ = fill(
        [0xB1A7FF, 0x7A9DFF, 0x3941FF], end: CGPoint(x: 0, y: side), in: context, rule: .winding)
    } else if let tint = appearance.tint {
      context.setFillColor(tint.cgColor)
      context.fillPath()
    }
    let text = NSAttributedString(
      string: appearance.monogram,
      attributes: [
        .font: NativeFont.systemFont(ofSize: side * 0.5, weight: .bold),
        .foregroundColor: plain ? NativeColor.primaryText.resolved(in: environment) : .white,
      ])
    let line = CTLineCreateWithAttributedString(text)
    let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    context.translateBy(x: 0, y: side)
    context.scaleBy(x: 1, y: -1)
    context.textPosition = CGPoint(x: side / 2 - box.midX, y: side / 2 - box.midY)
    CTLineDraw(line, context)
  }

  private static func fill(
    _ stops: [UInt32], opacity: Double = 1, start: CGPoint = .zero, end: CGPoint,
    in context: CGContext, rule: CGPathFillRule
  ) -> Bool {
    let colors = stops.map { NativeColor(hex: $0, alpha: opacity).cgColor }
    guard colors.count == stops.count,
      let gradient = unsafe CGGradient(
        colorsSpace: context.colorSpace, colors: colors as CFArray, locations: nil)
    else { return false }
    context.saveGState()
    context.clip(using: rule)
    context.drawLinearGradient(gradient, start: start, end: end, options: [])
    context.restoreGState()
    return true
  }
}
