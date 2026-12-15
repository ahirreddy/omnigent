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
