import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The caller's saved guidance for automatic session titles, as the server reports it.
nonisolated public enum TitleInstructionsState: Hashable, Sendable {
  /// Being read.
  case loading
  /// The read failed.
  case failed
  /// Read: the saved guidance (empty when none) and the server's limit in characters.
  case ready(saved: String, maxChars: Int)

  /// How many characters the server counts in `draft`: Unicode scalars once trimmed, so an
  /// emoji counts as one.
  public static func length(of draft: String) -> Int {
    draft.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
  }
}

/// Settings > Sessions: title instructions the server adds when it names the caller's sessions,
/// as the web's General > Sessions control.
struct SessionTitleInstructionsPane: SettingsPane {
  let state: TitleInstructionsState
  let actions: ServerSettingsActions

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let draft = NativeValue.local("")
    let saving = NativeValue.local(false)
    let notice = NativeValue<String?>.local(nil)
    let form = SettingsColumn(in: context)
    let editor = titleEditor(input, draft: draft, saving: saving, form: form, in: context)
    let buttons = ObservedContent {
      let pane = input.value
      return pane.commands(draft.value, saving: saving.value, in: context) { instructions in
        guard !saving.value, let save = pane.actions.saveTitleInstructions else { return }
        saving.value = true
        notice.value = nil
        Task {
          let saved = await save(instructions)
          saving.value = false
          if saved {
            notice.value =
              instructions == nil ? "Title instructions cleared" : "Title instructions saved"
          }
        }
      }
    }
    let controls = NativeStack(
      spacing: 8,
      views: [
        buttons,
        ObservedContent {
          notice.value.map { context.formDetail($0) }
        },
      ])
    form.stack.append(
      settingsGroup(
        "Title instructions",
        footer:
          "Guidance for automatic session titles, such as a format, language or prefix. Leave "
          + "blank to use the server's title instructions, or the default prompt.",
        in: context, rows: [editor, controls]))
    form.apply(context)
    return form
  }

  private static func titleEditor(
    _ input: NativeValue<Self>, draft: NativeValue<String>, saving: NativeValue<Bool>,
    form: SettingsColumn, in context: NativeViewContext
  ) -> NativeView {
    let editor = ContentField(
      "e.g. Start every title with the ticket id, like OMNI-123.",
      text: draft, lines: 6...14, in: context)
    editor.describeContent("Title instructions")
    editor.identify("settings.session-title-instructions")
    var loaded: TitleInstructionsState?
    form.onUpdate { context in
      let state = input.value.state
      if case .ready(let saved, _) = state {
        if loaded != state { draft.value = saved }
        editor.setEditable(context.isEnabled && !saving.value)
      } else {
        editor.setEditable(false)
      }
      loaded = state
    }
    return editor
  }

  private func commands(
    _ draft: String, saving: Bool, in context: NativeViewContext,
    persist: @escaping (String?) -> Void
  ) -> NativeView {
    let prefix = "settings.session-title-instructions."
    var buttons: [NativeView] = []
    let status: String
    var tooLong = false
    switch state {
    case .failed:
      status = "Couldn't load your title instructions."
      if let retry = actions.load {
        let button = ContentAction("Retry", in: context) { retry(.sessions) }
        button.identify(prefix + "retry")
        buttons.append(button)
      }
    case .loading:
      status = "Loading…"
    case .ready(let saved, let limit):
      let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      let count = TitleInstructionsState.length(of: draft)
      let dirty = saved != trimmed
      tooLong = count > limit
      status = "\(count) / \(limit) characters" + (tooLong ? " — shorten to save" : "")
      if !saved.isEmpty {
        let clear = ContentAction("Clear", in: context) { persist(nil) }
        clear.identify(prefix + "clear")
        clear.isEnabled =
          context.isEnabled && !saving && !dirty && actions.saveTitleInstructions != nil
        buttons.append(clear)
      }
      let save = ContentAction(saving ? "Saving…" : "Save", in: context) {
        persist(trimmed.isEmpty ? nil : trimmed)
      }
      save.identify(prefix + "save")
      save.isEnabled =
        context.isEnabled && dirty && !tooLong && !saving && actions.saveTitleInstructions != nil
      buttons.append(save)
    }
    let label = context.formDetail(status, color: tooLong ? .systemRed : .secondaryText)
    label.identify(prefix + "status")
    return context.settingsActions(buttons, leading: label)
  }
}
