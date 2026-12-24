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
            gradient, start: .zero,
            end: CGPoint(x: 0, y: side), options: [])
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
      let style = NativeImage.SymbolConfiguration(pointSize: bounds.width * 0.5, weight: .semibold)
      #if os(macOS)
        let config = style.applying(.init(paletteColors: [.white]))
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
          .withSymbolConfiguration(config)
      #else
        let symbol = UIImage(systemName: name, withConfiguration: style)?
          .withTintColor(.white, renderingMode: .alwaysOriginal)
      #endif
      guard let symbol else { return }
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
  private let avatar = BrowserImageView()
  private let name = BrowserLabel.browserLabel("")
  private var current: BrowserUserProfile?
  private let showsName: Bool

  init(profile: BrowserUserProfile?, showsName: Bool = true) {
    self.showsName = showsName
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    #else
      isAccessibilityElement = true
    #endif
    name.font = .preferredFont(forTextStyle: .callout)
    addSubview(avatar)
    if showsName { addSubview(name) }
    setProfile(profile)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func setProfile(_ profile: BrowserUserProfile?) {
    guard profile != current || avatar.image == nil else { return }
    current = profile
    avatar.image = BrowserProfileAvatar.image(for: profile, size: 16)
    name.browserText = profile?.name ?? "Deleted"
    let title = "Profile \(profile?.name ?? "deleted")"
    #if os(macOS)
      setAccessibilityLabel(title)
    #else
      accessibilityLabel = title
    #endif
    invalidateIntrinsicContentSize()
    requestLayout()
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: showsName ? 32 + ceil(name.intrinsicContentSize.width) : 22, height: 22)
  }

  override func arrange(in rect: CGRect) {
    let tint = (current?.color.platformColor ?? .systemGray).withAlphaComponent(0.16)
    #if os(macOS)
      layer?.backgroundColor = tint.cgColor
      layer?.cornerRadius = rect.height / 2
    #else
      backgroundColor = tint
      layer.cornerRadius = rect.height / 2
    #endif
    avatar.frame = CGRect(
      x: isLayoutRightToLeft ? rect.width - 19 : 3, y: rect.midY - 8, width: 16, height: 16)
    let height = name.intrinsicContentSize.height
    name.frame = CGRect(
      x: isLayoutRightToLeft ? 8 : 24, y: rect.midY - height / 2,
      width: max(0, rect.width - 32), height: height)
  }
}

/// The current profile is shown as a chip even where the browser has only one profile.
final class BrowserProfileMenu: NativeLayoutView {
  private let model: BrowserTabModel
  private let environment: BrowserEnvironment
  private let sheet: (BrowserTabSheet) -> Void
  private let chip = BrowserProfileChip(profile: nil)
  private let button = BrowserButton("", identifier: "browser.profileChip", style: .plain)
  private let observation = NativeObservation()
  #if os(macOS)
    private var popover: NSPopover?
  #endif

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
    button.pressed = { [weak self] in self?.show() }
    observation.bind {
      model.profile
    } update: { [weak self] profile in
      guard let self else { return }
      chip.setProfile(profile)
      let label = "Profile: \(profile?.name ?? "deleted")"
      #if os(macOS)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        chip.setAccessibilityElement(false)
      #else
        button.accessibilityLabel = label
        chip.isAccessibilityElement = false
        chip.accessibilityElementsHidden = true
      #endif
      invalidateMeasurement()
    }
    #if os(macOS)
      attachmentDidChange = { [weak self] mounted in
        if !mounted { self?.popover?.close() }
      }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: min(160, chip.intrinsicContentSize.width), height: 26)
  }

  override func arrange(in rect: CGRect) {
    chip.frame = CGRect(x: 0, y: rect.midY - 11, width: rect.width, height: 22)
    button.place(in: rect)
  }

  private func show() {
    #if os(macOS)
      if let popover, popover.isShown {
        popover.performClose(nil)
        return
      }
    #endif
    let controller = NativeViewController()
    let choose: (UUID?) -> Void = { [weak self, weak controller] selected in
      guard let self else { return }
      let action = { [model, environment, sheet] in
        if let selected {
          environment.openTab(url: nil, profileID: selected, opener: model)
        } else {
          sheet(.profiles)
        }
      }
      #if os(macOS)
        popover?.performClose(nil)
        action()
      #else
        controller?.dismiss(animated: true, completion: action)
      #endif
    }
    let menu = BrowserProfileMenuContent(model: model, environment: environment, pick: choose)
    controller.view = menu
    controller.preferredContentSize = menu.contentSizeThatFits()
    #if os(macOS)
      let panel = NSPopover()
      panel.contentViewController = controller
      panel.contentSize = controller.preferredContentSize
      panel.behavior = .transient
      popover = panel
      panel.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    #else
      controller.modalPresentationStyle = .popover
      controller.popoverPresentationController?.sourceView = button
      controller.popoverPresentationController?.sourceRect = button.bounds
      BrowserSheets.presenter(of: self)?.present(controller, animated: true)
    #endif
  }
}

