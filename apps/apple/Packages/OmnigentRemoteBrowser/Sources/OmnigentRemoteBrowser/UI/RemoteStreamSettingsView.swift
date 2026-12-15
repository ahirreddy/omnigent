import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias RemoteStreamSettingsContainer = NSView
  private typealias Caption = NSTextField
  private typealias StreamPicker = NSPopUpButton
#else
  import UIKit
  typealias RemoteStreamSettingsContainer = UIScrollView
  private typealias Caption = UILabel
  private typealias StreamPicker = UIButton
#endif

/// The selected options are always the choices confirmed by the host.
struct RemoteStreamOptions: Equatable {
  struct Item: Equatable {
    let title: String
    let change: RemoteStreamChange
    var available = true
  }

  let title: String
  let key: String
  let items: [Item]
  let enabled: Bool
  let selected: Int

  init(title: String, key: String, items: [Item], settings: RemoteBrowserSettings, enabled: Bool) {
    self.title = title
    self.key = key
    self.items = items
    self.enabled = enabled
    selected = items.firstIndex { $0.change.matches(settings) } ?? 0
  }

  static func choices(for store: RemoteBrowserStore) -> [Self] {
    guard let settings = store.liveStreamSettings else { return [] }
    let enabled = store.canSendInput && store.pendingStreamChange == nil
    let rates = Set([5, 10, 15, 24, 30, 45, 60, settings.maxFps]).sorted()
    let scales = Set([0.25, 0.5, 0.75, 1, settings.scale]).sorted()
    let codecs = store.snapshot.offeredCodecs
    var offered = codecs.map { Item(title: $0.title, change: .codec($0)) }
    if !codecs.contains(settings.codec) {
      offered.append(
        Item(title: settings.codec.title, change: .codec(settings.codec), available: false))
    }
    return [
      Self(
        title: "Frame-rate target", key: "fps",
        items: rates.map { Item(title: "\($0) fps", change: .frameRate($0)) },
        settings: settings, enabled: enabled),
      Self(
        title: "Quality", key: "quality",
        items: [
          Item(title: "Low", change: .quality(.low)),
          Item(title: "Medium", change: .quality(.medium)),
          Item(title: "High", change: .quality(.high)),
        ], settings: settings, enabled: enabled),
      Self(title: "Codec", key: "codec", items: offered, settings: settings, enabled: enabled),
      Self(
        title: "H.264 scale", key: "scale",
        items: scales.map { Item(title: $0.formatted(.percent), change: .scale($0)) },
        settings: settings, enabled: enabled && settings.codec != .jpeg),
    ]
  }
}

extension StreamCodec {
  fileprivate var title: String {
    switch self {
    case .auto: "Automatic"
    case .h264: "H.264"
    case .jpeg: "JPEG"
    }
  }
}

/// A retained inspector for the stream. Statistics are requested only while it's attached.
final class RemoteStreamSettingsView: RemoteStreamSettingsContainer {
  private let store: RemoteBrowserStore
  private let observation = NativeObservation()
  private var inspecting = false
  var done: (() -> Void)?
  private let title = caption("Video Settings")
  private let rateTitle = caption("Delivered rate")
  private let rate = caption("")
  private let message = caption("")
  private let notice = caption("")
  private let hint = caption(
    "The host targets at least 30 fps during user control. Idle pages send fewer frames.")
  private var rows: [(Caption, StreamPicker)] = []
  private var choices: [RemoteStreamOptions] = []
  private struct State: Equatable {
    let choices: [RemoteStreamOptions]
    let rate: String
    let message: String
    let notice: String?
  }

  #if os(macOS)
    private let close = NSButton(title: "Done", target: nil, action: nil)
    override var isFlipped: Bool { true }
  #else
    private let close = UIButton(type: .system)
  #endif

