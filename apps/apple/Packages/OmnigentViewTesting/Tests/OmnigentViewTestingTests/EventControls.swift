#if os(macOS)
  import AppKit

  final class EventButton: NSButton {
    var performAction: (EventButton) -> Void = { _ in }

    init(_ label: String, bordered: Bool = true, perform: @escaping () -> Void = {}) {
      super.init(frame: .zero)
      title = label
      bezelStyle = .rounded
      isBordered = bordered
      target = self
      action = #selector(pressed)
      performAction = { _ in perform() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func pressed() { performAction(self) }
  }

  final class EventField: NSTextField, NSTextFieldDelegate {
    private let changed: (String) -> Void

    init(_ title: String, changed: @escaping (String) -> Void = { _ in }) {
      self.changed = changed
      super.init(frame: .zero)
      placeholderString = title
      delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func controlTextDidChange(_ notification: Notification) { changed(stringValue) }
  }

  private final class EventMenuItem: NSMenuItem {
    private let choose: () -> Void

    init(_ label: String, choose: @escaping () -> Void) {
      self.choose = choose
      super.init(title: label, action: #selector(picked), keyEquivalent: "")
      target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @objc private func picked() { choose() }
  }

  @MainActor
  func eventMenu(_ label: String, choose: @escaping () -> Void) -> NSMenu {
    let menu = NSMenu()
    menu.addItem(EventMenuItem(label, choose: choose))
    return menu
  }

  @MainActor
  func menuButton(
    _ label: String, item: String = "Item", choose: @escaping () -> Void = {}
  ) -> EventButton {
    let button = EventButton(label, bordered: false)
    let menu = eventMenu(item, choose: choose)
    button.performAction = { sender in menu.popUp(positioning: nil, at: .zero, in: sender) }
    return button
  }

  final class EventColumn: NSView {
    override var isFlipped: Bool { true }

    init(_ views: [NSView], width: CGFloat = 200) {
      super.init(frame: CGRect(x: 0, y: 0, width: width, height: CGFloat(views.count) * 40))
      for view in views { append(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func append(_ view: NSView) {
      let itemWidth =
        view is NSButton
        ? min(bounds.width - 16, max(40, view.intrinsicContentSize.width)) : bounds.width - 16
      view.frame = CGRect(
        x: (bounds.width - itemWidth) / 2, y: CGFloat(subviews.count) * 40 + 6, width: itemWidth,
        height: 28)
      view.autoresizingMask = view is NSButton ? [.minXMargin, .maxXMargin] : [.width]
      addSubview(view)
    }
  }

  @MainActor
  func confirmationButton(_ title: String, action: @escaping () -> Void) -> EventButton {
    let button = EventButton(title)
    button.performAction = { sender in
      guard let parent = unsafe sender.window else { return }
      let alert = NSAlert()
      alert.messageText = "Sure?"
      alert.addButton(withTitle: "Do it")
      alert.addButton(withTitle: "Cancel")
      alert.beginSheetModal(for: parent) { response in
        if response == .alertFirstButtonReturn { action() }
      }
    }
    return button
  }
#endif
