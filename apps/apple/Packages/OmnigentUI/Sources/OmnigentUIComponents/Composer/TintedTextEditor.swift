import SwiftUI

/// The composer's text view over a plain-text draft, with its leading command, a shell
/// command's `!` and tagged mentions tinted (``ComposerTokens``). The editor holds an
/// `AttributedString` of its own: typing changes it and the draft follows, and a draft set from
/// outside (a completion, a recalled prompt, a send) replaces it. Only the tints are kept as
/// attributes; anything else a paste or a format command adds is dropped.
///
/// The text view writes its text while it holds its storage, where an update of the view traps
/// on the storage's exclusive access. So the text lives outside SwiftUI's state, and the draft
/// and tints follow in a run loop block, before the window draws: a key lays out once.
struct TintedTextEditor: View {
  @Binding var text: String
  let source: ComposerTokenSource
  /// The untinted text's color. Every character carries one: text with none draws black, even
  /// in dark mode.
  var textColor: Color = Self.systemText
  let arrow: (KeyPress, Bool) -> KeyPress.Result

  @State private var editor = EditorBox()
  @State private var selection = SelectionBox()
  /// Bumped when the editor's text changes other than by typing, so the text view takes it.
  @State private var revision = 0
  @Environment(\.controlAccent) private var accent

  var body: some View {
    let style = TintStyle(
      source: source, base: textColor, tint: accent, fill: accent.opacity(0.12))
    TextEditor(text: typed(style), selection: selected)
      .onKeyPress(keys: [.upArrow, .downArrow], phases: .down) { press in
        let edge = press.key == .upArrow ? editor.value.startIndex : editor.value.endIndex
        let atBoundary =
          !editor.updateScheduled
          && selection.value.indices(in: editor.value) == .insertionPoint(edge)
        return arrow(press, atBoundary)
      }
      // Read here so a bump draws the text view with the box's new text.
      .onChange(of: revision) {}
      .onChange(of: text, initial: true) { draftChanged(style) }
      .onChange(of: style) {
        if retint(style, plain: String(editor.value.characters)) { revision += 1 }
      }
  }

  /// The tints and what they follow.
  private struct TintStyle: Equatable {
    let source: ComposerTokenSource
    let base: Color
    let tint: Color
    let fill: Color

    /// `plain` with only its tokens' tints.
    func styled(_ plain: String) -> AttributedString {
      var text = AttributedString(plain)
      apply(to: &text, tokens: ComposerTokens(draft: plain, source: source).tokens)
      return text
    }

    /// Checks the expected colors in place, ignoring unrelated attributes added by the editor.
    func isTinted(_ text: AttributedString, tokens: [ComposerTokens.Token]) -> Bool {
      if tokens.isEmpty {
        return text.runs.allSatisfy { $0.foregroundColor == base && $0.backgroundColor == nil }
      }
      var cursor = text.startIndex
      var offset = 0
      for token in tokens {
        let start = text.characters.index(cursor, offsetBy: token.range.lowerBound - offset)
        let end = text.characters.index(start, offsetBy: token.range.count)
        guard matches(text[cursor..<start], foreground: base),
          matches(
            text[start..<end], foreground: tint, background: token.kind == .mention ? fill : nil)
        else { return false }
        cursor = end
        offset = token.range.upperBound
      }
      return matches(text[cursor..<text.endIndex], foreground: base)
    }

    private func matches(_ text: AttributedSubstring, foreground: Color, background: Color? = nil)
      -> Bool
    {
      let colors = text.runs[\.foregroundColor, \.backgroundColor]
      return colors.allSatisfy { actualForeground, actualBackground, _ in
        actualForeground == foreground && actualBackground == background
      }
    }

    /// Clears every attribute of `text`, gives it the base color, then tints its tokens.
    func apply(to text: inout AttributedString, tokens: [ComposerTokens.Token]) {
      var base = AttributeContainer()
      base.foregroundColor = self.base
      text.setAttributes(base)
      for token in tokens {
        let start = text.characters.index(text.startIndex, offsetBy: token.range.lowerBound)
        let end = text.characters.index(start, offsetBy: token.range.count)
        text[start..<end].foregroundColor = tint
        if token.kind == .mention { text[start..<end].backgroundColor = fill }
      }
    }
  }

  /// The system's text color, light or dark with the appearance.
  static let systemText: Color = {
    #if os(macOS)
      Color(nsColor: .textColor)
    #else
      Color(uiColor: .label)
    #endif
  }()

  /// The editor's text, outside SwiftUI's state: typing it needs no update of the view.
  private final class EditorBox {
    var value = AttributedString()
    var updateScheduled = false
  }

  /// The caret and selection, outside SwiftUI's state: moving them needs no update of the view.
  private final class SelectionBox {
    var value = AttributedTextSelection()
  }

  private var selected: Binding<AttributedTextSelection> {
    Binding(get: { selection.value }, set: { selection.value = $0 })
  }

  /// The editor's text. The text view sets it while it holds its storage; the draft and tints
  /// follow once it lets go.
  private func typed(_ style: TintStyle) -> Binding<AttributedString> {
    Binding(
      get: { editor.value },
      set: { typed in
        editor.value = typed
        guard !editor.updateScheduled else { return }
        editor.updateScheduled = true
        // A run loop block, not the main queue: it runs in a nested run loop too.
        RunLoop.main.perform(inModes: [.common]) {
          MainActor.assumeIsolated {
            editor.updateScheduled = false
            follow(style)
          }
        }
      })
  }

  /// The draft follows the typed text and the tints its tokens; either change draws the text
  /// view again in one update.
  private func follow(_ style: TintStyle) {
    let plain = String(editor.value.characters)
    let retinted = retint(style, plain: plain)
    if plain != text {
      text = plain
    } else if retinted {
      revision += 1
    }
  }

  /// A draft set from outside replaces the editor's text, with the caret at its end.
  private func draftChanged(_ style: TintStyle) {
    guard String(editor.value.characters) != text else { return }
    editor.value = style.styled(text)
    selection.value = AttributedTextSelection(insertionPoint: editor.value.endIndex)
    revision += 1
  }

  /// Puts the tints where the text's tokens are now, keeping the selection, when they moved
  /// (a character typed after a token takes its tint until here).
  /// - Returns: Whether the tints moved.
  private func retint(_ style: TintStyle, plain: String) -> Bool {
    let tokens = ComposerTokens(draft: plain, source: style.source).tokens
    guard !style.isTinted(editor.value, tokens: tokens) else { return false }
    editor.value.transform(updating: &selection.value) { text in
      style.apply(to: &text, tokens: tokens)
    }
    return true
  }
}
