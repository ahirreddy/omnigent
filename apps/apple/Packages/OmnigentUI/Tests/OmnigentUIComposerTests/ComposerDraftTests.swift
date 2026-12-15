import Foundation
import Observation
import OmnigentPlatform
import Synchronization
import Testing

@testable import OmnigentUIComponents

@Suite("Composer draft handed through the conversation screen")
struct ComposerDraftTests {
  @Observable
  final class Model {
    var text = ""
  }

  final class Changes: Sendable {
    let count = Mutex(0)
  }

  @Test("Making the draft reads nothing; the composer's binding reads and writes the text")
  func readsOnlyInTheComposer() {
    let model = Model()
    let changes = Changes()
    let draft = withObservationTracking {
      ComposerDraft(get: { model.text }, set: { model.text = $0 })
    } onChange: {
      changes.count.withLock { $0 += 1 }
    }
    model.text = "typed"
    #expect(
      changes.count.withLock { $0 } == 0, "a screen holding the draft does not track the text")
    let binding = draft.binding
    #expect(binding.wrappedValue == "typed")
    binding.wrappedValue = "edited"
    #expect(model.text == "edited")
  }

  @Test("A draft made from a binding factory reads nothing until the composer makes it")
  @MainActor func bindingFactory() {
    let model = Model()
    var made = 0
    let draft = ComposerDraft {
      made += 1
      return NativeValue(get: { model.text }, set: { model.text = $0 })
    }
    #expect(made == 0)
    draft.binding.wrappedValue = "typed"
    #expect(model.text == "typed")
    #expect(draft.get() == "typed")
    draft.set("edited")
    #expect(model.text == "edited")
  }

  @Test("Only text besides whitespace counts as something to send")
  func hasText() {
    #expect(!ComposerDraftText.hasText(""))
    #expect(!ComposerDraftText.hasText(" \n\t"))
    #expect(ComposerDraftText.hasText(" a "))
  }

  @Test("Editor snapshots keep the draft's exact bytes in native UTF-8 storage")
  func editorText() {
    let pasted = String(repeating: "Cafe\u{301} ☕️\r\n👩‍💻\t確認\n", count: 512)
    let storage = NSMutableAttributedString(string: pasted)
    let snapshot = ComposerDraft.editorText(storage.string)
    storage.mutableString.append("more")
    #expect(snapshot.isContiguousUTF8)
    #expect(snapshot.utf8.elementsEqual(pasted.utf8))
  }
}
