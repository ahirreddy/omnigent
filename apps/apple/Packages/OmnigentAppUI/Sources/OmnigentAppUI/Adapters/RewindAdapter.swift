import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The `/rewind` picker's view state and actions over the composer's ``RewindPicker``.
enum RewindAdapter {
  static func state(_ picker: RewindPicker) -> RewindPickerState {
    let phase: RewindPickerState.Phase =
      switch picker.phase {
      case .loading: .loading
      case .loaded: .loaded
      case .failed(let message): .failed(message)
      }
    let older: RewindPickerState.Older =
      switch picker.older {
      case .loading: .loading
      case .failed(let message): .failed(message)
      case .idle: picker.olderCursor == nil ? .none : .available
      }
    return RewindPickerState(
      phase: phase,
      prompts: picker.prompts.map { RewindPickerState.Prompt(id: $0.itemId, text: $0.text) },
      older: older)
  }

  /// Choosing a prompt rewinds, then opens the new session; a warning about attachments that
  /// did not come back is reported once it opens.
  static func actions(
    _ picker: RewindPicker, composer: ComposerStore, open: @escaping @MainActor (String) -> Void,
    report: @escaping @MainActor (String) -> Void
  ) -> RewindPickerActions {
    RewindPickerActions(
      choose: { id in
        guard let prompt = picker.prompts.first(where: { $0.itemId == id }) else { return }
        Task {
          guard let outcome = await composer.rewind(to: prompt) else { return }
          open(outcome.sessionID)
          if let warning = outcome.warning { report(warning) }
        }
      },
      loadOlder: { Task { await picker.loadOlder() } },
      dismiss: { composer.dismissRewindPicker() })
  }
}

/// Shows the composer's `/rewind` picker, which reads its prompts as it opens.
final class SessionRewindPresenter {
  private let changes = NativeObservation()
  private let presentation = PageAdapterSheet()
  private weak var current: RewindPicker?
  private var loading: Task<Void, Never>?

  deinit { loading?.cancel() }

  func update(
    composer: ComposerStore, open: @escaping @MainActor (String) -> Void,
    report: @escaping @MainActor (String) -> Void, in context: NativeViewContext
  ) {
    changes.observe { [weak self] in
      guard let self else { return }
      guard let picker = composer.rewindPicker else { return close() }
      let sheet = RewindPickerSheet(
        state: RewindAdapter.state(picker),
        actions: RewindAdapter.actions(picker, composer: composer, open: open, report: report))
      presentation.show(
        sheet, id: ObjectIdentifier(picker),
        layout: ("Rewind", CGSize(width: 560, height: 540)), in: context
      ) {
        if composer.rewindPicker === picker { composer.dismissRewindPicker() }
      }
      if current !== picker {
        current = picker
        loading?.cancel()
        loading = Task { await picker.load() }
      }
    }
  }

  func stop() {
    changes.cancel()
    close()
  }

  private func close() {
    current = nil
    loading?.cancel()
    loading = nil
    presentation.dismiss()
  }
}

extension RewindPickerSheet: PageContent {}