  init(store: RemoteBrowserStore) {
    self.store = store
    super.init(frame: CGRect(x: 0, y: 0, width: 340, height: 354))
    #if os(macOS)
      close.target = self
      close.action = #selector(finish)
      close.bezelStyle = .rounded
      hint.textColor = .secondaryLabelColor
      notice.setAccessibilityIdentifier("remote-browser.video.notice")
      rate.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    #else
      backgroundColor = .systemBackground
      close.setTitle("Done", for: .normal)
      close.addTarget(self, action: #selector(finish), for: .touchUpInside)
      hint.textColor = .secondaryLabel
      notice.accessibilityIdentifier = "remote-browser.video.notice"
      rate.font = .monospacedDigitSystemFont(ofSize: 16, weight: .regular)
    #endif
    title.font = .preferredFont(forTextStyle: .headline)
    hint.font = .preferredFont(forTextStyle: .caption1)
    for child in [title, close, rateTitle, rate, message, hint, notice] as [RemotePlatformView] {
      addSubview(child)
    }
    observation.bind {
      Self.presentation(for: store)
    } update: { [weak self] in
      self?.show($0)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private static func presentation(for store: RemoteBrowserStore) -> State {
    let choices = RemoteStreamOptions.choices(for: store)
    let message: String
    if choices.isEmpty {
      message = "Waiting for the host’s video settings…"
    } else if store.pendingStreamChange != nil {
      message = "Waiting for the host to confirm…"
    } else if !store.canSendInput {
      message = "Only the person controlling this tab can change its video settings."
    } else {
      message = ""
    }
    let rate: String
    if let fps = store.snapshot.stats?.fps, fps.isFinite {
      rate = "\(fps.formatted(.number.precision(.fractionLength(1)))) fps"
    } else {
      rate = "Measuring…"
    }
    return State(choices: choices, rate: rate, message: message, notice: store.notice)
  }

  private func show(_ state: State) {
    if choices != state.choices {
      choices = state.choices
      while rows.count > choices.count {
        let (name, picker) = rows.removeLast()
        name.removeFromSuperview()
        picker.removeFromSuperview()
      }
      for (index, choice) in choices.enumerated() {
        if index == rows.count {
          let label = Self.caption(choice.title)
          let picker = StreamPicker()
          addSubview(label)
          addSubview(picker)
          rows.append((label, picker))
        }
        configure(rows[index].1, choice)
      }
    }
    rateTitle.isHidden = choices.isEmpty
    rate.isHidden = choices.isEmpty
    hint.isHidden = choices.isEmpty
    message.isHidden = state.message.isEmpty
    notice.isHidden = state.notice == nil
    #if os(macOS)
      message.font = .preferredFont(forTextStyle: choices.isEmpty ? .body : .caption1)
      rate.stringValue = state.rate
      message.stringValue = state.message
      notice.stringValue = state.notice ?? ""
      needsLayout = true
    #else
      message.font = .preferredFont(forTextStyle: choices.isEmpty ? .body : .caption1)
      rate.text = state.rate
      message.text = state.message
      notice.text = state.notice
      setNeedsLayout()
    #endif
  }

  private func configure(_ picker: StreamPicker, _ choice: RemoteStreamOptions) {
    let id = "remote-browser.video.\(choice.key)"
    picker.isEnabled = choice.enabled
    #if os(macOS)
      picker.setAccessibilityIdentifier(id)
      picker.setAccessibilityLabel(choice.title)
      let menu = NSMenu()
      menu.autoenablesItems = false
      for item in choice.items {
        let action = menu.addItem(
          withTitle: item.title, action: #selector(changed(_:)), keyEquivalent: "")
        action.isEnabled = item.available
        action.target = self
        action.representedObject = item.change
      }
      picker.menu = menu
      picker.selectItem(at: choice.selected)
    #else
      picker.configuration = .bordered()
      picker.configuration?.title = choice.items[choice.selected].title
      picker.showsMenuAsPrimaryAction = true
      picker.accessibilityIdentifier = id
      picker.accessibilityLabel = choice.title
      picker.menu = UIMenu(
        children: choice.items.enumerated().map { index, item in
          UIAction(
            title: item.title, attributes: item.available ? [] : .disabled,
            state: index == choice.selected ? .on : .off
          ) { [weak store] _ in
            store?.changeStream(item.change)
          }
        })
    #endif
  }

  @objc private func finish() { done?() }

  private func updateVisibility(_ visible: Bool) {
    guard visible != inspecting else { return }
    inspecting = visible
    store.inspectStream(visible)
  }

  #if os(macOS)
    @objc private func changed(_ item: NSMenuItem) {
      guard let change = item.representedObject as? RemoteStreamChange else { return }
      store.changeStream(change)
      for (index, row) in rows.enumerated() where unsafe item.menu === row.1.menu {
        row.1.selectItem(at: choices[index].selected)
      }
    }

    private static func caption(_ text: String) -> Caption {
      NSTextField(wrappingLabelWithString: text)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateVisibility(unsafe window != nil)
    }

    override func layout() {
      super.layout()
      place(in: bounds, step: 32)
    }
  #else
    private static func caption(_ text: String) -> Caption {
      let label = UILabel()
      label.font = .preferredFont(forTextStyle: .body)
      label.adjustsFontForContentSizeCategory = true
      label.text = text
      label.numberOfLines = 0
      return label
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateVisibility(window != nil)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let step = max(46, ceil(title.font.lineHeight + 16))
      place(in: CGRect(origin: .zero, size: bounds.size), step: step)
    }
  #endif

  private func place(in rect: CGRect, step: CGFloat) {
    let left = rect.minX + 16
    let width = max(1, rect.width - 32)
    var top = rect.minY + 12
    let half = floor(width / 2)
    title.frame = CGRect(x: left, y: top, width: max(1, width - 80), height: step)
    close.frame = CGRect(x: left + width - 70, y: top, width: 70, height: step)
    top += step + 6
    for (label, picker) in rows {
      #if os(macOS)
        let height = step
      #else
        let size = CGSize(width: half, height: .greatestFiniteMagnitude)
        let height = max(step, ceil(label.sizeThatFits(size).height) + 8)
      #endif
      label.frame = CGRect(x: left, y: top, width: half, height: height)
      picker.frame = CGRect(x: left + half, y: top + 2, width: half, height: height - 4)
      top += height
    }
    if !rate.isHidden {
      rateTitle.frame = CGRect(x: left, y: top, width: half, height: step)
      rate.frame = CGRect(x: left + half, y: top, width: half, height: step)
      top += step
    }
    for field in [message, hint, notice] where !field.isHidden {
      let area = CGSize(width: width, height: .greatestFiniteMagnitude)
      #if os(macOS)
        let height = ceil(
          field.cell?.cellSize(forBounds: CGRect(origin: .zero, size: area)).height ?? 0)
      #else
        let height = ceil(field.sizeThatFits(area).height)
      #endif
      field.frame = CGRect(x: left, y: top + 6, width: width, height: height)
      top += 6 + height
    }
    #if os(iOS)
      let size = CGSize(width: rect.width, height: ceil(top + 12))
      if size != contentSize { contentSize = size }
    #endif
  }
}
