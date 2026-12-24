public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension BrowserProfileColor {
  /// The adaptive system color for the profile.
  @MainActor public var platformColor: NativeColor {
    switch self {
    case .blue: .systemBlue
    case .purple: .systemPurple
    case .pink: .systemPink
    case .red: .systemRed
    case .orange: .systemOrange
    case .yellow: .systemYellow
    case .green: .systemGreen
    case .teal: .systemTeal
    case .gray: .systemGray
    }
  }

  /// Display name.
  public var displayName: String { rawValue.capitalized }
}

extension BrowserProfileAvatar {
  /// The same profile portrait for toolbars, menus and the profile editor.
  @MainActor public static func image(for profile: BrowserUserProfile?, size: CGFloat = 18)
    -> NativeImage
  {
    let side = max(1, size)
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let tint = profile?.color.platformColor ?? .systemGray
    #if os(macOS)
      let image = NSImage(size: bounds.size, flipped: false) { _ in
        let circle = NSBezierPath(ovalIn: bounds)
        let light = tint.blended(withFraction: 0.22, of: .white) ?? tint
        NSGradient(starting: light, ending: tint)?.draw(in: circle, angle: -90)
        drawMark(profile, in: bounds)
        return true
      }
      image.accessibilityDescription = profile?.name ?? "Deleted profile"
      return image
    #else
      return UIGraphicsImageRenderer(size: bounds.size).image { context in
        let circle = UIBezierPath(ovalIn: bounds)
        circle.addClip()
        tint.setFill()
        circle.fill()
        let colors = [UIColor.white.withAlphaComponent(0.22).cgColor, UIColor.clear.cgColor]
        if let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil) {
          context.cgContext.drawLinearGradient(
            gradient, start: .zero, end: CGPoint(x: 0, y: side), options: [])
        }
        drawMark(profile, in: bounds)
      }
    #endif
  }

  @MainActor private static func drawMark(_ profile: BrowserUserProfile?, in bounds: CGRect) {
    let mark = profile?.avatar ?? .symbol("person.fill")
    let text: String
    let font: NativeFont
    switch mark {
    case .symbol(let name):
      guard
        let symbol = NativeImage.symbol(
          name, pointSize: bounds.width * 0.5, weight: .semibold, tint: .white)
      else { return }
      let origin = CGPoint(
        x: bounds.midX - symbol.size.width / 2, y: bounds.midY - symbol.size.height / 2)
      symbol.draw(in: CGRect(origin: origin, size: symbol.size))
      return
    case .initials:
      text = profile?.initials ?? "?"
      font = .systemFont(ofSize: bounds.width * 0.42, weight: .semibold)
    case .emoji(let emoji):
      text = emoji
      font = .systemFont(ofSize: bounds.width * 0.6)
    }
    let label = NSAttributedString(
      string: text, attributes: [.font: font, .foregroundColor: NativeColor.white])
    let size = label.size()
    label.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
  }
}

/// Avatar and name with a tinted capsule.
final class BrowserProfileChip: NativeLayoutView {
  private let avatar = NativeIcon()
  private let name = NativeLabel.browser(style: .callout)
  private let row = NativeStack(
    .horizontal, spacing: 5, insets: ContentInsets(top: 3, leading: 3, bottom: 3, trailing: 8),
    alignment: .center)
  private var current: BrowserUserProfile?
  private let showsName: Bool

  init(profile: BrowserUserProfile?, showsName: Bool = true) {
    self.showsName = showsName
    super.init(frame: .zero)
    configureAccessibility(role: .staticText, isElement: true)
    row.append(avatar, fixed: 16)
    if showsName { row.append(name, share: 1) }
    addSubview(row)
    setProfile(profile)
  }

  func setProfile(_ profile: BrowserUserProfile?) {
    guard profile != current || avatar.image == nil else { return }
    current = profile
    avatar.image = BrowserProfileAvatar.image(for: profile, size: 16)
    name.value = profile?.name ?? "Deleted"
    configureAccessibility(label: "Profile \(profile?.name ?? "deleted")")
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: showsName ? 32 + ceil(name.intrinsicContentSize.width) : 22, height: 22)
  }

  override func arrange(in rect: CGRect) {
    let tint = (current?.color.platformColor ?? .systemGray).withAlphaComponent(0.16)
    setSurface(background: tint, cornerRadius: rect.height / 2)
    row.place(in: rect)
  }
}

