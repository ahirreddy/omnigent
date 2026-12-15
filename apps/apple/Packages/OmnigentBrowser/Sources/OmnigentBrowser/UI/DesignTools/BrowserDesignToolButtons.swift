import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class BrowserDesignToolButtons: NativeLayoutView {
  private let observation = NativeObservation()
  private let buttons: [BrowserButton]

  init(tools: BrowserDesignTools) {
    buttons = BrowserDesignTool.allCases.map { tool in
      let button = BrowserButton(
        tool.title, icon: tool.systemImage,
        identifier: "browser.design.\(tool.rawValue)", style: .plain
      ) { tools.toggle(tool) }
      #if os(macOS)
        button.toolTip = tool.help
        button.setButtonType(.pushOnPushOff)
      #else
        button.accessibilityHint = tool.help
      #endif
      return button
    }
    super.init(frame: .zero)
    for button in buttons { addSubview(button) }
    observation.bind {
      tools.tool
    } update: { [weak self] selected in
      guard let self else { return }
      for (button, tool) in zip(buttons, BrowserDesignTool.allCases) {
        #if os(macOS)
          button.state = selected == tool ? .on : .off
          button.contentTintColor = selected == tool ? .controlAccentColor : .labelColor
        #else
          button.isSelected = selected == tool
          button.configuration?.baseForegroundColor = selected == tool ? .tintColor : .label
        #endif
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    let width = rect.width / CGFloat(max(1, buttons.count))
    for (index, button) in buttons.enumerated() {
      let slot = isLayoutRightToLeft ? buttons.count - index - 1 : index
      button.frame = CGRect(x: CGFloat(slot) * width, y: 0, width: width, height: rect.height)
    }
  }
}

extension BrowserDesignTool {
  /// The toolbar button's tooltip.
  var help: String {
    switch self {
    case .annotate: "Annotate: pick an element on the page and say what should change"
    case .draw: "Draw: mark up the page and send a screenshot to the agent"
    }
  }
}
