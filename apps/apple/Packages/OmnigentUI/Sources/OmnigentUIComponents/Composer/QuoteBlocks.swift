import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct QuoteBlocks {
  let quotes: [ComposerQuote]
  let actions: ComposerQuoteActions
  var isEnabled = true

  func makeView(in context: NativeViewContext) -> NativeView {
    let list = QuotedDraft(frame: .zero)
    list.refresh(self, in: context)
    return list
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? QuotedDraft)?.refresh(self, in: context)
  }
}

private final class QuotedDraft: NativeSlot {
  private var fields: [Int: ContentField] = [:]
  private var quotes: [String] = []
  private var canRemove = false
  private var canEdit = false
  private var enabled = false
  private var actions = ComposerQuoteActions()

  func refresh(_ next: QuoteBlocks, in context: NativeViewContext) {
    let text = next.quotes.map(\.text)
    let previous = enabled
    enabled = next.isEnabled && context.isEnabled
    actions = next.actions
    if text != quotes || previous != enabled || canRemove != (actions.remove != nil)
      || canEdit != (actions.editLead != nil)
      || (fields[0] == nil && actions.editLead != nil && next.quotes.first?.before.isEmpty == false)
    {
      quotes = text
      canRemove = actions.remove != nil
      canEdit = actions.editLead != nil
      rebuild(next, in: context.setting(\.isEnabled, enabled))
    }
    for (index, field) in fields {
      field.update(value: next.quotes[index].before) { [weak self] text in
        self?.actions.editLead?(index, text)
      }
    }
  }

  private func rebuild(_ model: QuoteBlocks, in context: NativeViewContext) {
    fields.removeAll()
    let column = NativeStack(spacing: Theme.Spacing.extraSmall)
    for (index, quote) in model.quotes.enumerated() {
      if canEdit && (!quote.before.isEmpty || index > 0) {
        let field = ContentField(
          "Text before quote \(index + 1)", value: quote.before, lines: 1...6, in: context
        ) { [weak self] text in
          self?.actions.editLead?(index, text)
        }
        fields[index] = field
        column.append(field.named("composer-quote-lead-\(index)"))
      }
      let line = NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
        alignment: .fill)
      line.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: Theme.Radius.small)
      line.append(
        ThemeBackdrop(.card(tint: .accent.opacity(0.6)), in: context, radius: 1), fixed: 2)
      let preview = contentLabel(
        quote.text, font: context.font(.callout), color: .secondaryText, lines: 2)
      preview.explain(quote.text)
      line.append(preview, share: 1)
      if canRemove {
        line.append(
          ContentAction(
            "Remove quote", symbol: "xmark", iconOnly: true, in: context,
            action: { [weak self] in
              self?.actions.remove?(index)
            }
          ).named("composer-quote-remove-\(index)"))
      }
      line.describeContent("Quote: \(quote.text)")
      column.append(line.named("composer-quote-\(index)"))
    }
    content = column
  }
}