/// The current profile is shown as a chip even where the browser has only one profile.
final class BrowserProfileMenu: NativeLayoutView {
  private let model: BrowserTabModel
  private let environment: BrowserEnvironment
  private let sheet: (BrowserTabSheet) -> Void
  private let chip = BrowserProfileChip(profile: nil)
  private let button = NativeButton.plain("", id: "browser.profileChip")
  private let observation = NativeObservation()
  private let popover = NativePopover()

  init(
    model: BrowserTabModel, environment: BrowserEnvironment,
    sheet: @escaping (BrowserTabSheet) -> Void
  ) {
    self.model = model
    self.environment = environment
    self.sheet = sheet
    super.init(frame: .zero)
    addSubview(chip)
    addSubview(button)
    button.onPress = { [weak self] in self?.show() }
    observation.bind {
      model.profile
    } update: { [weak self] profile in
      guard let self else { return }
      chip.setProfile(profile)
      let label = "Profile: \(profile?.name ?? "deleted")"
      button.configureAccessibility(label: label)
      button.setToolTip(label)
      chip.configureAccessibility(isElement: false)
      #if os(iOS)
        chip.accessibilityElementsHidden = true
      #endif
      invalidateMeasurement()
    }
    attachmentDidChange = { [weak self] mounted in
      if !mounted { self?.popover.close(animated: false) }
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: min(160, chip.intrinsicContentSize.width), height: 26)
  }

  override func arrange(in rect: CGRect) {
    chip.place(x: 0, y: rect.midY - 11, width: rect.width, height: 22)
    button.place(in: rect)
  }

  private func show() {
    if popover.isPresented {
      popover.close()
      return
    }
    let menu = BrowserProfileMenuContent(model: model, environment: environment) {
      [weak self] selected in
      guard let self else { return }
      popover.close()
      if let selected {
        environment.openTab(url: nil, profileID: selected, opener: model)
      } else {
        sheet(.profiles)
      }
    }
    popover.present(menu, size: menu.contentSizeThatFits(), from: button)
  }
}

final class BrowserProfileMenuContent: NativeLayoutView {
  private let observation = NativeObservation()
  private let list = BrowserRowList(rowHeight: 42)
  private let stack = NativeStack(
    .vertical, spacing: 6, insets: ContentInsets(horizontal: 12, vertical: 10))
  private var count = 0

  init(model: BrowserTabModel, environment: BrowserEnvironment, pick: @escaping (UUID?) -> Void) {
    super.init(frame: .zero)
    stack.append(NativeLabel.browser("New Tab in Profile", secondary: true, style: .caption1))
    stack.append(list, share: 1)
    stack.append(NativeButton.plain("Manage Profiles…") { pick(nil) }, fixed: 40)
    addSubview(stack)
    observation.observe { [weak self] in
      guard let self else { return }
      let store = environment.profiles
      let current = store.defaultProfileID
      count = store.profiles.count
      list.show(store.profiles) {
        NativeButton.plain("")
      } update: { button, profile in
        let label = current == profile.id ? "\(profile.name) (default)" : profile.name
        let avatar = BrowserProfileAvatar.image(for: profile, size: 18)
        button.setTitle(label)
        button.identify("browser.profileMenu.\(profile.name)")
        #if os(macOS)
          button.image = avatar
          button.imagePosition = .imageLeading
          button.alignment = .natural
        #else
          button.configuration?.image = avatar
          button.configuration?.imagePadding = 8
          button.contentHorizontalAlignment = .leading
        #endif
        button.onPress = { pick(profile.id) }
      }
      invalidateMeasurement()
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: 260, height: CGFloat(min(count, 8)) * 42 + 92)
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      stack.place(in: rect)
    #else
      stack.place(in: rect.inset(by: safeAreaInsets))
    #endif
  }
}

/// Lists the profile store and keeps selection, deletion and storage errors in the same sheet.
final class BrowserProfileManagerView: BrowserSheetPanel {
  private let store: BrowserProfileStore
  private let observation = NativeObservation()
  private let list = BrowserRowList(rowHeight: 56)
  private let add = NativeButton.bordered("Add Profile", id: "browser.profiles.add")
  private let bodyStack = NativeStack(.vertical, spacing: 12)
  private var error: BrowserError?

