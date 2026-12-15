import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Clear browsing data for one profile, with a time range.
final class BrowserClearDataView: BrowserSheetPanel {
  private let environment: BrowserEnvironment
  private let profileID: UUID
  private let profile: BrowserProfileChip
  private let rangeLabel = BrowserLabel.browserLabel("Time range")
  private var range = Range.allTime
  private var types: BrowserDataTypes = [.history, .cookies, .cache, .siteData]
  private var running = false
  private var rows: [DataToggle] = []
  #if os(macOS)
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
  #else
    private let picker = UIButton(configuration: .bordered())
    private let scroll = UIScrollView()
  #endif

  enum Range: String, CaseIterable, Identifiable {
    case lastHour = "Last hour"
    case lastDay = "Last 24 hours"
    case lastWeek = "Last 7 days"
    case allTime = "All time"

    var id: String { rawValue }

    var since: Date? {
      switch self {
      case .lastHour: Date().addingTimeInterval(-3_600)
      case .lastDay: Date().addingTimeInterval(-86_400)
      case .lastWeek: Date().addingTimeInterval(-7 * 86_400)
      case .allTime: nil
      }
    }
  }

  init(environment: BrowserEnvironment, profileID: UUID) {
    self.environment = environment
    self.profileID = profileID
    profile = BrowserProfileChip(profile: environment.profiles.profile(id: profileID))
    super.init(title: "Clear Browsing Data", action: "Clear Data", cancelable: true)
    identify("browser.clearData")
    picker.browserID("browser.clearData.range")
    done.browserID("browser.clearData.confirm")
    done.pressed = { [weak self] in self?.clear() }
    #if os(macOS)
      picker.addItems(withTitles: Range.allCases.map(\.rawValue))
      picker.selectItem(withTitle: range.rawValue)
      picker.setAccessibilityLabel("Time range")
      picker.target = self
      picker.action = #selector(chooseRange)
    #else
      addSubview(scroll)
      picker.accessibilityLabel = "Time range"
      picker.showsMenuAsPrimaryAction = true
      updatePicker()
    #endif
    content.addSubview(profile)
    content.addSubview(rangeLabel)
    content.addSubview(picker)
    add("Browsing history", .history)
    add("Cookies", .cookies)
    add("Cached images and files", .cache)
    add("Site storage (local storage, databases, service workers)", .siteData)
    add("Site permissions and zoom levels", .siteSettings)
    add("Downloads list (files stay on disk)", .downloads)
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

  private func add(_ title: String, _ type: BrowserDataTypes) {
    let row = DataToggle(title, selected: types.contains(type)) { [weak self] selected in
      guard let self else { return }
      if selected { types.insert(type) } else { types.remove(type) }
      done.isEnabled = !types.isEmpty && !running
    }
    rows.append(row)
    content.addSubview(row)
  }

  #if os(macOS)
    @objc private func chooseRange() {
      if let title = picker.titleOfSelectedItem, let choice = Range(rawValue: title) {
        range = choice
      }
    }
  #else
    private func updatePicker() {
      picker.configuration?.title = range.rawValue
      picker.menu = UIMenu(
        children: Range.allCases.map { choice in
          UIAction(title: choice.rawValue, state: choice == range ? .on : .off) { [weak self] _ in
            self?.range = choice
            self?.updatePicker()
          }
        })
    }
  #endif

  private func clear() {
    guard !running, !types.isEmpty else { return }
    running = true
    done.isEnabled = false
    let selection = types
    let since = range.since
    Task {
      do throws(BrowserError) {
        try await environment.clearBrowsingData(
          profileID: profileID, types: selection, since: since)
        dismissSheet()
      } catch {
        showIssue(error.localizedDescription)
      }
      running = false
      done.isEnabled = !types.isEmpty
    }
  }

  override func arrange(in rect: CGRect) {
    let body = placeSheet(in: rect)
    #if os(macOS)
      let area = body
    #else
      scroll.frame = body
      let area = CGRect(origin: .zero, size: body.size)
    #endif
    let chip = min(area.width, profile.intrinsicContentSize.width)
    profile.frame = CGRect(
      x: isLayoutRightToLeft ? area.maxX - chip : area.minX,
      y: area.minY, width: chip, height: 22)
    let menuWidth = min(170, area.width * 0.6)
    let top = profile.frame.maxY + 8
    rangeLabel.frame = CGRect(
      x: isLayoutRightToLeft ? area.minX + menuWidth + 8 : area.minX,
      y: top + (controlHeight - rangeLabel.intrinsicContentSize.height) / 2,
      width: max(1, area.width - menuWidth - 8), height: rangeLabel.intrinsicContentSize.height)
    picker.frame = CGRect(
      x: isLayoutRightToLeft ? area.minX : area.maxX - menuWidth,
      y: top, width: menuWidth, height: controlHeight)
    var offset = picker.frame.maxY + 6
    for row in rows {
      let height = row.contentSizeThatFits(width: area.width).height
      row.frame = CGRect(x: area.minX, y: offset, width: area.width, height: height)
      offset += height + 4
    }
    #if os(iOS)
      let size = CGSize(width: area.width, height: offset)
      if scroll.contentSize != size { scroll.contentSize = size }
    #endif
  }
}

final class DataToggle: NativeLayoutView {
  private var change: (Bool) -> Void
  #if os(macOS)
    private let toggle = NSButton(checkboxWithTitle: "", target: nil, action: nil)
  #else
    private let label = BrowserLabel.browserLabel("", lines: 0)
    private let toggle = UISwitch()
  #endif

