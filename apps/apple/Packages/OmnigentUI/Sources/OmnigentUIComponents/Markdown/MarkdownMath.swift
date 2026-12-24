import Foundation

/// TeX math in agent markdown, as the web renders it: `$$…$$` and `\[…\]` on their own lines
/// are display math, `\(…\)` and `$$…$$` inside a line are inline math, and a single `$` stays
/// prose (currency, shell variables). Code is never touched.
///
/// Before parsing, ``delimited(_:)`` rewrites display math to a ```` ```math ```` fence and inline
/// math to inline code tagged with ``inlineMarker``, so the markdown parser keeps the TeX
/// verbatim. ``unicode(_:)`` then draws the TeX natively with Unicode symbols, superscripts
/// and subscripts; no web view is involved.
nonisolated enum MarkdownMath {
  /// Starts the inline code that holds inline math.
  static let inlineMarker: Character = "\u{E000}"

  /// `text` with its math rewritten for the parser, or `text` itself when it has none.
  static func delimited(_ text: String) -> String {
    guard mayContainMath(text) else { return text }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    var output: [String] = []
    var fence: Substring?
    var index = 0
    while index < lines.count {
      let line = lines[index]
      let trimmed = line.drop(while: { $0 == " " })
      if let marker = fenceMarker(trimmed) {
        if fence == nil {
          fence = marker
        } else if let open = fence, marker.first == open.first, marker.count >= open.count {
          fence = nil
        }
      }
      if fence != nil || fenceMarker(trimmed) != nil {
        output.append(String(line))
        index += 1
        continue
      }
      if trimmed.first == "$" || trimmed.first == "\\",
        let (tex, end) = displayMath(lines, from: index)
      {
        let indent = String(line.prefix(while: { $0 == " " }))
        output.append(indent + "```math")
        output += tex.split(separator: "\n", omittingEmptySubsequences: false).map {
          indent + $0
        }
        output.append(indent + "```")
        index = end + 1
        continue
      }
      output.append(mayContainMath(line) ? inlineMath(String(line)) : String(line))
      index += 1
    }
    return output.joined(separator: "\n")
  }

  /// The TeX of inline code that ``delimited(_:)`` made from inline math.
  static func inlineSource(_ code: String) -> String? {
    guard code.first == inlineMarker else { return nil }
    return String(code.dropFirst())
  }

  private static func mayContainMath(_ text: some StringProtocol) -> Bool {
    var previous: UInt8 = 0
    for byte in text.utf8 {
      if previous == UInt8(ascii: "$"), byte == UInt8(ascii: "$") { return true }
      if previous == UInt8(ascii: "\\"), byte == UInt8(ascii: "(") || byte == UInt8(ascii: "[") {
        return true
      }
      previous = byte
    }
    return false
  }

  private static func fenceMarker(_ line: Substring) -> Substring? {
    guard let first = line.first, first == "`" || first == "~" else { return nil }
    let marker = line.prefix(while: { $0 == first })
    return marker.count >= 3 ? marker : nil
  }

  /// Display math starting on line `start`: the TeX and the line it closes on.
  private static func displayMath(_ lines: [Substring], from start: Int) -> (String, Int)? {
    let first = lines[start].trimmingCharacters(in: .whitespaces)
    let (open, close) =
      first.hasPrefix("$$") ? ("$$", "$$") : first.hasPrefix("\\[") ? ("\\[", "\\]") : ("", "")
    guard !open.isEmpty else { return nil }
    let rest = first.dropFirst(open.count)
    if rest.count >= close.count, rest.hasSuffix(close), !rest.dropLast(close.count).isEmpty {
      // `$$x$$` alone on its line.
      let tex = rest.dropLast(close.count)
      return tex.contains(close) ? nil : (tex.trimmingCharacters(in: .whitespaces), start)
    }
    guard rest.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    var body: [String] = []
    for index in lines.indices.dropFirst(start + 1) {
      let line = lines[index].trimmingCharacters(in: .whitespaces)
      if line.hasSuffix(close) {
        body.append(String(line.dropLast(close.count)))
        return (body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), index)
      }
      if line.isEmpty { return nil }
      body.append(line)
    }
    return nil
  }

  /// `line` with `\(…\)`, `\[…\]` and `$$…$$` turned into tagged inline code, outside inline
  /// code.
  private static func inlineMath(_ line: String) -> String {
    let characters = Array(line)
    var output = ""
    var index = 0
    while index < characters.count {
      let character = characters[index]
      if character == "`" {
        // Copy an inline code span whole.
        let run = characters[index...].prefix(while: { $0 == "`" }).count
        let closing = codeSpanEnd(characters, from: index + run, run: run)
        output += String(characters[index..<closing])
        index = closing
        continue
      }
      if character == "\\", index + 1 < characters.count {
        let next = characters[index + 1]
        let closer: Character? = next == "(" ? ")" : next == "[" ? "]" : nil
        if let closer, let end = find(["\\", closer], in: characters, from: index + 2) {
          output += code(String(characters[index + 2..<end]))
          index = end + 2
          continue
        }
        output += String([character, next])
        index += 2
        continue
      }
      if character == "$", index + 1 < characters.count, characters[index + 1] == "$",
        let end = find(["$", "$"], in: characters, from: index + 2), end > index + 2
      {
        output += code(String(characters[index + 2..<end]))
        index = end + 2
        continue
      }
      output.append(character)
      index += 1
    }
    return output
  }

  private static func codeSpanEnd(_ characters: [Character], from start: Int, run: Int) -> Int {
    var index = start
    while index < characters.count {
      guard characters[index] == "`" else {
        index += 1
        continue
      }
      let length = characters[index...].prefix(while: { $0 == "`" }).count
      if length == run { return index + length }
      index += length
    }
    return characters.count
  }

  private static func find(_ pair: [Character], in characters: [Character], from start: Int)
    -> Int?
  {
    var index = start
    while index + 1 < characters.count {
      if characters[index] == pair[0], characters[index + 1] == pair[1] { return index }
      index += 1
    }
    return nil
  }

  /// Inline code holding `tex`, fenced with more backticks than it contains.
  private static func code(_ tex: String) -> String {
    var longest = 0
    var current = 0
    for character in tex {
      current = character == "`" ? current + 1 : 0
      longest = max(longest, current)
    }
    let fence = String(repeating: "`", count: longest + 1)
    let padding = tex.hasSuffix("`") ? " " : ""
    return fence + String(inlineMarker) + tex.trimmingCharacters(in: .whitespaces) + padding
      + fence
  }
}

