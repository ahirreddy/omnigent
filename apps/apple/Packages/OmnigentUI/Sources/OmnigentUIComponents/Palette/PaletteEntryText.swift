import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension PaletteEntry {
  var accessibilityLabel: String {
    var label = [title]
    if let breadcrumb {
      if let project = breadcrumb.project { label.append(String(localized: "Project: \(project)")) }
      label.append(String(localized: "Nested under: \(breadcrumb.parent)"))
    }
    label += [detail, shortcut].filter { !$0.isEmpty }
    return label.joined(separator: ", ")
  }

  static func styled(_ text: AttributedString, size: CGFloat, weight: PlatformFont.Weight)
    -> NSAttributedString
  {
    let result = NSMutableAttributedString()
    for run in text.runs {
      let bold = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
      result.append(
        NSAttributedString(
          string: String(text[run.range].characters),
          attributes: [.font: PlatformFont.systemFont(ofSize: size, weight: bold ? .bold : weight)])
      )
    }
    return result
  }
}

extension PaletteBreadcrumb {
  func attributedCaption(font: PlatformFont) -> NSAttributedString {
    let result = NSMutableAttributedString()
    func symbol(_ name: String) {
      let attachment = NSTextAttachment()
      #if os(macOS)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
          return
        }
        attachment.image = image.withSymbolConfiguration(
          .init(pointSize: font.pointSize, weight: .regular))
      #else
        guard
          let image = UIImage(
            systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font))
        else { return }
        attachment.image = image.imageFlippedForRightToLeftLayoutDirection()
      #endif
      result.append(NSAttributedString(attachment: attachment))
    }
    func append(_ text: String) {
      result.append(NSAttributedString(string: text, attributes: [.font: font]))
    }
    if let project {
      symbol("folder")
      append(" \(project) ")
      symbol("chevron.forward")
      append(" ")
    }
    symbol("arrow.turn.down.forward")
    append(" \(parent)")
    return result
  }
}