final class BrowserProfileMenuContent: NativeLayoutView {
  private let title = BrowserLabel.browserLabel("New Tab in Profile", secondary: true)
  private let manage = BrowserButton("Manage Profiles…", style: .plain)
  private let observation = NativeObservation()
  private let list = BrowserRowList(rowHeight: 42)
  private var count = 0

  init(model: BrowserTabModel, environment: BrowserEnvironment, pick: @escaping (UUID?) -> Void) {
    super.init(frame: .zero)
    title.font = .preferredFont(forTextStyle: .caption1)
    addSubview(title)
    addSubview(list)
    addSubview(manage)
    manage.pressed = { pick(nil) }
    observation.observe { [weak self] in
      guard let self else { return }
      let store = environment.profiles
      let current = store.defaultProfileID
      count = store.profiles.count
      list.show(store.profiles) {
        BrowserButton("", style: .plain)
      } update: { button, profile in
        let label = current == profile.id ? "\(profile.name) (default)" : profile.name
        let avatar = BrowserProfileAvatar.image(for: profile, size: 18)
        button.setLabel(label)
        button.browserID("browser.profileMenu.\(profile.name)")
        #if os(macOS)
          button.image = avatar
          button.imagePosition = .imageLeading
          button.alignment = .natural
        #else
          button.configuration?.image = avatar
          button.configuration?.imagePadding = 8
          button.contentHorizontalAlignment = .leading
        #endif
        button.pressed = { pick(profile.id) }
      }
      invalidateMeasurement()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: 260, height: CGFloat(min(count, 8)) * 42 + 92)
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let body = rect
    #else
      let body = rect.inset(by: safeAreaInsets)
    #endif
    let width = max(0, body.width - 24)
    title.frame = CGRect(x: body.minX + 12, y: body.minY + 10, width: width, height: 20)
    list.frame = CGRect(
      x: body.minX + 12, y: body.minY + 36, width: width, height: max(1, body.height - 92))
    manage.frame = CGRect(x: body.minX + 12, y: body.maxY - 52, width: width, height: 44)
  }
}

/// Lists the profile store and keeps selection, deletion and storage errors in the same sheet.
final class BrowserProfileManagerView: BrowserSheetPanel {
  private let store: BrowserProfileStore
  private let observation = NativeObservation()
  private let descriptionLabel = BrowserLabel.browserLabel(
    "Each profile keeps its own cookies, history, bookmarks and site settings.",
    secondary: true, lines: 0)
  private let list = BrowserRowList(rowHeight: 56)
  private let add = BrowserButton("Add Profile", identifier: "browser.profiles.add")
  private var error: BrowserError?