  init(environment: BrowserEnvironment) {
    store = environment.profiles
    super.init(title: "Profiles")
    identify("browser.profiles")
    bodyStack.append(
      NativeLabel.browser(
        "Each profile keeps its own cookies, history, bookmarks and site settings.",
        secondary: true, lines: 0))
    bodyStack.append(list, share: 1)
    addSubview(bodyStack)
    addSubview(add)
    add.onPress = { [weak self] in self?.create() }
    observation.observe { [weak self] in self?.refresh() }
  }

  private func refresh() {
    let profiles = store.profiles
    let current = store.defaultProfileID
    list.show(profiles, make: ProfileRow.init) { [weak self] row, profile in
      row.apply(profile, isDefault: profile.id == current, canRemove: profiles.count > 1)
      row.makeDefault.onPress = { [weak self] in self?.makeDefault(profile) }
      row.edit.onPress = { [weak self] in self?.edit(profile) }
      row.remove.onPress = { [weak self] in self?.remove(profile) }
    }
    showIssue((error ?? store.lastError)?.localizedDescription)
  }

  private func create() {
    let colors = BrowserProfileColor.allCases
    edit(BrowserUserProfile(name: "", color: colors[store.profiles.count % colors.count]))
  }

  private func edit(_ profile: BrowserUserProfile) {
    let isNew = store.profile(id: profile.id) == nil
    let editor = BrowserProfileEditor(profile: profile, isNew: isNew) { [weak self] in
      self?.save($0)
    }
    BrowserSheets.present(editor, from: self, width: 400, height: 396, initialFocus: editor.name)
  }

  private func save(_ edited: BrowserUserProfile) {
    run { () throws(BrowserError) in
      if store.profile(id: edited.id) == nil {
        try store.create(name: edited.name, color: edited.color, avatar: edited.avatar)
      } else {
        try store.update(edited)
      }
    }
  }

  private func makeDefault(_ profile: BrowserUserProfile) {
    run { () throws(BrowserError) in try store.setDefault(profile.id) }
  }

  private func run(_ change: () throws(BrowserError) -> Void) {
    do {
      try change()
      error = nil
    } catch {
      self.error = error
    }
    showIssue((error ?? store.lastError)?.localizedDescription)
  }

  private func remove(_ profile: BrowserUserProfile) {
    BrowserSheets.confirm(
      from: self, title: "Delete \(profile.name)?",
      message: "Its tabs close, and its cookies, history, bookmarks and site settings are removed.",
      destructive: "Delete Profile and Its Data"
    ) { [weak self] in
      Task { await self?.delete(profile.id) }
    }
  }

  private func delete(_ id: UUID) async {
    do {
      try await store.delete(id: id)
      error = nil
    } catch {
      self.error = error
    }
    showIssue((error ?? store.lastError)?.localizedDescription)
  }

  override func arrange(in rect: CGRect) { bodyStack.place(in: placeSheet(in: rect, leading: add)) }
}

private final class ProfileRow: NativeLayoutView {
  let makeDefault = NativeButton.plain("Make Default")
  let edit = NativeButton.plain("Edit", symbol: "pencil")
  let remove = NativeButton.plain("Delete", symbol: "trash")
  private let avatar = NativeIcon()
  private let name = NativeLabel.browser()
  private let subtitle = NativeLabel.browser(
    "Default for new tabs", secondary: true, style: .caption1)
  private let row = NativeStack(
    .horizontal, spacing: 6, insets: ContentInsets(horizontal: 6, vertical: 0), alignment: .center)

  init() {
    super.init(frame: .zero)
    row.append(avatar, fixed: 28)
    row.append(NativeStack(.vertical, spacing: 2, views: [name, subtitle]), share: 1)
    row.append(makeDefault)
    row.append(edit, fixed: 36)
    row.append(remove, fixed: 36)
    addSubview(row)
  }

  func apply(_ profile: BrowserUserProfile, isDefault: Bool, canRemove: Bool) {
    name.value = profile.name
    avatar.image = BrowserProfileAvatar.image(for: profile, size: 28)
    subtitle.isHidden = !isDefault
    makeDefault.isHidden = isDefault
    remove.isEnabled = canRemove
    edit.identify("browser.profiles.edit.\(profile.name)")
    remove.identify("browser.profiles.delete.\(profile.name)")
    makeDefault.identify("browser.profiles.default.\(profile.name)")
    requestLayout()
  }
}

