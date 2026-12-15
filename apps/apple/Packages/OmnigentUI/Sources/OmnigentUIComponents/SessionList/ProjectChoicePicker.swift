import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A single-choice project field. Disabled agents remain visible with the reason in their title.
final class ProjectChoicePicker: NativeSlot {
  private let observation = NativeObservation()

  init(
    _ title: String, id: String, choices: [ProjectSettingsChoice], selection: NativeValue<String?>,
    optional: Bool = true, in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    var options = choices.map { (id: Optional($0.id), title: $0.title, enabled: !$0.isDisabled) }
    if optional { options.insert((nil, "No default", true), at: 0) }
    #if os(macOS)
      let button = NSPopUpButton(frame: .zero, pullsDown: false)
      button.autoenablesItems = false
      let menu = NSMenu.sidebarMenu(title)
      for option in options {
        menu.sidebarAction(option.title, enabled: option.enabled) { selection.value = option.id }
      }
      button.menu = menu
      button.setAccessibilityLabel(title)
      observation.bind {
        selection.value
      } update: { [weak button] value in
        if let index = options.firstIndex(where: { $0.id == value }) {
          button?.selectItem(at: index)
        }
      }
    #else
      let button = UIButton(type: .system)
      button.configuration = .plain()
      button.showsMenuAsPrimaryAction = true
      button.changesSelectionAsPrimaryAction = true
      button.accessibilityLabel = title
      observation.bind {
        selection.value
      } update: { [weak button] value in
        let actions = options.map { option in
          UIAction(
            title: option.title, attributes: option.enabled ? [] : .disabled,
            state: value == option.id ? .on : .off
          ) { _ in selection.value = option.id }
        }
        button?.menu = UIMenu(children: actions)
        button?.accessibilityValue = options.first { $0.id == value }?.title
      }
    #endif
    button.identify(id)
    button.isEnabled = context.isEnabled && !options.isEmpty
    content = ContentPair(
      contentLabel(title, font: context.font(.body)), button, minimumLeading: 66)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

extension NativeViewContext {
  func projectField(_ label: String, prompt: String? = nil, id: String, value: NativeValue<String>)
    -> NativeView
  {
    let field = ContentField(prompt ?? label, text: value, in: self)
    field.field.identify(id)
    field.field.describeContent(label)
    #if os(iOS)
      field.field.autocorrectionType = .no
      field.field.autocapitalizationType = .none
      field.field.smartQuotesType = .no
      field.field.smartDashesType = .no
    #endif
    guard prompt != nil else { return field }
    return ContentPair(contentLabel(label, font: font(.body)), field, minimumLeading: 110)
  }

  func projectFolder(
    host: String, initialPath: String?,
    browse:
      @escaping @MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>,
    choose: @escaping @MainActor (String) -> Void
  ) -> NativeSheet? {
    presentSheet(
      "Choose a Folder", size: CGSize(width: 460, height: 520), showsDone: false
    ) { sheet in
      FolderBrowserView(
        initialPath: initialPath, load: { await browse(host, $0) },
        choose: { path in
          choose(path)
          sheet.dismiss()
        }, cancel: sheet.dismiss
      ).makeView(in: sheet)
    }
  }
}
