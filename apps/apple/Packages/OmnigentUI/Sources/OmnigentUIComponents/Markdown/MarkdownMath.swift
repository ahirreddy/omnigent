import Foundation

nonisolated enum MarkdownMath {
  static let inlineMarker: Character = "\u{E000}"
  static func delimited(_ text: String) -> String {
    guard mayContainMath(text) else { return text }
    let lines = text.rawLines
    var (output, fence, idx) = ([] as [String], nil as Substring?, 0)
    while idx < lines.count {
      let (line, trimmed) = (lines[idx], lines[idx].drop(while: { $0 == " " }))
      let run =
        trimmed.first == "`" || trimmed.first == "~"
        ? trimmed.prefix(while: { $0 == trimmed.first }) : ""
      let marker: Substring? = run.count >= 3 ? run : nil
      if let marker {
        if fence == nil {
          fence = marker
        } else if let open = fence, marker.first == open.first, marker.count >= open.count {
          fence = nil
        }
      }
      if fence == nil, marker == nil, trimmed.first == "$" || trimmed.first == "\\",
        let (tex, end) = displayMath(lines, from: idx)
      {
        let indent = String(line.prefix(while: { $0 == " " }))
        output += [indent + "```math"] + tex.rawLines.map { indent + $0 } + [indent + "```"]
        idx = end + 1
      } else {
        output.append(
          fence == nil && marker == nil && mayContainMath(line)
            ? inlineMath(String(line)) : String(line))
        idx += 1
      }
    }
    return output.nlJoined
  }
  static func inlineSource(_ code: String) -> String? {
    code.first == inlineMarker ? String(code.dropFirst()) : nil
  }
  private static func mayContainMath(_ text: some StringProtocol) -> Bool {
    zip(text.utf8, text.utf8.dropFirst()).contains {
      ($0 == 36 && $1 == 36) || ($0 == 92 && ($1 == 40 || $1 == 91))
    }
  }
  private static func displayMath(_ lines: [Substring], from start: Int) -> (String, Int)? {
    let first = lines[start].trimmedSpaces
    let (open, close) =
      first.hasPrefix("$$") ? ("$$", "$$") : first.hasPrefix("\\[") ? ("\\[", "\\]") : ("", "")
    guard !open.isEmpty else { return nil }
    let rest = first.dropFirst(open.count)
    if rest.count >= close.count, rest.hasSuffix(close), !rest.dropLast(close.count).isEmpty {
      let tex = rest.dropLast(close.count)
      return tex.contains(close) ? nil : (tex.trimmedSpaces, start)
    }
    guard rest.trimmedSpaces.isEmpty else { return nil }
    var body: [String] = []
    for idx in lines.indices.dropFirst(start + 1) {
      let line = lines[idx].trimmedSpaces
      if line.hasSuffix(close) {
        body.append(String(line.dropLast(close.count)))
        return (body.nlJoined.trimmed, idx)
      }
      if line.isEmpty { return nil }
      body.append(line)
    }
    return nil
  }
  private static func inlineMath(_ line: String) -> String {
    let chars = Array(line)
    var (output, idx) = ("", 0)
    while idx < chars.count {
      let char = chars[idx]
      if char == "`" {
        let run = chars[idx...].prefix(while: { $0 == "`" }).count
        var pos = idx + run
        while pos < chars.count {
          let len = chars[pos] == "`" ? chars[pos...].prefix(while: { $0 == "`" }).count : 0
          pos += max(1, len)
          if len == run { break }
        }
        (output, idx) = (output + String(chars[idx..<pos]), pos)
      } else if idx + 1 < chars.count, char == "\\" {
        let next = chars[idx + 1]
        if let closer: Character = next == "(" ? ")" : next == "[" ? "]" : nil,
          let end = find("\\", closer, in: chars, from: idx + 2)
        {
          (output, idx) = (output + code(String(chars[idx + 2..<end])), end + 2)
        } else {
          (output, idx) = (output + String([char, next]), idx + 2)
        }
      } else if idx + 1 < chars.count, char == "$", chars[idx + 1] == "$",
        let end = find("$", "$", in: chars, from: idx + 2), end > idx + 2
      {
        (output, idx) = (output + code(String(chars[idx + 2..<end])), end + 2)
      } else {
        output.append(char)
        idx += 1
      }
    }
    return output
  }
  private static func find(
    _ first: Character, _ second: Character, in chars: [Character], from start: Int
  ) -> Int? {
    (start..<max(start, chars.count - 1)).first { chars[$0] == first && chars[$0 + 1] == second }
  }
  private static func code(_ tex: String) -> String {
    let fence = String(
      repeating: "`", count: (tex.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0) + 1)
    let suffix = tex.hasSuffix("`") ? " " : ""
    return fence + String(inlineMarker) + tex.trimmedSpaces + suffix + fence
  }
}
nonisolated struct MathText {
  private let chars: [Character]
  private var idx = 0
  static func unicode(_ tex: String) -> String {
    var parser = Self(chars: Array(tex))
    return parser.sequence(until: nil).trimmed
  }
  private mutating func sequence(until closer: Character?) -> String {
    var output = ""
    while idx < chars.count {
      if chars[idx] == closer {
        idx += 1
        return output
      }
      output += element()
    }
    return output
  }
  private mutating func element() -> String {
    let char = chars[idx]
    idx += 1
    return switch char {
    case "{": sequence(until: "}")
    case "\\": command()
    case "^": Self.script(argument(), map: Self.superscripts, marker: "^")
    case "_": Self.script(argument(), map: Self.subscripts, marker: "_")
    case "&": " "
    case "~": "\u{00A0}"
    default: String(char)
    }
  }
  private mutating func argument() -> String {
    while idx < chars.count, chars[idx] == " " { idx += 1 }
    return idx < chars.count ? element() : ""
  }
  private mutating func command() -> String {
    guard idx < chars.count else { return "\\" }
    let first = chars[idx]
    guard first.isLetter else {
      idx += 1
      return Self.spacing[first] ?? String(first)
    }
    let start = idx
    while idx < chars.count, chars[idx].isLetter { idx += 1 }
    let name = String(chars[start..<idx])
    switch name {
    case "frac", "dfrac", "tfrac": return Self.grouped(argument()) + "/" + Self.grouped(argument())
    case "sqrt": return "√" + Self.grouped(argument())
    case "text", "textrm", "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "operatorname",
      "boldsymbol", "mathcal", "textbf", "textit", "mathbb":
      let content = argument()
      return name == "mathbb" ? String(content.map { Self.doubleStruck[$0] ?? $0 }) : content
    case "begin", "end":
      _ = argument()
      return ""
    case "left", "right", "big", "Big", "bigl", "bigr", "Bigl", "Bigr", "displaystyle": return ""
    default: return Self.symbols[name] ?? "\\" + name
    }
  }
  private static func grouped(_ text: String) -> String {
    text.count > 1 && text.contains(where: { "+-−*/ =".contains($0) }) ? "(\(text))" : text
  }
  private static func script(_ text: String, map: [Character: Character], marker: String) -> String
  {
    let mapped = text.compactMap { map[$0] }
    return mapped.count == text.count
      ? String(mapped) : marker + (text.count == 1 ? text : "(\(text))")
  }
  private static func charMap(_ keys: String, _ values: String) -> [Character: Character] {
    Dictionary(uniqueKeysWithValues: zip(keys, values))
  }
  private static let spacing: [Character: String] = [
    ",": "\u{2009}", ";": " ", ":": " ", "!": "", " ": " ", "\\": "\n", "{": "{", "}": "}",
    "%": "%", "$": "$", "#": "#", "&": "&", "_": "_", "|": "‖",
  ]
  private static let superscripts = charMap(
    "0123456789+-−=()niabcdefghjklmoprstuvwxyzT′*",
    "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁻⁼⁽⁾ⁿⁱᵃᵇᶜᵈᵉᶠᵍʰʲᵏˡᵐᵒᵖʳˢᵗᵘᵛʷˣʸᶻᵀ′*")
  private static let subscripts = charMap(
    "0123456789+-−=()aehijklmnoprstuvx", "₀₁₂₃₄₅₆₇₈₉₊₋₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ")
  private static let doubleStruck = charMap("RNZQCPE", "ℝℕℤℚℂℙ𝔼")
  private static let symbols: [String: String] = {
    let raw =
      "alpha:α beta:β gamma:γ delta:δ epsilon:ϵ varepsilon:ε zeta:ζ eta:η theta:θ vartheta:ϑ "
      + "iota:ι kappa:κ lambda:λ mu:μ nu:ν xi:ξ pi:π rho:ρ sigma:σ tau:τ upsilon:υ phi:ϕ varphi:φ "
      + "chi:χ psi:ψ omega:ω Gamma:Γ Delta:Δ Theta:Θ Lambda:Λ Xi:Ξ Pi:Π Sigma:Σ Upsilon:Υ Phi:Φ "
      + "Psi:Ψ Omega:Ω times:× cdot:· div:÷ pm:± mp:∓ ast:∗ circ:∘ leq:≤ le:≤ geq:≥ ge:≥ neq:≠ "
      + "ne:≠ approx:≈ equiv:≡ sim:∼ simeq:≃ propto:∝ ll:≪ gg:≫ infty:∞ partial:∂ nabla:∇ sum:∑ "
      + "prod:∏ int:∫ oint:∮ in:∈ notin:∉ ni:∋ subset:⊂ subseteq:⊆ supset:⊃ supseteq:⊇ cup:∪ "
      + "cap:∩ emptyset:∅ varnothing:∅ forall:∀ exists:∃ neg:¬ lnot:¬ land:∧ wedge:∧ lor:∨ vee:∨ "
      + "oplus:⊕ otimes:⊗ perp:⊥ parallel:∥ angle:∠ degree:° prime:′ ldots:… dots:… cdots:⋯ "
      + "vdots:⋮ ddots:⋱ hbar:ℏ ell:ℓ Re:ℜ Im:ℑ to:→ rightarrow:→ leftarrow:← Rightarrow:⇒ "
      + "Leftarrow:⇐ leftrightarrow:↔ Leftrightarrow:⇔ iff:⇔ implies:⇒ mapsto:↦ uparrow:↑ "
      + "downarrow:↓ langle:⟨ rangle:⟩ lceil:⌈ rceil:⌉ lfloor:⌊ rfloor:⌋ mid:∣ quad:\u{2003} "
      + "qquad:\u{2003}\u{2003} log ln exp sin cos tan lim max min det therefore:∴ because:∵ "
      + "star:⋆ bullet:• checkmark:✓"
    return Dictionary(
      uniqueKeysWithValues: raw.split(separator: " ").map { entry in
        let pair = entry.split(separator: ":", maxSplits: 1)
        return (String(pair[0]), String(pair.count > 1 ? pair[1] : pair[0]))
      })
  }()
}
nonisolated enum MathSpanAttribute: AttributedStringKey {
  typealias Value = String
  static let name = "omnigent.math"
}