/// A local draft keeps edits out of the profile store until Add or Save.
final class BrowserProfileEditor: BrowserSheetPanel {
  private var profile: BrowserUserProfile
  private let save: (BrowserUserProfile) -> Void
  private let choices: [BrowserProfileAvatar] =
    [.initials] + BrowserProfileAvatar.symbols.map { .symbol($0) }
  private let preview = NativeIcon()
  let name = NativeTextField("Name", id: "browser.profileEditor.name", verbatim: false)
  private let emoji = NativeTextField("Or an emoji", id: "browser.profileEditor.emoji")
  private var colors: [NativeButton] = []
  private var avatars: [NativeButton] = []
  private let form = NativeStack(.vertical, spacing: 10)
  private lazy var scroll = NativeScrollPane(content: form)

  init(profile: BrowserUserProfile, isNew: Bool, save: @escaping (BrowserUserProfile) -> Void) {
    self.profile = profile
    self.save = save
    super.init(title: "", action: isNew ? "Add" : "Save", cancelable: true)
    heading.isHidden = true
    done.identify("browser.profileEditor.save")
    done.onPress = { [weak self] in self?.commit() }
    #if os(iOS)
      scroll.scrollView.keyboardDismissMode = .onDrag
    #endif
    name.value = profile.name
    name.submitted = done.onPress
    name.changed = { [weak self] title in
      self?.profile.name = title
      self?.updatePreview()
    }
    emoji.submitted = done.onPress
    emoji.changed = { [weak self] value in
      if let first = value.first { self?.selectAvatar(.emoji(String(first))) }
    }
    if case .emoji(let glyph) = profile.avatar { emoji.value = glyph }

    let header = NativeStack(.horizontal, spacing: 12, alignment: .center)
    header.append(preview, fixed: 44)
    header.append(name, share: 1)
    let colorRow = NativeWrapRow(spacing: 8)
    let avatarRow = NativeWrapRow(spacing: 6)
    makeChoices(colorRow: colorRow, avatarRow: avatarRow)
    let emojiRow = NativeStack(.horizontal, alignment: .center)
    emojiRow.append(emoji, fixed: 134)
    emojiRow.appendSpace()

    for view in [
      header, NativeLabel.browser("Color", style: .headline), colorRow,
      NativeLabel.browser("Avatar", style: .headline), avatarRow, emojiRow,
    ] as [NativeView] {
      form.append(view)
    }
    addSubview(scroll)
    updatePreview()
  }

  private func makeChoices(colorRow: NativeWrapRow, avatarRow: NativeWrapRow) {
    colors = BrowserProfileColor.allCases.map { color in
      let button = NativeButton.plain("", id: "browser.profileEditor.color.\(color.rawValue)") {
        [weak self] in
        self?.profile.color = color
        self?.updatePreview()
      }
      button.configureAccessibility(label: color.displayName)
      button.setToolTip(color.displayName)
      return button
    }
    colorRow.setViews(colors)
    avatars = choices.map { choice in
      let symbol: String? = if case .symbol(let name) = choice { name } else { nil }
      return .plain(symbol ?? "", symbol: symbol) { [weak self] in self?.selectAvatar(choice) }
    }
    avatarRow.setViews(avatars)
  }

  private func selectAvatar(_ avatar: BrowserProfileAvatar) {
    profile.avatar = avatar
    if case .emoji = avatar {
      updatePreview()
      return
    }
    emoji.value = ""
    updatePreview()
  }

  private func updatePreview() {
    done.isEnabled = !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    preview.image = BrowserProfileAvatar.image(for: profile, size: 44)
    avatars.first?.setTitle(profile.initials)
    for (color, button) in zip(BrowserProfileColor.allCases, colors) {
      style(button, color: color.platformColor, selected: profile.color == color, swatch: true)
    }
    for (avatar, button) in zip(choices, avatars) {
      style(
        button, color: profile.color.platformColor, selected: profile.avatar == avatar,
        swatch: false)
    }
  }

  private func style(_ button: NativeButton, color: NativeColor, selected: Bool, swatch: Bool) {
    let fill: NativeColor = swatch ? color : selected ? color.withAlphaComponent(0.3) : .clear
    button.configureAccessibility(selected: selected)
    button.setSurface(
      background: fill, border: .primaryLabel, borderWidth: selected && swatch ? 2 : 0,
      cornerRadius: swatch ? 12 : 6)
  }

  private func commit() {
    guard done.isEnabled else { return }
    save(profile)
    dismissSheet()
  }

  override func arrange(in rect: CGRect) { scroll.place(in: placeSheet(in: rect)) }
}
