import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
