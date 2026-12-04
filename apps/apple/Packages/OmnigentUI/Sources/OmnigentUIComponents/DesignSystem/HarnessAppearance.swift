public import SwiftUI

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
  public var tint: Color? {
    switch identifier {
    case "claude", "claude-sdk": Color(hex: 0xD97757)
    default: nil
    }
  }

  /// Codex and OpenAI Agents use the web's vertical gradient.
  var usesCodexGradient: Bool { identifier == "codex" || identifier == "openai-agents" }

  static let codexGradient = [Color(hex: 0xB1A7FF), Color(hex: 0x7A9DFF), Color(hex: 0x3941FF)]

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

/// A harness monogram in a rounded square, sized by the caller.
struct HarnessGlyph: View {
  let harness: String?
  var size: CGFloat = 18
  /// Draws the outlined monogram whatever the harness's brand color.
  var isMonochrome = false

  var body: some View {
    let appearance = HarnessAppearance(harness: harness)
    let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
    let isPlain = isMonochrome || (appearance.tint == nil && !appearance.usesCodexGradient)
    Text(verbatim: appearance.monogram)
      .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
      .foregroundStyle(isPlain ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
      .frame(width: size, height: size)
      .background {
        if isPlain {
          shape.strokeBorder(.secondary.opacity(0.6), lineWidth: 1)
        } else if appearance.usesCodexGradient {
          shape.fill(
            LinearGradient(
              colors: HarnessAppearance.codexGradient,
              startPoint: .top, endPoint: .bottom))
        } else if let tint = appearance.tint {
          shape.fill(tint)
        }
      }
      .accessibilityElement()
      .accessibilityLabel(appearance.label)
      .accessibilityAddTraits(.isImage)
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
