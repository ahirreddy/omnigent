public import AppKit
public import OmnigentPlatform

/// Standalone Settings, with a category selector above the current pane.
public final class SettingsTabWindow: NativeLayoutView {
  private let tabs: [SettingsTabItem]
  private let selection: NativeValue<String>?
  private let selector: NSSegmentedControl
  private let observation = NativeObservation()
  private let context: NativeViewContext
  private var selectedIndex: Int?
  private var pane: NSView?

  static let formWidth: CGFloat = 580
  static let formHeight: CGFloat = 680

  init(tabs: [SettingsTabItem], selection: NativeValue<String>?, in context: NativeViewContext) {
    self.tabs = tabs
    self.selection = selection
    self.context = context
    selector = NSSegmentedControl(
      labels: tabs.map(\.title), trackingMode: .selectOne,
      target: nil, action: nil)
    super.init(frame: .zero)
    selector.segmentDistribution = .fillEqually
    selector.target = self
    selector.action = #selector(selected)
    for (index, tab) in tabs.enumerated() {
      selector.setImage(
        NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: nil), forSegment: index
      )
    }
    addSubview(selector)
    observation.bind {
      selection?.value
    } update: { [weak self] value in
      self?.show(tabs.firstIndex(where: { $0.id == value }) ?? 0)
    }
  }

  @objc private func selected() {
    let index = selector.selectedSegment
    guard tabs.indices.contains(index) else { return }
    selection?.value = tabs[index].id
    show(index)
  }

  private func show(_ index: Int) {
    guard tabs.indices.contains(index), selectedIndex != index else { return }
    selectedIndex = index
    selector.selectedSegment = index
    pane?.removeFromSuperview()
    let view = tabs[index].makeView(in: context)
    addSubview(view)
    pane = view
    needsLayout = true
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: limit.width ?? max(Self.formWidth, selector.fittingSize.width + 32),
      height: limit.height ?? Self.formHeight)
  }

  public override func arrange(in rect: CGRect) {
    let width = min(max(0, rect.width - 24), selector.fittingSize.width)
    selector.place(
      in: CGRect(
        x: (rect.width - width) / 2, y: 12, width: width,
        height: selector.fittingSize.height))
    guard let selectedIndex else { return }
    let available = tabs[selectedIndex].isWide ? rect.width : min(rect.width, Self.formWidth)
    let top = selector.frame.maxY + 8
    pane?.place(
      in: CGRect(
        x: (rect.width - available) / 2, y: top, width: available,
        height: max(0, rect.height - top)))
  }
}