  init(environment: BrowserEnvironment) {
    store = environment.profiles
    super.init(title: "Profiles")
    browserID("browser.profiles")
    for view in [descriptionLabel, list, add] as [BrowserPlatformView] { addSubview(view) }
    add.pressed = { [weak self] in self?.create() }
    observation.observe { [weak self] in self?.refresh() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refresh() {
    let profiles = store.profiles
    let current = store.defaultProfileID
    list.show(profiles) {
      ProfileRow()
    } update: { [weak self] row, profile in
      row.apply(profile, isDefault: profile.id == current, canRemove: profiles.count > 1)
      row.makeDefault.pressed = { [weak self] in self?.makeDefault(profile) }
      row.edit.pressed = { [weak self] in self?.edit(profile) }
      row.remove.pressed = { [weak self] in self?.remove(profile) }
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

  override func arrange(in rect: CGRect) {
    let body = placeSheet(in: rect, leading: add)
    descriptionLabel.frame = CGRect(
      x: body.minX, y: body.minY, width: body.width,
      height: descriptionLabel.contentSizeThatFits(width: body.width).height)
    let top = descriptionLabel.frame.maxY + 12
    list.frame = CGRect(x: body.minX, y: top, width: body.width, height: max(0, body.maxY - top))
  }
}

private final class ProfileRow: NativeLayoutView {
  let makeDefault = BrowserButton("Make Default", style: .plain)
  let edit = BrowserButton("Edit", icon: "pencil", style: .plain)
  let remove = BrowserButton("Delete", icon: "trash", style: .plain)
  private let avatar = BrowserImageView()
  private let name = BrowserLabel.browserLabel("")
  private let subtitle = BrowserLabel.browserLabel("Default for new tabs", secondary: true)

  init() {
    super.init(frame: .zero)
    subtitle.font = .preferredFont(forTextStyle: .caption1)
    for child in [avatar, name, subtitle, makeDefault, edit, remove] as [BrowserPlatformView] {
      addSubview(child)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ profile: BrowserUserProfile, isDefault: Bool, canRemove: Bool) {
    name.browserText = profile.name
    avatar.image = BrowserProfileAvatar.image(for: profile, size: 28)
    subtitle.isHidden = !isDefault
    makeDefault.isHidden = isDefault
    remove.isEnabled = canRemove
    edit.browserID("browser.profiles.edit.\(profile.name)")
    remove.browserID("browser.profiles.delete.\(profile.name)")
    makeDefault.browserID("browser.profiles.default.\(profile.name)")
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    let width = rect.width
    let side: CGFloat = width < 350 ? 36 : 44
    var trailing: CGFloat = 4
    for button in [remove, edit, makeDefault] where !button.isHidden {
      let span =
        button === makeDefault
        ? min(width * 0.37, ceil(button.intrinsicContentSize.width) + 6) : side
      button.frame = CGRect(
        x: rtl ? trailing : width - trailing - span, y: rect.midY - 22, width: span, height: 44)
      trailing += span
    }
    avatar.frame = CGRect(x: rtl ? width - 34 : 6, y: rect.midY - 14, width: 28, height: 28)
    let left = rtl ? trailing + 4 : 44
    let room = max(0, width - trailing - 48)
    let nameHeight = name.intrinsicContentSize.height
    let detailHeight = subtitle.isHidden ? 0 : subtitle.intrinsicContentSize.height + 2
    let top = floor(rect.midY - (nameHeight + detailHeight) / 2)
    name.frame = CGRect(x: left, y: top, width: room, height: nameHeight)
    subtitle.frame = CGRect(x: left, y: name.frame.maxY + 2, width: room, height: detailHeight)
  }
}

/// A local draft keeps edits out of the profile store until Add or Save.
final class BrowserProfileEditor: BrowserSheetPanel {
  private var profile: BrowserUserProfile
  private let save: (BrowserUserProfile) -> Void
  private let choices: [BrowserProfileAvatar] =
    [.initials] + BrowserProfileAvatar.symbols.map { .symbol($0) }
  private let preview = BrowserImageView()
  let name = BrowserTextField("Name", identifier: "browser.profileEditor.name")
  private let colorTitle = BrowserLabel.browserLabel("Color")
  private let avatarTitle = BrowserLabel.browserLabel("Avatar")
  private let emoji = BrowserTextField("Or an emoji", identifier: "browser.profileEditor.emoji")
  private var colors: [BrowserButton] = []
  private var avatars: [BrowserButton] = []
  #if os(iOS)
    private let scroll = UIScrollView()
  #endif

  init(profile: BrowserUserProfile, isNew: Bool, save: @escaping (BrowserUserProfile) -> Void) {
    self.profile = profile
    self.save = save
    super.init(title: "", action: isNew ? "Add" : "Save", cancelable: true)
    heading.isHidden = true
    done.browserID("browser.profileEditor.save")
    done.pressed = { [weak self] in self?.commit() }
    #if os(iOS)
      addSubview(scroll)
      scroll.keyboardDismissMode = .onDrag
    #endif
    name.value = profile.name
    name.submit = done.pressed
    name.edit = { [weak self] title in
      self?.profile.name = title
      self?.updatePreview()
    }
    emoji.submit = done.pressed
    emoji.edit = { [weak self] value in
      if let first = value.first { self?.selectAvatar(.emoji(String(first))) }
    }
    if case .emoji(let glyph) = profile.avatar { emoji.value = glyph }
    for child in [preview, name, colorTitle, avatarTitle, emoji] as [BrowserPlatformView] {
      content.addSubview(child)
    }
    colorTitle.font = .preferredFont(forTextStyle: .headline)
    avatarTitle.font = .preferredFont(forTextStyle: .headline)
    makeChoices()
    updatePreview()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private var content: BrowserPlatformView {
    #if os(macOS)
      self
    #else
      scroll
    #endif
  }

  private func makeChoices() {
    for color in BrowserProfileColor.allCases {
      let button = BrowserButton("", style: .plain) { [weak self] in
        self?.profile.color = color
        self?.updatePreview()
      }
      button.browserID("browser.profileEditor.color.\(color.rawValue)")
      #if os(macOS)
        button.wantsLayer = true
        button.setAccessibilityLabel(color.displayName)
        button.toolTip = color.displayName
      #else
        button.accessibilityLabel = color.displayName
      #endif
      colors.append(button)
      content.addSubview(button)
    }
    for choice in choices {
      let button = BrowserButton("", style: .plain) { [weak self] in self?.selectAvatar(choice) }
      if case .symbol(let name) = choice { button.setLabel(name, icon: name) }
      #if os(macOS)
        button.wantsLayer = true
      #endif
      avatars.append(button)
      content.addSubview(button)
    }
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
    avatars.first?.setLabel(profile.initials)
    for (color, button) in zip(BrowserProfileColor.allCases, colors) {
      style(button, color: color.platformColor, selected: profile.color == color, swatch: true)
    }
    for (avatar, button) in zip(choices, avatars) {
      style(
        button, color: profile.color.platformColor, selected: profile.avatar == avatar,
        swatch: false)
    }
  }

  private func style(_ button: BrowserButton, color: NativeColor, selected: Bool, swatch: Bool) {
    let fill: NativeColor = swatch ? color : selected ? color.withAlphaComponent(0.3) : .clear
    #if os(macOS)
      button.setAccessibilityValue(selected)
      guard let layer = button.layer else { return }
      layer.borderColor = NSColor.labelColor.cgColor
    #else
      if selected {
        button.accessibilityTraits.insert(.selected)
      } else {
        button.accessibilityTraits.remove(.selected)
      }
      let layer = button.layer
      layer.borderColor = UIColor.label.cgColor
    #endif
    layer.backgroundColor = fill.cgColor
    layer.borderWidth = selected && swatch ? 2 : 0
    layer.cornerRadius = swatch ? 12 : 6
  }

  private func commit() {
    guard done.isEnabled else { return }
    save(profile)
    dismissSheet()
  }

  override func arrange(in rect: CGRect) {
    let body = placeSheet(in: rect)
    #if os(macOS)
      let area = body
    #else
      scroll.frame = body
      let area = CGRect(origin: .zero, size: body.size)
    #endif
    let rtl = isLayoutRightToLeft
    preview.frame = CGRect(x: rtl ? area.maxX - 44 : area.minX, y: area.minY, width: 44, height: 44)
    name.frame = CGRect(
      x: rtl ? area.minX : area.minX + 56, y: area.minY + (44 - controlHeight) / 2,
      width: max(1, area.width - 56), height: controlHeight)
    let afterColors = placeChoices(
      colors, caption: colorTitle, top: preview.frame.maxY + 12, in: area, columns: colors.count)
    let afterAvatar = placeChoices(
      avatars, caption: avatarTitle, top: afterColors + 8, in: area, columns: 7)
    emoji.frame = CGRect(
      x: rtl ? area.maxX - 134 : area.minX, y: afterAvatar + 8, width: 134, height: controlHeight)
    #if os(iOS)
      let size = CGSize(width: area.width, height: emoji.frame.maxY + 8)
      if size != scroll.contentSize { scroll.contentSize = size }
    #endif
  }

  private func placeChoices(
    _ buttons: [BrowserButton], caption: BrowserLabel, top: CGFloat, in area: CGRect, columns: Int
  ) -> CGFloat {
    let height = ceil(caption.intrinsicContentSize.height)
    caption.frame = CGRect(x: area.minX, y: top, width: area.width, height: height)
    let step = min(40, area.width / CGFloat(columns))
    let side = buttons.count == colors.count ? min(24, step) : min(34, step)
    let start = caption.frame.maxY + 6
    for (index, button) in buttons.enumerated() {
      let offset = CGFloat(index % columns) * step
      let left = isLayoutRightToLeft ? area.maxX - offset - side : area.minX + offset
      button.frame = CGRect(
        x: left, y: start + CGFloat(index / columns) * step, width: side, height: side)
    }
    return buttons.last?.frame.maxY ?? start
  }
}
