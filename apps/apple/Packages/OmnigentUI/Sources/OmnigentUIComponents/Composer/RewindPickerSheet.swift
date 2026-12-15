import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The `/rewind` picker's state (the web's `RewindPicker`).
nonisolated public struct RewindPickerState: Hashable, Sendable {
  /// One prompt to continue from just before.
  public struct Prompt: Hashable, Sendable, Identifiable {
    /// The prompt's item id.
    public var id: String
    /// Its text; empty for a prompt of attachments only.
    public var text: String

    /// Creates a prompt.
    /// - Parameters:
    ///   - id: Item id.
    ///   - text: Text.
    public init(id: String, text: String) {
      self.id = id
      self.text = text
    }
  }

  /// Reading the newest prompts.
  public enum Phase: Hashable, Sendable {
    /// Being read.
    case loading
    /// Listed.
    case loaded
    /// They could not be read.
    case failed(String)
  }

  /// Older prompts.
  public enum Older: Hashable, Sendable {
    /// None remain.
    case none
    /// More can be read.
    case available
    /// Being read.
    case loading
    /// The last read failed; it can be tried again.
    case failed(String)
  }

  /// The newest batch.
  public var phase: Phase
  /// The prompts read so far, newest first.
  public var prompts: [Prompt]
  /// Older prompts.
  public var older: Older

  /// Creates a state.
  /// - Parameters:
  ///   - phase: The newest batch.
  ///   - prompts: Newest first.
  ///   - older: Older prompts.
  public init(phase: Phase, prompts: [Prompt] = [], older: Older = .none) {
    self.phase = phase
    self.prompts = prompts
    self.older = older
  }

  /// The prompts whose text contains every word of `query`, in any case; all for a blank one.
  public static func matching(_ prompts: [Prompt], query: String) -> [Prompt] {
    let words = query.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return prompts }
    return prompts.filter { prompt in
      words.allSatisfy { prompt.text.localizedCaseInsensitiveContains($0) }
    }
  }
}

/// The picker's actions.
public struct RewindPickerActions {
  /// Continues from just before the prompt with this id.
  public var choose: @MainActor (String) -> Void
  /// Reads the next older prompts.
  public var loadOlder: @MainActor () -> Void
  /// Closes the picker.
  public var dismiss: @MainActor () -> Void

  /// Creates actions.
  /// - Parameters:
  ///   - choose: Rewind to a prompt.
  ///   - loadOlder: Read older prompts.
  ///   - dismiss: Close.
  public init(
    choose: @escaping @MainActor (String) -> Void, loadOlder: @escaping @MainActor () -> Void,
    dismiss: @escaping @MainActor () -> Void
  ) {
    self.choose = choose
    self.loadOlder = loadOlder
    self.dismiss = dismiss
  }
}

/// The session's prompts, newest first and searchable. Choosing one continues the conversation
/// in a new chat from just before it, with the prompt ready to edit.
public struct RewindPickerSheet {
  fileprivate let state: RewindPickerState
  fileprivate let actions: RewindPickerActions
  /// Pairs the available prompts with selection, pagination and dismissal actions.
  public init(state: RewindPickerState, actions: RewindPickerActions) {
    self.state = state
    self.actions = actions
  }

  /// The sheet.
  /// Hosts a native searchable list on either platform.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    RewindPickerContent(self, in: context)
  }

  /// Keeps the search and selection while another page loads.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RewindPickerContent)?.apply(self, in: context)
  }

  fileprivate var olderTitle: String? {
    switch state.older {
    case .none: nil
    case .available: "Load older prompts"
    case .loading: "Loading older prompts\u{2026}"
    case .failed(let message): "\(message) \u{2014} try again"
    }
  }

  /// A prompt's row: its text, or "(attachment)" for one with only files.
  static func label(_ prompt: RewindPickerState.Prompt) -> String {
    let text = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? "(attachment)" : text
  }

  /// A prompt of files alone, with no text.
  static func isAttachmentOnly(_ prompt: RewindPickerState.Prompt) -> Bool {
    prompt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

}

struct RewindPickerNotice {
  let text: String
  let failure: Bool

  init?(phase: RewindPickerState.Phase) {
    switch phase {
    case .loading:
      text = "Loading prompts\u{2026}"
      failure = false
    case .failed(let message):
      text = message
      failure = true
    case .loaded: return nil
    }
  }

}

private final class RewindPickerContent: NativeSlot {
  private let list = NativeSlot(frame: .zero)
  #if os(macOS)
    private let query = NativeValue.local("")
    private let focus = NativeValue.local(true)
    private let changes = NativeObservation()
    private let search = NativeSlot(frame: .zero)
    private let cancel = NativeSlot(frame: .zero)
  #endif

  init(_ input: RewindPickerSheet, in context: NativeViewContext) {
    super.init(frame: .zero)
    identify("rewind-picker")
    describeContent("Rewind conversation")
    explain(
      "Choose a prompt. The conversation continues in a new chat from just before it, with the prompt ready to edit."
    )
    #if os(macOS)
      let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
      stack.append(search)
      stack.append(list, share: 1)
      let row = NativeStack(.horizontal)
      row.appendSpace()
      row.append(cancel)
      stack.append(row)
      content = stack
    #else
      content = list
    #endif
    apply(input, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ input: RewindPickerSheet, in context: NativeViewContext) {
    let state = input.state
    let actions = input.actions
    #if os(macOS)
      let field = SearchField(
        "Rewind to a prompt…", text: query, identifier: "rewind-search",
        isFocused: focus,
        submit: { [query] in
          guard state.phase == .loaded,
            let first = RewindPickerState.matching(state.prompts, query: query.value).first
          else { return }
          actions.choose(first.id)
        },
        escape: {
          actions.dismiss()
          return true
        })
      search.mount(field, in: context)
      let button = ContentAction("Cancel", in: context, action: actions.dismiss)
      button.keyEquivalent = "\u{1b}"
      cancel.content = button
      changes.cancel()
      if let notice = RewindPickerNotice(phase: state.phase) {
        list.content =
          notice.failure
          ? contentCaption(
            notice.text, symbol: "exclamationmark.triangle.fill", in: context,
            color: Theme.failure.resolve(in: context)) : LoadingCaptionView(title: notice.text)
      } else {
        changes.bind(
          { [query] in query.value },
          update: { [weak self] _ in
            guard let self else { return }
            self.list.mount(
              MacRewindList(
                prompts: state.prompts, query: self.query, older: state.older,
                olderTitle: input.olderTitle, actions: actions), in: context)
          })
      }
    #else
      list.mount(
        MobileRewindList(state: state, olderTitle: input.olderTitle, actions: actions), in: context)
    #endif
  }
}
