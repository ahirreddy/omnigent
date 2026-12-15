import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
