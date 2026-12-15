import Observation
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// Only the editor observes draft text. Streaming changes don't replace its input.
@Observable
final class ComposerTextSource {
  @ObservationIgnored private var composer: ComposerStore?

  /// The draft.
  var text: String {
    get { composer?.text ?? "" }
    set {
      if composer?.text != newValue { composer?.text = newValue }
    }
  }

  /// The draft for the screen, without reading the text here.
  /// - Parameters:
  ///   - composer: The conversation's composer.
  ///   - source: This object’s binding, whose `text` projection compares equal.
  /// - Returns: The draft.
  func draft(_ composer: ComposerStore, _ source: NativeValue<ComposerTextSource>) -> ComposerDraft
  {
    self.composer = composer
    return ComposerDraft { source.text }
  }
}
