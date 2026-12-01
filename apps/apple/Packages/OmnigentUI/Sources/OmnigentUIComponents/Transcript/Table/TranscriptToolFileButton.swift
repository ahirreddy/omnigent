#if os(macOS) || os(iOS)
  import Observation
  import SwiftUI

  #if os(macOS)
    import AppKit
    typealias TranscriptToolFileButtonBase = NSButton
  #else
    import UIKit
    typealias TranscriptToolFileButtonBase = UIButton
  #endif

  /// The file operand opens independently of the disclosure. A change of workspace scope
  /// also updates a retained header whose transcript row itself hasn't changed.
  final class TranscriptToolFileButton: TranscriptToolFileButtonBase {
    private var toolTitle = ToolTitle(body: "")
    private weak var links: WorkspaceFileLinks?
    private var actionFont: PlatformFont?
    private var choice: ToolFileAction?
    private var watch = 0
    private var changed: ((ToolFileAction?) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isHidden = true
      #if os(macOS)
        isBordered = false
        cell?.lineBreakMode = .byTruncatingHead
        target = self
        action = #selector(openFile)
        setAccessibilityRole(.link)
      #else
        titleLabel?.numberOfLines = 1
        titleLabel?.lineBreakMode = .byTruncatingHead
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        addTarget(self, action: #selector(openFile), for: .primaryActionTriggered)
        accessibilityTraits = .link
      #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ title: ToolTitle, links: WorkspaceFileLinks?, font: PlatformFont,
      changed: @escaping (ToolFileAction?) -> Void
    ) {
      toolTitle = title
      self.links = links
      actionFont = font
      self.changed = changed
      refresh()
    }

    private func refresh() {
      watch += 1
      let current = watch
      if toolTitle.file != nil, let links {
        choice = withObservationTracking {
          toolTitle.fileAction(using: links)
        } onChange: { [weak self] in
          MainRunLoop.perform {
            MainActor.assumeIsolated {
              guard let self, self.watch == current else { return }
              self.refresh()
            }
          }
        }
      } else {
        choice = nil
      }
      isHidden = choice == nil
      if let choice, let actionFont {
        let label = String(localized: "Open file \(choice.path)")
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingHead
        #if os(macOS)
          let tint = NSColor.controlAccentColor
        #else
          let tint = tintColor ?? UIColor.link
        #endif
        let text = NSAttributedString(
          string: choice.path,
          attributes: [
            .font: actionFont, .foregroundColor: tint, .paragraphStyle: paragraph,
            .underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue,
          ])
        #if os(macOS)
          attributedTitle = text
          toolTip = choice.path
          setAccessibilityLabel(label)
        #else
          setAttributedTitle(text, for: .normal)
          accessibilityLabel = label
        #endif
      }
      changed?(choice)
    }

    @objc private func openFile() { choice?.open() }
  }
#endif
