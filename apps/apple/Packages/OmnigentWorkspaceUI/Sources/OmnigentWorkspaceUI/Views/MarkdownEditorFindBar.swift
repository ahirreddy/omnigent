import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Recompute active matches when the text changes. Editing in a block keeps the caret there.
final class MarkdownEditorFindBar {
  let view = WorkspaceFindBar("Find in file", prefix: "workspace.markdown.find")
  private let observation = NativeObservation()
  private var index = 0
  private var controller: CodeEditorController?
  private var document: MarkdownEditingDocument?
  private(set) var results = MarkdownFindResults()
  var update: ((MarkdownFindResults, Bool) -> Void)?
  var close: (() -> Void)?

  init() {
    view.step = { [weak self] in self?.step($0) }
    view.close = { [weak self] in self?.close?() }
    view.field.changed = { [weak self] _ in
      self?.index = 0
      self?.refresh(reveal: true)
    }
    #if os(macOS)
      view.shortcuts()
    #endif
  }

  func open(
    _ document: MarkdownEditingDocument, controller: CodeEditorController,
    context: NativeViewContext
  ) {
    self.controller = controller
    self.document = document
    view.use(context)
    view.field.focus()
    refresh(reveal: true)
  }

  func dismiss() {
    observation.cancel()
    for block in document?.blocks ?? [] { block.findProjection = nil }
    document = nil
    results = MarkdownFindResults()
    index = 0
    view.field.value = ""
    view.removeFromSuperview()
  }

  private func refresh(reveal: Bool) {
    guard let document else { return }
    var initial = true
    let query = view.field.value
    observation.bind {
      document.blocks.map(\.source)
    } update: { [weak self] _ in
      guard let self else { return }
      results = document.matches(query)
      let count = results.ordered.count
      index = count > 0 ? index % count : 0
      publish(reveal: initial ? reveal : controller?.hasKeyboardFocus != true)
      initial = false
    }
  }

  func step(_ forward: Bool) {
    let count = results.ordered.count
    guard count > 0 else { return }
    index = (index + (forward ? 1 : count - 1)) % count
    publish(reveal: true)
  }

  private func publish(reveal: Bool) {
    let count = results.ordered.count
    results.active = count > 0 ? results.ordered[index] : nil
    let status = count > 0 ? "\(index + 1) of \(count)" : "No results"
    view.show(results.query.isEmpty ? nil : status, hasMatches: count > 0, context: view.context)
    update?(results, reveal)
  }
}
