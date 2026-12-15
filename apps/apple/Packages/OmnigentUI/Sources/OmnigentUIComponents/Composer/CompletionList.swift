import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The completions over the composer: every match, scrolling past a few rows, with "Commands"
/// and "Skills" headers. Up and Down move the highlighted row; Return and Tab apply it. While an
/// `@` mention browses the workspace, a folder row opens the folder and its Attach button (or
/// Tab) attaches it whole.
struct CompletionList {
  let items: [ComposerCompletions.Item]
  /// Why the list may be incomplete.
  var note: String?
  /// The row Return and Tab apply.
  var highlighted: Int?
  /// The folder an `@` mention browses (`""` for the workspace root), for the header.
  var mentionFolder: String?
  /// Attaches a folder row whole; `nil` hides the button.
  var attachFolder: ((ComposerCompletions.Item) -> Void)?
  let pick: (ComposerCompletions.Item) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let list = CompletionPanel(frame: .zero)
    list.refresh(self, in: context)
    return list
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? CompletionPanel)?.refresh(self, in: context)
  }

  fileprivate var hint: String {
    if mentionFolder != nil && items.contains(where: \.isFolder) {
      return "\u{2191}\u{2193} to choose, Return to open a folder, Tab to attach, Esc to dismiss"
    }
    return "\u{2191}\u{2193} to choose, Tab or Return to complete, Esc to dismiss"
  }

}

private final class CompletionPanel: NativeSlot {
  private var table: BoundControl<NativeCompletionList>?
  private let folder = NativeSlot(frame: .zero)
  private let note = NativeSlot(frame: .zero)
  private let hint = NativeSlot(frame: .zero)
  private let rows = NativeSlot(frame: .zero)
  private let stack = NativeStack(
    spacing: Theme.Spacing.extraSmall,
    insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.extraSmall))

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [folder, rows, note, hint] { stack.append(view) }
    content = stack
    identify("composer-completions")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func refresh(_ model: CompletionList, in context: NativeViewContext) {
    #if os(macOS)
      let titleSize: CGFloat = 12
      let detailSize: CGFloat = 10
    #else
      let titleSize = context.font(.callout).pointSize
      let detailSize = context.font(.caption1).pointSize
    #endif
    let source = ComposerCompletionRows(
      items: model.items, highlighted: model.highlighted,
      titleSize: titleSize, detailSize: detailSize, attachFolder: model.attachFolder,
      pick: model.pick)
    let configuration = NativeCompletionList(source: source)
    if let table {
      table.apply(configuration, in: context)
    } else {
      stack.backdrop = ThemeBackdrop(.glass(), in: context, radius: Theme.Radius.large)
      table = configuration.makeView(in: context)
    }
    let height = source.height(upTo: 320)
    if let table, (rows.content as? SizedContent)?.height != height {
      rows.content = SizedContent(table, height: height)
    }
    rows.isHidden = model.items.isEmpty
    if let path = model.mentionFolder, !model.items.isEmpty {
      let label = contentLabel(
        path.isEmpty ? "Workspace" : "/\(path)",
        font: context.font(.caption1, weight: .medium), color: .secondaryText, lines: 1)
      label.lineBreakMode = .byTruncatingHead
      folder.content = label.named("composer-completion-folder")
    } else {
      folder.content = nil
    }
    note.content = model.note.map {
      contentCaption($0, symbol: "exclamationmark.triangle", in: context).named(
        "composer-completion-note")
    }
    hint.content =
      model.items.isEmpty || context.composerLayoutStyle == .touch
      ? nil : context.formDetail(model.hint)
    for region in [folder, note, hint] { region.isHidden = region.content == nil }
    stack.invalidateMeasurement()
  }
}
