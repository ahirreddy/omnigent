#if os(iOS)
  import OmnigentUIComponents
  import SwiftUI
  import UIKit

  /// The controls for a visible tiled tab. Resolve other tab titles when the picker opens.
  struct MobilePaneHeader: View {
    let tab: AppTab
    let number: Int
    let store: TabStore
    let session: ServerSession
    let browser: (any BrowserTabHosting)?

    @ScaledMetric(relativeTo: .caption) private var height: CGFloat = 27

    var body: some View {
      let numbers: SideChatNumbers? =
        if case .sideChatSession = tab.content { SideChatNumbers(store.tabs) } else { nil }
      let item = TabAdapter.item(tab, session: session, browser: browser, sideChats: numbers)
      let state = PaneHeaderState(
        id: tab.id, number: number, title: item.displayTitle, symbol: item.kind.systemImage,
        focused: store.selectedID == tab.id, canClose: store.canClose(tab.id))
      PaneHeaderControls(state: state, store: store) { candidate, sideChats in
        TabAdapter.item(candidate, session: session, browser: browser, sideChats: sideChats)
      }
      .frame(height: height)
    }
  }

  struct PaneHeaderState: Equatable {
    let id: String
    let number: Int
    let title: String
    let symbol: String
    let focused: Bool
    let canClose: Bool

    var closeLabel: String {
      canClose ? String(localized: "Close \(title)") : String(localized: "Close pane \(number)")
    }
  }

  struct PaneHeaderControls: UIViewRepresentable {
    let state: PaneHeaderState
    let store: TabStore
    let resolve: (AppTab, SideChatNumbers?) -> TabItemState

    func makeUIView(context: Context) -> PaneHeaderBar { PaneHeaderBar() }

    func updateUIView(_ view: PaneHeaderBar, context: Context) {
      view.show(self)
    }

    func tabActions() -> [UIAction] {
      let numbers = store.splitLayout?.paneNumbers ?? [:]
      let sideChats = SideChatNumbers(store.tabs)
      return store.tabs.map { candidate in
        let item = resolve(candidate, sideChats)
        let title =
          numbers[candidate.id].map { "Pane \($0) · \(item.displayTitle)" } ?? item.displayTitle
        return UIAction(
          title: title, image: UIImage(systemName: item.kind.systemImage),
          state: candidate.id == state.id ? .on : .off
        ) { _ in store.showTab(candidate.id, inPane: state.id) }
      }
    }
  }

  final class PaneHeaderBar: UIView {
    private var controls: PaneHeaderControls?
    private let badge = UILabel()
    private let picker = UIButton(type: .system)
    private let right = UIButton(type: .system)
    private let down = UIButton(type: .system)
    private let hide = UIButton(type: .system)
    private let more = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private let rule = UIView()
    private var visibleButtons: [UIButton] = []

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .secondarySystemBackground
      badge.textAlignment = .center
      badge.adjustsFontForContentSizeCategory = true
      badge.backgroundColor = .quaternarySystemFill
      badge.layer.cornerRadius = 3
      badge.clipsToBounds = true
      badge.isAccessibilityElement = true
      rule.isUserInteractionEnabled = false
      for view in [badge, picker, right, down, hide, more, close, rule] { addSubview(view) }
      picker.showsMenuAsPrimaryAction = true
      picker.contentHorizontalAlignment = .leading
      picker.titleLabel?.lineBreakMode = .byTruncatingTail
      picker.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] completion in
          completion(self?.controls?.tabActions() ?? [])
        }
      ])
      install(right, label: String(localized: "Split Right"), symbol: "rectangle.split.2x1") {
        $0.store.splitPane($0.state.id, axis: .columns)
      }
      install(down, label: String(localized: "Split Down"), symbol: "rectangle.split.1x2") {
        $0.store.splitPane($0.state.id, axis: .rows)
      }
      install(hide, label: String(localized: "Hide Pane"), symbol: "minus.square") {
        $0.store.hidePane($0.state.id)
      }
      install(close, label: String(localized: "Close Pane"), symbol: "xmark") {
        $0.store.requestClosePane($0.state.id)
      }
      more.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
      more.accessibilityLabel = String(localized: "Pane Actions")
      more.showsMenuAsPrimaryAction = true
      updateFonts()
      let traits = [UITraitPreferredContentSizeCategory.self]
      registerForTraitChanges(traits) { (view: Self, _) in
        view.updateFonts()
        view.setNeedsLayout()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func install(
      _ button: UIButton, label: String, symbol: String,
      action: @escaping (PaneHeaderControls) -> Void
    ) {
      button.setImage(UIImage(systemName: symbol), for: .normal)
      button.accessibilityLabel = label
      button.addAction(
        UIAction(title: label, image: UIImage(systemName: symbol)) { [weak self] _ in
          if let controls = self?.controls { action(controls) }
        }, for: .primaryActionTriggered)
    }

    private func updateFonts() {
      let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      badge.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold)
      picker.titleLabel?.font = .preferredFont(
        forTextStyle: .subheadline, compatibleWith: traitCollection)
      let symbols = UIImage.SymbolConfiguration(font: font)
      for button in [picker, right, down, hide, more, close] {
        button.setPreferredSymbolConfiguration(symbols, forImageIn: .normal)
      }
    }

    func show(_ next: PaneHeaderControls) {
      let previous = controls?.state
      controls = next
      let state = next.state
      guard state != previous else { return }
      if previous?.id != state.id || previous?.canClose != state.canClose {
        let available = state.canClose ? [right, down, hide] : [right, down]
        let commands = available.map { button in
          let action: UIActionHandler = { [weak button] _ in
            button?.sendActions(for: .primaryActionTriggered)
          }
          return UIAction(
            title: button.accessibilityLabel ?? "", image: button.image(for: .normal),
            handler: action)
        }
        more.menu = UIMenu(children: commands)
        picker.accessibilityIdentifier = "workspace-pane-tab-\(state.id)"
        more.accessibilityIdentifier = "workspace-pane-actions-\(state.id)"
        hide.accessibilityIdentifier = "workspace-pane-hide-\(state.id)"
        close.accessibilityIdentifier = "workspace-pane-close-\(state.id)"
      }
      if previous?.focused != state.focused {
        rule.backgroundColor = state.focused ? tintColor : .separator
        if state.focused {
          picker.accessibilityTraits.insert(.selected)
        } else {
          picker.accessibilityTraits.remove(.selected)
        }
      }
      if previous?.title != state.title { picker.setTitle(" \(state.title)", for: .normal) }
      if previous?.symbol != state.symbol {
        picker.setImage(UIImage(systemName: state.symbol), for: .normal)
      }
      picker.accessibilityLabel = String(localized: "Pane \(state.number), \(state.title)")
      picker.accessibilityHint = String(localized: "Choose a tab for pane \(state.number)")
      badge.text = String(state.number)
      badge.accessibilityLabel = String(localized: "Pane \(state.number)")
      more.accessibilityHint = String(localized: "Actions for pane \(state.number)")
      close.accessibilityLabel = state.closeLabel
      close.accessibilityHint =
        state.canClose ? nil : String(localized: "Close this pane and keep the session tab open")
      hide.accessibilityHint = String(localized: "Hide pane \(state.number) and keep its tab open")
      setNeedsLayout()
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      if controls?.state.focused == true { rule.backgroundColor = tintColor }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let state = controls?.state else { return }
      let collapsed =
        bounds.width < 280 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      let buttons =
        collapsed
        ? [more, close] : (state.canClose ? [right, down, hide, close] : [right, down, close])
      if buttons != visibleButtons {
        visibleButtons = buttons
        for button in [right, down, hide, more, close] {
          button.isHidden = !buttons.contains(button)
        }
        accessibilityElements = [badge, picker] + buttons
      }
      let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let width = max(0, bounds.width - 16)
      let buttonWidth = min(max(27, bounds.height), width / CGFloat(buttons.count + 1))
      let badgeWidth = min(max(14, badge.intrinsicContentSize.width + 6), width / 5)
      let badgeHeight = min(bounds.height, max(15, badge.intrinsicContentSize.height))
      func frame(_ left: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: isRightToLeft ? bounds.width - left - width : left, y: top, width: width,
          height: height)
      }
      badge.frame = frame(8, (bounds.height - badgeHeight) / 2, badgeWidth, badgeHeight)
      let actionStart = 8 + width - CGFloat(buttons.count) * buttonWidth
      let pickerStart = 8 + badgeWidth + 4
      picker.frame = frame(pickerStart, 0, max(0, actionStart - pickerStart), bounds.height)
      for (index, button) in buttons.enumerated() {
        button.frame = frame(
          actionStart + CGFloat(index) * buttonWidth, 0, buttonWidth, bounds.height)
      }
      rule.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }
  }
#endif
