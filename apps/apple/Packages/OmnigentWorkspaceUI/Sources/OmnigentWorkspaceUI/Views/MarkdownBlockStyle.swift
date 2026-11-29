import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Typesets editable Markdown while preserving its source offsets for undo, comments and copy.
enum MarkdownBlockStyle {
  static func apply(to storage: NSTextStorage, range: NSRange, font: PlatformFont) {
    let text = storage.mutableString
    unsafe text.enumerateSubstrings(in: range, options: .byLines) { line, lineRange, _, _ in
      guard let line, !line.isEmpty else { return }
      let hashes = line.prefix { $0 == "#" }.count
      let heading = (1...6).contains(hashes) && line.dropFirst(hashes).first == " " ? hashes : 0
      let pointSize =
        font.pointSize * (heading == 0 ? 1 : max(1, 1.75 - CGFloat(heading - 1) * 0.15))
      let base = PlatformFont.systemFont(ofSize: pointSize, weight: heading == 0 ? .regular : .bold)
      storage.addAttribute(.font, value: base, range: lineRange)
      guard
        let parsed = try? AttributedString(
          markdown: line, options: .init(appliesSourcePositionAttributes: true))
      else { return }
      for run in parsed.runs {
        guard let position = run.markdownSourcePosition,
          let start = NSRange(position, in: line)?.location
        else { continue }
        let content = String(parsed[run.range].characters)
        let local = NSRange(location: start, length: content.utf16.count)
        guard let slice = Range(local, in: line), line[slice] == content else { continue }
        let location = NSRange(location: lineRange.location + local.location, length: local.length)
        let intent = run.inlinePresentationIntent ?? []
        var face =
          intent.contains(.stronglyEmphasized)
          ? PlatformFont.boldSystemFont(ofSize: pointSize) : base
        if intent.contains(.code) {
          face = .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        }
        if intent.contains(.emphasized) {
          #if os(macOS)
            face = NSFontManager.shared.convert(face, toHaveTrait: .italicFontMask)
          #else
            if let italic = face.fontDescriptor.withSymbolicTraits([
              face.fontDescriptor.symbolicTraits, .traitItalic,
            ]) {
              face = UIFont(descriptor: italic, size: pointSize)
            }
          #endif
        }
        storage.addAttribute(.font, value: face, range: location)
        if intent.contains(.strikethrough) {
          storage.addAttribute(
            .strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: location)
        }
        if run.link != nil {
          storage.addAttribute(
            .underlineStyle, value: NSUnderlineStyle.single.rawValue, range: location)
        }
      }
    }
  }
}
