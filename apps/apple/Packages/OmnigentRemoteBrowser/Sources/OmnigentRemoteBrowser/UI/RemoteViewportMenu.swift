import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension RemoteViewportMode {
  var icon: String {
    switch self {
    case .keep: "aspectratio"
    case .fitWindow: "arrow.up.left.and.arrow.down.right"
    case .fixed: "ruler"
    case .mobile: "iphone"
    }
  }

  var fixedTitle: String {
    if case .fixed(let size) = self { return "Set Remote Size (\(size.label))" }
    return "Set Remote Size"
  }
}

extension RemoteBrowserStore {
  var customSizeInitial: RemoteViewportSize {
    if case .fixed(let size) = viewportMode { return size }
    let viewport = snapshot.viewport
    return RemoteViewportSize(
      width: Int(viewport?.width ?? 1280), height: Int(viewport?.height ?? 800))
  }
}

/// A custom viewport uses whole CSS pixels, including when the fields show grouping separators.
enum RemoteSizeForm {
  static func parse(width: String, height: String, sharp: Bool) -> RemoteViewportSize? {
    func edge(_ text: String) -> Int? {
      let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if let value = Int(raw) { return value }
      do {
        let value = try Int(raw, format: .number, lenient: false)
        return value.formatted() == raw ? value : nil
      } catch {
        return nil
      }
    }
    guard let width = edge(width), let height = edge(height),
      (200...3840).contains(width), (200...3840).contains(height)
    else { return nil }
    return RemoteViewportSize(width: width, height: height, dpr: sharp ? 2 : 1)
  }
}

