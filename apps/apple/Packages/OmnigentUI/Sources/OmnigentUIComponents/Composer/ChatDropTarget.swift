import Foundation
import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Routes a drop to the composer belonging to this chat or split pane.
final class ChatDropTarget: NativeSlot {
  private var add: (@MainActor ([ComposerAttachmentInput]) -> Void)?
  private var failure: (@MainActor (String) -> Void)?
  private var highlight: NativeView?
  private var context = NativeViewContext()
  var targetChanged: (@MainActor (Bool) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      addInteraction(UIDropInteraction(delegate: self))
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func configure(
    isEnabled: Bool, in context: NativeViewContext,
    add: (@MainActor ([ComposerAttachmentInput]) -> Void)?,
    failure: (@MainActor (String) -> Void)? = nil
  ) {
    self.context = context
    let enabled = isEnabled && add != nil
    if enabled != (self.add != nil) {
      #if os(macOS)
        if enabled { registerForDraggedTypes([.fileURL]) } else { unregisterDraggedTypes() }
      #endif
      if !enabled { mark(false) }
    }
    self.add = enabled ? add : nil
    self.failure = failure
  }

  private var targeted = false

  private func mark(_ value: Bool) {
    guard value != targeted else { return }
    targeted = value
    if let targetChanged {
      targetChanged(value)
      return
    }
    if value {
      let overlay = ChatDropHighlight().makeView(in: context)
      highlight = overlay
      addSubview(overlay)
      requestLayout()
    } else {
      highlight?.removeFromSuperview()
      highlight = nil
    }
  }

  override func arrange(in rect: CGRect) {
    content?.place(in: rect)
    let inset = min(Theme.Spacing.medium, min(rect.width, rect.height) / 2)
    highlight?.place(in: rect.insetBy(dx: inset, dy: inset))
  }

  #if os(macOS)
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
      let accepts = add != nil && sender.draggingPasteboard.types?.contains(.fileURL) == true
      mark(accepts)
      return accepts ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { mark(false) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      mark(false)
      guard let add else { return false }
      let items = sender.draggingPasteboard.pasteboardItems ?? []
      let files: [ComposerAttachmentInput] = items.compactMap { item in
        guard let string = item.string(forType: .fileURL), let url = URL(string: string),
          url.isFileURL
        else { return nil }
        return .file(url: url)
      }
      guard !files.isEmpty else { return false }
      add(files)
      return true
    }
  #endif
}

#if os(iOS)
  extension ChatDropTarget: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      add != nil
        && session.hasItemsConforming(toTypeIdentifiers: [
          UTType.fileURL.identifier, UTType.image.identifier,
        ])
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      mark(add != nil)
      return UIDropProposal(operation: add != nil ? .copy : .cancel)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { mark(false) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession)
    { mark(false) }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      mark(false)
      guard let add else { return }
      let providers = session.items.map(\.itemProvider)
      Task { [failure] in
        let result = await AttachmentLoading.providers(providers)
        if !result.inputs.isEmpty { add(result.inputs) }
        if !result.failures.isEmpty { failure?(result.failures.joined(separator: "\n")) }
      }
    }
  }
#endif

struct ChatDropHighlight {
  func makeView(in context: NativeViewContext) -> NativeView {
    let box = NativeStack(.vertical, alignment: .center)
    box.backdrop = ThemeBackdrop(
      .card(tint: .accent.opacity(0.06), stroke: .accent), in: context, radius: Theme.Radius.large)
    box.appendSpace()
    box.append(
      contentCaption(
        "Drop files here", symbol: "arrow.down.doc", in: context, color: context.controlAccent))
    box.appendSpace()
    #if os(iOS)
      box.isUserInteractionEnabled = false
    #endif
    return box.named("chat-drop-target")
  }
}
