import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  var markdownOutputRendering: OutputRendering {
    get { self[MarkdownOutputRenderingOption.self] }
    set { self[MarkdownOutputRenderingOption.self] = newValue }
  }

  private enum MarkdownOutputRenderingOption: NativeContextKey {
    static let defaultValue = OutputRendering.rich
  }
}

struct CLIOutputText {
  let text: String
  let isStreaming: Bool
  var linkedText: LinkedChatText?

  func makeView(in context: NativeViewContext) -> NativeView {
    switch context.transcriptAppearance.outputRendering {
    case .plain:
      return CLISourceText(
        text: text, isStreaming: isStreaming, referenceSpans: linkedText?.spans ?? []
      ).makeView(in: context)
    case .styled:
      return CLIStyledMarkdown(text: linkedText?.markdown ?? text, isStreaming: isStreaming)
        .makeView(in: context)
    case .rich:
      let body = MarkdownView(text, isStreaming: isStreaming, linkedText: linkedText).makeView(
        in: context)
      guard isStreaming else { return body }
      return NativeStack(.vertical, views: [body, Self.cursor(in: context)])
    }
  }

  static func cursor(in context: NativeViewContext) -> NativeView {
    contentLabel(
      CLICursor.glyph, font: context.cliFont(),
      color: context.cliPalette.body.color.applyingOpacity(0.75))
  }
}

struct CLIUserBand: Equatable {
  let row: Row
  let decoration: MessageDecoration

  func makeView(in context: NativeViewContext) -> NativeView {
    let awaiting = row.awaitingAgentSince != nil
    let host = MessageActionsHost(
      row: row, pinned: awaiting, showsOnTouch: decoration.showsActions || awaiting, in: context
    ) { values, focus in
      let band = NativeStack(
        .vertical, insets: .init(horizontal: 0, vertical: CLIMetrics.bandPadding))
      band.backdrop = ThemeBackdrop(
        .card(tint: .system(values.cliPalette.band.color)), in: values, radius: 0)
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
      if let origin = row.originSessionId {
        stack.append(originContent(origin, in: values))
      } else if !row.text.isEmpty {
        stack.append(prompt(in: values))
      }
      appendMessageDetails(row, to: stack, in: values)
      if let outcome = row.startupDelivery {
        stack.append(StartupDeliveryLabel(outcome: outcome, rowID: row.id).makeView(in: values))
      }
      band.append(
        CLIMarkedContent(
          stack, marker: values.cliMarker("›", color: values.cliPalette.prompt), in: values))
      let actions = MessageActionRow(
        row: row, actions: values.conversationActions, timestamp: decoration.timestamp, focus: focus
      ).makeView(in: values)
      if awaiting {
        band.fade(0.7)
        return NativeStack(.vertical, spacing: Theme.Spacing.extraSmall, views: [band, actions])
      }
      #if os(macOS)
        return CLIActionOverlay(band, buttons: actions)
      #else
        return values.messageActionsRevealed
          ? NativeStack(.vertical, views: [band, actions]) : band
      #endif
    }
    host.describeContent(speaker)
    return host.named("message-\(row.id)")
  }

  private func originContent(_ session: String, in context: NativeViewContext) -> NativeView {
    let expanded = RowDisclosure(context).binding(SessionOrigin.disclosureKey(row.id))
    return ObservedContent(
      reading: { expanded.value },
      render: { shown in
        guard shown else {
          return CollapsedSessionMessage(
            sessionID: session, preview: SessionOrigin.preview(row.text)
          ) {
            expanded.value = true
          }.makeView(in: context)
        }
        let header = SessionOriginHeader(sessionID: session) { expanded.value = false }.makeView(
          in: context)
        if row.text.isEmpty { return header }
        return NativeStack(
          .vertical, spacing: Theme.Spacing.small, views: [header, prompt(in: context)])
      })
  }

  private func prompt(in context: NativeViewContext) -> NativeView {
    CLIUserText(
      text: UserPrompt.source(row), references: decoration.promptReferences,
      tintsCommand: row.originSessionId == nil && row.attachments.isEmpty
        && QuestionReplyMarkdown.text(row.questionReplies) == nil
    ).makeView(in: context)
  }

  private var speaker: String {
    if row.originSessionId != nil { return "Another session said" }
    return decoration.showsAvatar ? "\(row.author ?? "Someone") said" : "You said"
  }
}

struct CLIAssistantBlock: Equatable {
  let row: Row
  let decoration: MessageDecoration

  func makeView(in context: NativeViewContext) -> NativeView {
    MessageActionsHost(row: row, pinned: false, showsOnTouch: decoration.showsActions, in: context)
    { values, focus in
      let stack = NativeStack(.vertical, spacing: CLIFontSize(values).line)
      if row.text.isEmpty, row.isStreaming {
        let cursor = CLIOutputText.cursor(in: values)
        cursor.describeContent("Preparing a reply")
        stack.append(cursor)
      } else {
        stack.append(
          CLIOutputText(
            text: row.text, isStreaming: row.isStreaming, linkedText: decoration.linkedText
          )
          .makeView(in: values).named("message-text-\(row.id)"))
      }
      appendMessageDetails(row, to: stack, in: values)
      let body = CLIMarkedContent(
        stack, marker: values.cliMarker("•", color: values.cliPalette.bullet), in: values)
      guard !row.isStreaming else { return body }
      let actions = MessageActionRow(
        row: row, actions: values.conversationActions, timestamp: decoration.timestamp, focus: focus
      ).makeView(in: values)
      #if os(macOS)
        return CLIActionOverlay(body, buttons: actions)
      #else
        if values.messageActionsRevealed { stack.append(actions) }
        return body
      #endif
    }.named("message-\(row.id)")
  }
}

private func appendMessageDetails(_ row: Row, to stack: NativeStack, in context: NativeViewContext)
{
  if !row.attachments.isEmpty {
    stack.append(AttachmentStrip(attachments: row.attachments).makeView(in: context))
  }
  if let activity = row.activity {
    stack.append(UnsupportedContentView(activity: activity, rowID: row.id).makeView(in: context))
  }
  if row.interrupted { stack.append(CLIInterruptedLine(rowID: row.id).makeView(in: context)) }
}

struct CLIInterruptedLine {
  let rowID: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let label = contentLabel(
      "⎿ Interrupted", font: context.cliFont(), color: context.cliPalette.dim.color)
    label.describeContent("Interrupted")
    return label.named("message-interrupted-\(rowID)")
  }
}