  init(_ title: String, selected: Bool, change: @escaping (Bool) -> Void) {
    self.change = change
    super.init(frame: .zero)
    addSubview(toggle)
    #if os(macOS)
      toggle.target = self
      toggle.action = #selector(update)
    #else
      addSubview(label)
      toggle.addTarget(self, action: #selector(update), for: .valueChanged)
    #endif
    configure(title, selected: selected, change: change)
  }

  func configure(
    _ title: String, selected: Bool, singleLine: Bool = false, change: @escaping (Bool) -> Void
  ) {
    self.change = change
    #if os(macOS)
      toggle.title = title
      toggle.state = selected ? .on : .off
      toggle.cell?.wraps = !singleLine
      if singleLine {
        toggle.cell?.lineBreakMode = .byTruncatingMiddle
        toggle.toolTip = title
      }
    #else
      label.text = title
      label.numberOfLines = singleLine ? 1 : 0
      if singleLine { label.lineBreakMode = .byTruncatingMiddle }
      toggle.isOn = selected
      toggle.accessibilityLabel = title
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func update() {
    #if os(macOS)
      change(toggle.state == .on)
    #else
      change(toggle.isOn)
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 380
    #if os(macOS)
      let maxSize = CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
      let height = max(24, ceil(toggle.cell?.cellSize(forBounds: maxSize).height ?? 0))
    #else
      let height = max(44, label.contentSizeThatFits(width: max(1, width - 60)).height)
    #endif
    return CGSize(width: width, height: height)
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let width = min(rect.width, ceil(toggle.intrinsicContentSize.width))
      toggle.place(
        in: CGRect(
          x: isLayoutRightToLeft ? rect.width - width : 0, y: 0, width: width, height: rect.height))
    #else
      let size = toggle.intrinsicContentSize
      toggle.frame = CGRect(
        x: isLayoutRightToLeft ? 0 : rect.width - size.width, y: rect.midY - size.height / 2,
        width: size.width, height: size.height)
      label.frame = CGRect(
        x: isLayoutRightToLeft ? size.width + 8 : 0, y: 0,
        width: max(1, rect.width - size.width - 8), height: rect.height)
    #endif
  }
}

/// Remembered permission decisions of one profile, with removal.
final class BrowserSiteSettingsView: BrowserSheetPanel {
  private let store: BrowserPermissionStore
  private let profile: BrowserProfile
  private let list = BrowserRowList(rowHeight: 56)
  private let empty = BrowserLabel.browserLabel("No Remembered Permissions", lines: 0)

  init(store: BrowserPermissionStore, profile: BrowserProfile) {
    self.store = store
    self.profile = profile
    super.init(title: "Site Permissions")
    addSubview(list)
    addSubview(empty)
    #if os(macOS)
      empty.alignment = .center
    #else
      empty.textAlignment = .center
    #endif
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refresh() {
    let decisions = store.decisions(for: profile)
    empty.isHidden = !decisions.isEmpty
    list.isHidden = decisions.isEmpty
    list.show(decisions.keys.sorted()) {
      PermissionRow()
    } update: { [weak self] row, key in
      row.show(key: key, allowed: decisions[key] == .allow)
      row.forget.pressed = { [weak self] in
        guard let self else { return }
        store.forget(key: key, profile: profile)
        refresh()
      }
    }
  }

  override func arrange(in rect: CGRect) {
    let body = placeSheet(in: rect)
    list.place(in: body)
    let height = empty.contentSizeThatFits(width: body.width).height
    empty.frame = CGRect(x: body.minX, y: body.midY - height / 2, width: body.width, height: height)
  }
}

private final class PermissionRow: NativeLayoutView {
  let forget = BrowserButton("Forget", icon: "xmark.circle", style: .plain)
  private let origin = BrowserLabel.browserLabel("")
  private let permission = BrowserLabel.browserLabel("", secondary: true)
  private let status = BrowserLabel.browserLabel("")

  init() {
    super.init(frame: .zero)
    for child in [origin, permission, status, forget] as [BrowserPlatformView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(key: String, allowed: Bool) {
    let parts = key.split(separator: "|")
    origin.browserText = parts.first.map(String.init) ?? key
    let bit = parts.last.map(String.init) ?? ""
    permission.browserText =
      BrowserPermissions.named.first { String($0.0.rawValue) == bit }?.1 ?? "Permission \(bit)"
    status.browserText = allowed ? "Allowed" : "Blocked"
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    forget.frame = CGRect(x: rtl ? 0 : rect.width - 44, y: rect.midY - 22, width: 44, height: 44)
    let side = min(86, ceil(status.intrinsicContentSize.width))
    status.frame = CGRect(
      x: rtl ? 46 : rect.width - 46 - side, y: rect.midY - 11, width: side, height: 22)
    let left = rtl ? 56 + side : 8
    let width = max(0, rect.width - side - 64)
    origin.frame = CGRect(x: left, y: 5, width: width, height: 22)
    permission.frame = CGRect(x: left, y: 28, width: width, height: 22)
  }
}