#if os(macOS)
  final class RemoteViewportMenu: NSPopUpButton {
    private let store: RemoteBrowserStore
    private let observation = NativeObservation()
    private struct Options: Equatable {
      let mode: RemoteViewportMode
      let canControl: Bool
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero, pullsDown: true)
      isBordered = false
      imagePosition = .imageOnly
      toolTip = "Remote viewport size"
      setAccessibilityIdentifier("remote-browser.viewport")
      setAccessibilityElement(true)
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      observation.bind {
        Options(mode: store.viewportMode, canControl: store.canSendInput)
      } update: { [weak self] options in
        self?.refresh(options)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func refresh(_ options: Options) {
      let current = options.mode
      let menu = NSMenu()
      menu.autoenablesItems = false
      let name = "Viewport: \(current.title)"
      setAccessibilityLabel(name)
      let label = menu.addItem(withTitle: name, action: nil, keyEquivalent: "")
      label.image = NSImage(systemSymbolName: current.icon, accessibilityDescription: name)
      func choice(_ mode: RemoteViewportMode, in menu: NSMenu, id: String) {
        let item = menu.addItem(
          withTitle: mode.title, action: #selector(selectMode(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = mode
        item.state = current == mode ? .on : .off
        item.setAccessibilityIdentifier("remote-browser.viewport.\(id)")
        if case .fixed = mode { return }
        item.image = NSImage(systemSymbolName: mode.icon, accessibilityDescription: nil)
      }
      choice(.keep, in: menu, id: "keep")
      choice(.fitWindow, in: menu, id: "fit")
      let parent = menu.addItem(withTitle: current.fixedTitle, action: nil, keyEquivalent: "")
      parent.image = NSImage(systemSymbolName: "ruler", accessibilityDescription: nil)
      parent.setAccessibilityIdentifier("remote-browser.viewport.fixed")
      let presets = NSMenu(title: current.fixedTitle)
      presets.autoenablesItems = false
      parent.submenu = presets
      for size in RemoteViewportMode.presets {
        choice(.fixed(size), in: presets, id: "preset.\(size.width)x\(size.height)")
      }
      presets.addItem(.separator())
      let custom = presets.addItem(
        withTitle: "Custom Size…", action: #selector(editSize), keyEquivalent: "")
      custom.target = self
      custom.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
      custom.setAccessibilityIdentifier("remote-browser.viewport.custom")
      if !options.canControl {
        menu.addItem(.separator())
        menu.addItem(withTitle: "Applies while you are in control", action: nil, keyEquivalent: "")
          .isEnabled = false
      }
      self.menu = menu
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
      if let mode = sender.representedObject as? RemoteViewportMode { store.viewportMode = mode }
    }

    @objc private func editSize() {
      guard let window = unsafe window else { return }
      let size = RemoteCustomSizeSheet(initial: store.customSizeInitial) { [store] in
        store.viewportMode = .fixed($0)
      }
      let sheet = NSWindow(
        contentRect: size.bounds, styleMask: [.titled], backing: .buffered, defer: false)
      sheet.title = "Custom Size"
      sheet.contentView = size
      sheet.initialFirstResponder = size.widthField
      window.beginSheet(sheet)
    }
  }

  final class RemoteCustomSizeSheet: NSView, NSTextFieldDelegate {
    let widthField = NSTextField()
    private let heightField = NSTextField()
    private let sharp = NSButton(
      checkboxWithTitle: "Sharp Text (2× pixels)", target: nil, action: nil)
    private let apply = NSButton(title: "Apply", target: nil, action: nil)
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private let save: (RemoteViewportSize) -> Void
    override var isFlipped: Bool { true }

    init(initial: RemoteViewportSize, apply save: @escaping (RemoteViewportSize) -> Void) {
      self.save = save
      super.init(frame: CGRect(x: 0, y: 0, width: 340, height: 254))
      let heading = NSTextField(labelWithString: "Remote size in CSS pixels")
      heading.font = .preferredFont(forTextStyle: .headline)
      heading.frame = CGRect(x: 20, y: 20, width: 300, height: 20)
      addSubview(heading)
      setUp(widthField, label: "Width", value: initial.width, top: 52)
      setUp(heightField, label: "Height", value: initial.height, top: 88)
      let help = NSTextField(labelWithString: "200 to 3840 pixels on each side.")
      help.font = .preferredFont(forTextStyle: .caption1)
      help.textColor = .secondaryLabelColor
      help.frame = CGRect(x: 20, y: 124, width: 300, height: 20)
      addSubview(help)
      sharp.state = initial.dpr > 1 ? .on : .off
      sharp.frame = CGRect(x: 20, y: 154, width: 300, height: 22)
      sharp.setAccessibilityIdentifier("remote-browser.viewport.custom.sharp")
      addSubview(sharp)
      for button in [cancel, apply] {
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(finish(_:))
        button.keyEquivalent = button === apply ? "\r" : "\u{1b}"
        button.frame = CGRect(x: button === apply ? 230 : 130, y: 204, width: 92, height: 32)
        addSubview(button)
      }
      apply.setAccessibilityIdentifier("remote-browser.viewport.custom.apply")
      apply.isEnabled = size != nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func setUp(_ field: NSTextField, label: String, value: Int, top: CGFloat) {
      let caption = NSTextField(labelWithString: label)
      caption.frame = CGRect(x: 20, y: top + 4, width: 80, height: 20)
      addSubview(caption)
      field.frame = CGRect(x: 104, y: top, width: 216, height: 26)
      field.stringValue = value.formatted()
      field.placeholderString = label
      field.setAccessibilityLabel(label)
      field.setAccessibilityIdentifier("remote-browser.viewport.custom.\(label.lowercased())")
      field.delegate = self
      addSubview(field)
    }

    private var size: RemoteViewportSize? {
      RemoteSizeForm.parse(
        width: widthField.stringValue, height: heightField.stringValue, sharp: sharp.state == .on)
    }

    func controlTextDidChange(_ notification: Notification) { apply.isEnabled = size != nil }

    @objc private func finish(_ button: NSButton) {
      if button === apply {
        guard let size else { return }
        save(size)
      }
      if let window = unsafe window { window.sheetParent?.endSheet(window) }
    }
  }
#endif
