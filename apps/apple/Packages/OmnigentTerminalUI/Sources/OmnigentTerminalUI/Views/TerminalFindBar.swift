#if os(macOS)
  import AppKit
  import SwiftUI

  /// Find in the terminal's screen and scrollback, backed by Ghostty's search.
  struct TerminalFindBar: NSViewRepresentable {
    let controller: TerminalSurfaceController

    func makeNSView(context: Context) -> Bar {
      Bar(frame: .zero)
    }

    func updateNSView(_ bar: Bar, context: Context) {
      bar.apply(controller, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Bar, context: Context) -> CGSize? {
      CGSize(width: min(420, max(0, proposal.width ?? 420)), height: nsView.fittingSize.height)
    }

    final class Bar: NSVisualEffectView, NSTextFieldDelegate {
      private let field = NSTextField()
      private let count = NSTextField(labelWithString: "")
      private let controls = NSStackView()
      private weak var controller: TerminalSurfaceController?

      override init(frame: NSRect) {
        super.init(frame: frame)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        field.isBordered = false
        field.drawsBackground = false
        field.usesSingleLineMode = true
        field.placeholderString = String(localized: "Find")
        field.setAccessibilityLabel(String(localized: "Find in terminal"))
        field.delegate = self
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let caption = NSFont.preferredFont(forTextStyle: .caption1)
        count.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.lineBreakMode = .byTruncatingTail

        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 8
        controls.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        for view in [icon, field, count] as [NSView] { controls.addArrangedSubview(view) }
        addButton("Previous match", symbol: "chevron.up", action: #selector(previous))
        addButton("Next match", symbol: "chevron.down", action: #selector(next))
        addButton("Close find", symbol: "xmark", action: #selector(closeFind))
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        NSLayoutConstraint.activate([
          controls.leadingAnchor.constraint(equalTo: leadingAnchor),
          controls.trailingAnchor.constraint(equalTo: trailingAnchor),
          controls.topAnchor.constraint(equalTo: topAnchor),
          controls.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      private func addButton(_ label: LocalizedStringResource, symbol: String, action: Selector) {
        let title = String(localized: label)
        let button = NSButton()
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.bezelStyle = .inline
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.target = self
        button.action = action
        controls.addArrangedSubview(button)
      }

      func apply(_ controller: TerminalSurfaceController, environment: EnvironmentValues) {
        let direction: NSUserInterfaceLayoutDirection =
          environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        if controls.userInterfaceLayoutDirection != direction {
          controls.userInterfaceLayoutDirection = direction
        }
        self.controller = controller
        let search = controller.search
        let needle = search?.needle ?? ""
        if field.stringValue != needle,
          (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
        {
          field.stringValue = needle
        }
        let label = search?.matchText
        if count.stringValue != (label ?? "") { count.stringValue = label ?? "" }
        if count.isHidden != (label == nil) { count.isHidden = label == nil }
        let enabled = environment.isEnabled
        for case let control as NSControl in controls.arrangedSubviews
        where control.isEnabled != enabled {
          control.isEnabled = enabled
        }
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = unsafe window else { return }
        RunLoop.main.perform { [weak self, weak window] in
          MainActor.assumeIsolated {
            guard let self, let window, unsafe self.window === window,
              self.controller?.search != nil, !self.isHiddenOrHasHiddenAncestor,
              self.field.isEnabled
            else { return }
            window.makeFirstResponder(self.field)
          }
        }
      }

      func controlTextDidChange(_ notification: Notification) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        controller?.updateSearch(field.stringValue)
      }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector)
        -> Bool
      {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
          next()
        case #selector(NSResponder.cancelOperation(_:)):
          closeFind()
        default:
          return false
        }
        return true
      }

      @objc private func previous() { controller?.searchNext(backwards: true) }
      @objc private func next() { controller?.searchNext() }
      override func cancelOperation(_ sender: Any?) { closeFind() }

      @objc private func closeFind() {
        guard let controller else { return }
        if let window = unsafe window, unsafe controller.view.window === window {
          window.makeFirstResponder(controller.view)
        }
        controller.endSearch()
      }
    }
  }
#endif

extension TerminalSearch {
  var matchText: String? {
    guard let total else { return nil }
    guard total > 0 else { return "No matches" }
    if let selected { return "\(min(selected, total - 1) + 1) of \(total)" }
    return "\(total) matches"
  }
}
