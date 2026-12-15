#if os(iOS)
  import UIKit

  /// A text row's menus and what VoiceOver offers: the message's context menu off its text,
  /// the edit menu's actions for a selection, and the row's actions on each element.
  extension TranscriptCollectionTextView: UIContextMenuInteractionDelegate {
    func updateAccessibilityOrder() {
      let prompt = message?.role == .user
      let strip = fileCards as UIView? ?? mentionChips
      guard
        strip != nil || actionFooter != nil || messageStatus != nil || promptButton != nil
          || figures != nil || avatarView != nil
      else { return }
      let elements: [UIView?] = [
        prompt ? strip : nil, runView, prose, promptButton, avatarView, figures,
        prompt ? nil : strip, messageStatus,
        workedLabel, actionFooter,
      ]
      accessibilityElements = elements.compactMap { $0 }.filter { !$0.isHidden }
    }

    // MARK: Menus

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      if let fileCards,
        let menu = fileCards.menu(at: convert(location, to: fileCards))
      {
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
      }
      if let runView, let copy = style.environment.values?.copyFileCitation {
        let point = runView.textPoint(convert(location, to: runView))
        if let path = runView.raster.fileAreas.first(where: { $0.rect.contains(point) })?.path {
          return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [FileCitationMenu.action { copy(path) }])
          }
        }
      }
      // A long press on the text selects it; the edit menu has the message's actions too.
      guard message != nil, !isOnText(location) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        guard let self else { return nil }
        return UIMenu(children: self.messageMenu())
      }
    }

    /// Whether `point` is on the run's text.
    func isOnText(_ point: CGPoint) -> Bool {
      if let prose { return prose.textView.frame.contains(convert(point, to: prose)) }
      guard let runView, let frames else { return false }
      return CGRect(origin: runView.frame.origin, size: frames.run.size).contains(point)
    }

  }
#endif