/// Draws TeX as plain Unicode text: Greek letters and operators as symbols, `^`/`_` as
/// superscript and subscript characters where Unicode has them, `\frac{a}{b}` as `a/b`,
/// `\sqrt{x}` as `√x`. Commands it does not know stay as written.
nonisolated struct MathText {
  private let characters: [Character]
  private var index = 0

  /// `tex` as Unicode text.
  static func unicode(_ tex: String) -> String {
    var parser = Self(characters: Array(tex))
    return parser.sequence(until: nil).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private init(characters: [Character]) {
    self.characters = characters
  }

  /// Text until `closer` (consumed) or the end.
  private mutating func sequence(until closer: Character?) -> String {
    var output = ""
    while index < characters.count {
      let character = characters[index]
      if character == closer {
        index += 1
        return output
      }
      output += element()
    }
    return output
  }

  /// One element: a group, command, script or character.
  private mutating func element() -> String {
    let character = characters[index]
    index += 1
    switch character {
    case "{": return sequence(until: "}")
    case "\\": return command()
    case "^": return Self.script(argument(), map: Self.superscripts, marker: "^")
    case "_": return Self.script(argument(), map: Self.subscripts, marker: "_")
    case "&": return " "
    case "~": return "\u{00A0}"
    default: return String(character)
    }
  }

  /// The next element as an argument (a group or one character or command).
  private mutating func argument() -> String {
    while index < characters.count, characters[index] == " " { index += 1 }
    guard index < characters.count else { return "" }
    return element()
  }

  private mutating func command() -> String {
    guard index < characters.count else { return "\\" }
    let first = characters[index]
    guard first.isLetter else {
      index += 1
      return Self.spacing[first] ?? String(first)
    }
    var name = ""
    while index < characters.count, characters[index].isLetter {
      name.append(characters[index])
      index += 1
    }
    switch name {
    case "frac", "dfrac", "tfrac":
      let numerator = argument()
      let denominator = argument()
      return Self.grouped(numerator) + "/" + Self.grouped(denominator)
    case "sqrt": return "√" + Self.grouped(argument())
    case "text", "textrm", "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "operatorname",
      "boldsymbol", "mathcal", "textbf", "textit", "mathbb":
      let content = argument()
      return name == "mathbb" ? String(content.map { Self.doubleStruck[$0] ?? $0 }) : content
    case "begin", "end":
      _ = argument()
      return ""
    case "left", "right", "big", "Big", "bigl", "bigr", "Bigl", "Bigr", "displaystyle":
      return ""
    default:
      return Self.symbols[name] ?? "\\" + name
    }
  }

  private static func grouped(_ text: String) -> String {
    text.count > 1 && text.contains(where: { "+-−*/ =".contains($0) }) ? "(\(text))" : text
  }

  private static func script(_ text: String, map: [Character: Character], marker: String)
    -> String
  {
    let mapped = text.compactMap { map[$0] }
    if mapped.count == text.count { return String(mapped) }
    return marker + (text.count == 1 ? text : "(\(text))")
  }

  private static let spacing: [Character: String] = [
    ",": "\u{2009}", ";": " ", ":": " ", "!": "", " ": " ", "\\": "\n", "{": "{", "}": "}",
    "%": "%", "$": "$", "#": "#", "&": "&", "_": "_", "|": "‖",
  ]

  private static let superscripts: [Character: Character] = [
    "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸",
    "9": "⁹", "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ",
    "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ", "e": "ᵉ", "f": "ᶠ", "g": "ᵍ", "h": "ʰ", "j": "ʲ",
    "k": "ᵏ", "l": "ˡ", "m": "ᵐ", "o": "ᵒ", "p": "ᵖ", "r": "ʳ", "s": "ˢ", "t": "ᵗ", "u": "ᵘ",
    "v": "ᵛ", "w": "ʷ", "x": "ˣ", "y": "ʸ", "z": "ᶻ", "T": "ᵀ", "′": "′", "*": "*",
  ]

  private static let subscripts: [Character: Character] = [
    "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈",
    "9": "₉", "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎", "a": "ₐ", "e": "ₑ",
    "h": "ₕ", "i": "ᵢ", "j": "ⱼ", "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ", "p": "ₚ",
    "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ", "v": "ᵥ", "x": "ₓ",
  ]

  private static let doubleStruck: [Character: Character] = [
    "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "E": "𝔼",
  ]

  // A symbol table reads best as one literal.
  // swiftlint:disable:next closure_body_length
  private static let symbols: [String: String] = {
    let greek: [String: String] = [
      "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε",
      "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
      "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ",
      "tau": "τ", "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ",
      "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ",
      "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
    ]
    let operators: [String: String] = [
      "times": "×", "cdot": "·", "div": "÷", "pm": "±", "mp": "∓", "ast": "∗", "circ": "∘",
      "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠", "approx": "≈",
      "equiv": "≡", "sim": "∼", "simeq": "≃", "propto": "∝", "ll": "≪", "gg": "≫",
      "infty": "∞", "partial": "∂", "nabla": "∇", "sum": "∑", "prod": "∏", "int": "∫",
      "oint": "∮", "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆",
      "supset": "⊃", "supseteq": "⊇", "cup": "∪", "cap": "∩", "emptyset": "∅",
      "varnothing": "∅", "forall": "∀", "exists": "∃", "neg": "¬", "lnot": "¬", "land": "∧",
      "wedge": "∧", "lor": "∨", "vee": "∨", "oplus": "⊕", "otimes": "⊗", "perp": "⊥",
      "parallel": "∥", "angle": "∠", "degree": "°", "prime": "′", "ldots": "…", "dots": "…",
      "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ",
      "to": "→", "rightarrow": "→", "leftarrow": "←", "Rightarrow": "⇒", "Leftarrow": "⇐",
      "leftrightarrow": "↔", "Leftrightarrow": "⇔", "iff": "⇔", "implies": "⇒", "mapsto": "↦",
      "uparrow": "↑", "downarrow": "↓", "langle": "⟨", "rangle": "⟩", "lceil": "⌈",
      "rceil": "⌉", "lfloor": "⌊", "rfloor": "⌋", "mid": "∣", "quad": "\u{2003}",
      "qquad": "\u{2003}\u{2003}", "log": "log", "ln": "ln", "exp": "exp", "sin": "sin",
      "cos": "cos", "tan": "tan", "lim": "lim", "max": "max", "min": "min", "det": "det",
      "therefore": "∴", "because": "∵", "star": "⋆", "bullet": "•", "checkmark": "✓",
    ]
    return greek.merging(operators) { first, _ in first }
  }()
}

/// Marks inline math with its TeX: typeset when it is ready, else drawn in the serif math face.
nonisolated enum MathSpanAttribute: AttributedStringKey {
  typealias Value = String
  static let name = "omnigent.math"
}
