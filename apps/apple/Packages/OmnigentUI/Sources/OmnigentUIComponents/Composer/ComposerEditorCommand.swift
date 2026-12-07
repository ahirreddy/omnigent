import SwiftUI

enum ComposerEditorCommand: Equatable {
  case dictate(listening: Bool)
  case expand(expanded: Bool)

  var identifier: String {
    switch self {
    case .dictate: "composer-mic"
    case .expand: "composer-expand"
    }
  }

  var title: String.LocalizationValue {
    switch self {
    case .dictate(let listening): listening ? "Stop Dictation" : "Dictate"
    case .expand(let expanded): expanded ? "Collapse Editor" : "Expand Editor"
    }
  }

  var symbol: String {
    switch self {
    case .dictate(let listening): listening ? "mic.fill" : "mic"
    case .expand(let expanded):
      expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    }
  }

  var hint: String.LocalizationValue {
    switch self {
    case .dictate: "Types what you say into the message"
    case .expand(let expanded):
      expanded ? "Returns the editor to its usual height" : "Gives the editor more room"
    }
  }

  var help: String.LocalizationValue {
    switch self {
    case .dictate: "Dictate (Option-Command-V)"
    case .expand(let expanded):
      expanded ? "Collapse the editor (Shift-Command-E)" : "Expand the editor (Shift-Command-E)"
    }
  }

  var shortcut: KeyboardShortcut {
    switch self {
    case .dictate: AppShortcuts.dictate
    case .expand: AppShortcuts.expandEditor
    }
  }
}
