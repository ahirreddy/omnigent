import Foundation
import Observation
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#endif

/// References belong only to this mounted editor. Its tray owns the files sent to the agent.
@Observable
final class ComposerPasteReferences {
  private var owner: ObjectIdentifier?
  private var files: [String: String] = [:]
  @ObservationIgnored private var deleted: [String: (name: String, previousText: String)] = [:]
  @ObservationIgnored private var lastText = ""

  func load(_ providers: [NSItemProvider], target: ComposerPasteTarget?, state: ComposerViewState)
    async -> AttachmentLoading.Result
  {
    #if os(macOS)
      if let target {
        let insertion = caret()
        let result = await AttachmentLoading.providers(providers)
        return AttachmentLoading.Result(
          failures: result.failures
            + stage(result.inputs, at: insertion, target: target, state: state))
      }
    #endif
    return await AttachmentLoading.providers(providers)
  }

  func names(in tray: [DraftAttachment], target: ComposerPasteTarget?) -> [String] {
    guard owner == target?.owner, !files.isEmpty else { return [] }
    return tray.compactMap { files[$0.id] }
  }

  func reset() {
    files = [:]
    owner = nil
    deleted = [:]
    lastText = ""
  }

  func retainFiles(_ ids: [String]) {
    let present = Set(ids)
    if !files.keys.allSatisfy(present.contains) {
      files = files.filter { present.contains($0.key) }
    }
    deleted = deleted.filter { present.contains($0.key) }
  }

  func edited(_ value: String, isUndoOrRedo: Bool) {
    guard value != lastText || isUndoOrRedo, !files.isEmpty || !deleted.isEmpty else { return }
    for (id, name) in files where ComposerTokens.mentions(in: value, paths: [name]).isEmpty {
      deleted[id] = (name, lastText)
      files[id] = nil
    }
    for (id, point) in deleted where value == point.previousText {
      if isUndoOrRedo { files[id] = point.name }
      deleted[id] = nil
    }
    lastText = value
  }

  #if os(macOS)
    @ObservationIgnored weak var editor: NSTextView?
    @ObservationIgnored var pasteOwner: ObjectIdentifier? {
      didSet { if oldValue != pasteOwner { reset() } }
    }

    struct Caret {
      weak var editor: NSTextView?
      let range: NSRange
      let value: String
    }

    var activeEditor: NSTextView? {
      guard let editor, unsafe editor.window?.firstResponder === editor,
        editor.isEditable
      else { return nil }
      return editor
    }

    func caret() -> Caret? {
      guard let editor = activeEditor else { return nil }
      return Caret(editor: editor, range: editor.selectedRange(), value: editor.string)
    }

    func stage(
      _ inputs: [ComposerAttachmentInput], at caret: Caret?, target: ComposerPasteTarget,
      state: ComposerViewState, largeText: Bool = false
    ) -> [String] {
      let original = caret?.value ?? ""
      var reserved = Set(state.attachments.map(\.title) + state.mentions)
      var staged: [String: String] = [:]
      var names: [String] = []
      var failures: [String] = []
      for input in inputs {
        do {
          let file = try input.contents()
          let name = Self.availableName(
            file.name, reserved: reserved,
            text: ([original] + state.quotes.map(\.before)).joined(separator: "\n"))
          guard let id = target.stage(name, file.mediaType, file.data, largeText) else {
            failures.append("Could not attach \(name).")
            continue
          }
          reserved.insert(name)
          names.append(name)
          staged[id] = name
        } catch {
          failures.append(error.localizedDescription)
        }
      }
      guard !names.isEmpty, let caret, let editor = caret.editor, activeEditor === editor,
        pasteOwner == target.owner,
        editor.string == original, editor.selectedRange() == caret.range,
        let selected = Range(caret.range, in: original)
      else { return failures }
      if owner != target.owner { files = [:] }
      owner = target.owner
      lastText = original
      files.merge(staged) { _, new in new }
      let prefix = original[..<selected.lowerBound].last.map { $0.isWhitespace ? "" : " " } ?? ""
      let suffix = original[selected.upperBound...].first?.isWhitespace == true ? "" : " "
      let tokens = names.map { "@" + $0 }.joined(separator: " ")
      editor.breakUndoCoalescing()
      let replacement = prefix + tokens + suffix
      editor.insertText(replacement, replacementRange: caret.range)
      lastText = editor.string
      editor.setSelectedRange(
        NSRange(location: caret.range.location + replacement.utf16.count, length: 0))
      editor.breakUndoCoalescing()
      return failures
    }

    static func availableName(_ suggested: String, reserved: Set<String>, text: String) -> String {
      let cleaned = suggested.components(separatedBy: .controlCharacters.union(.newlines))
        .joined(separator: " ").split(separator: " ").joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let original = cleaned.isEmpty ? "pasted-file" : cleaned
      let dot =
        original.lastIndex(of: ".").flatMap { $0 == original.startIndex ? nil : $0 }
        ?? original.endIndex
      var name = original
      var number = 2
      while reserved.contains(name) || !ComposerTokens.mentions(in: text, paths: [name]).isEmpty {
        name = "\(original[..<dot]) (\(number))\(original[dot...])"
        number += 1
      }
      return name
    }

    func backspace() -> Bool {
      let names = Array(files.values)
      guard !names.isEmpty, let caret = caret(), let editor = caret.editor, caret.range.length == 0,
        let insertion = Range(caret.range, in: caret.value)?.lowerBound
      else { return false }
      let characters = caret.value
      let offset = characters.distance(from: characters.startIndex, to: insertion)
      let afterSpace = characters[..<insertion].last == " "
      guard
        let token = ComposerTokens.mentions(in: characters, paths: names).first(where: {
          $0.upperBound == offset || (afterSpace && $0.upperBound == offset - 1)
        })
      else { return false }
      let start = characters.index(characters.startIndex, offsetBy: token.lowerBound)
      editor.breakUndoCoalescing()
      let replacement = NSRange(start..<insertion, in: characters)
      lastText = caret.value
      editor.insertText("", replacementRange: replacement)
      edited(editor.string, isUndoOrRedo: false)
      editor.setSelectedRange(NSRange(location: replacement.location, length: 0))
      editor.breakUndoCoalescing()
      return true
    }
  #endif
}
