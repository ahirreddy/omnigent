import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias SettingsSwitchBase = NSView
  typealias SettingsToggle = NSSwitch
#else
  import UIKit
  typealias SettingsSwitchBase = UIView
  typealias SettingsToggle = UISwitch
#endif

struct SettingsSwitchRow {
  let title: LocalizedStringResource
  let detail: LocalizedStringResource
  let identifier: String
  @NativeValue var isOn: Bool

  func makeView(in context: NativeViewContext = .init()) -> SettingsSwitchView {
    let view = SettingsSwitchView(frame: .zero)
    view.apply(self, in: context)
    return view
  }
}

final class SettingsSwitchView: SettingsSwitchBase, NativeMeasuring {
  func preferredSize(in limit: ControlSizeLimit) -> CGSize { size(at: limit.width) }
  override var intrinsicContentSize: CGSize { size(at: bounds.width > 0 ? bounds.width : nil) }

  let toggle = SettingsToggle(frame: .zero)
  private var row: SettingsSwitchRow?
  private var text = NSAttributedString(string: "")
  private var style: TextStyle?
  private var measurement: (width: CGFloat, height: CGFloat)?
  #if os(macOS)
    private var reveal: AppKitSettingsRow?
    private var highlight: NSColor?
    override var isFlipped: Bool { true }
    @objc var drawnText: String { text.string }
  #endif

  private struct TextStyle: Equatable {
    let title: String
    let detail: String
    let bodyFont: PlatformFont
    let detailFont: PlatformFont
    let primary: PlatformColor
    let secondary: PlatformColor
    let rtl: Bool

    init(_ row: SettingsSwitchRow, in environment: NativeViewContext) {
      var titleResource = row.title
      var detailResource = row.detail
      titleResource.locale = environment.locale
      detailResource.locale = environment.locale
      title = String(localized: titleResource)
      detail = String(localized: detailResource)
      let body = environment.font(.body)
      let caption = environment.font(.subheadline)
      bodyFont =
        environment.legibilityWeight == .bold
        ? .systemFont(ofSize: body.pointSize, weight: .semibold) : body
      detailFont =
        environment.legibilityWeight == .bold
        ? .systemFont(ofSize: caption.pointSize, weight: .semibold) : caption
      primary = .primaryText
      secondary = .secondaryText
      rtl = environment.layoutDirection == .rightToLeft
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(toggle)
    #if os(macOS)
      toggle.target = self
      toggle.action = #selector(changed)
      setAccessibilityChildren([toggle])
    #else
      isOpaque = false
      contentMode = .redraw
      accessibilityElements = [toggle]
      toggle.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
  }

  required init?(coder: NSCoder) { nil }

  func apply(_ row: SettingsSwitchRow, in environment: NativeViewContext) {
    if self.row?.identifier != row.identifier {
      #if os(macOS)
        toggle.setAccessibilityIdentifier(row.identifier)
        reveal = AppKitSettingsRow(row.identifier, row: self, control: toggle)
      #else
        toggle.accessibilityIdentifier = row.identifier
      #endif
    }
    self.row = row
    toggle.isEnabled = environment.isEnabled
    #if os(macOS)
      if (toggle.state == .on) != row.isOn { toggle.state = row.isOn ? .on : .off }
      let fill = reveal?.update(in: environment)
      if highlight != fill {
        highlight = fill
        needsDisplay = true
      }
    #else
      if toggle.isOn != row.isOn { toggle.setOn(row.isOn, animated: false) }
    #endif
    updateText(TextStyle(row, in: environment))
  }

  private func updateText(_ next: TextStyle) {
    guard style != next else { return }
    style = next
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = next.rtl ? .right : .left
    paragraph.lineBreakMode = .byWordWrapping
    let label = NSMutableAttributedString(
      string: next.detail.isEmpty ? next.title : next.title + "\n",
      attributes: [
        .font: next.bodyFont, .foregroundColor: next.primary, .paragraphStyle: paragraph,
      ])
    label.append(
      NSAttributedString(
        string: next.detail,
        attributes: [
          .font: next.detailFont, .foregroundColor: next.secondary, .paragraphStyle: paragraph,
        ]))
    text = label
    measurement = nil
    invalidateIntrinsicContentSize()
    #if os(macOS)
      toggle.setAccessibilityLabel(next.title)
      toggle.setAccessibilityHelp(next.detail)
      needsDisplay = true
      needsLayout = true
    #else
      toggle.accessibilityLabel = next.title
      toggle.accessibilityHint = next.detail
      setNeedsDisplay()
      setNeedsLayout()
    #endif
  }

  @objc private func changed() {
    #if os(macOS)
      row?.isOn = toggle.state == .on
    #else
      row?.isOn = toggle.isOn
    #endif
  }

  private var switchSize: CGSize {
    #if os(macOS)
      toggle.intrinsicContentSize
    #else
      toggle.sizeThatFits(.zero)
    #endif
  }
  private var switchSpace: CGFloat { switchSize.width + 12 }

  private func textHeight(at width: CGFloat) -> CGFloat {
    if let measurement, measurement.width == width { return measurement.height }
    let limit = CGSize(width: max(1, width - switchSpace), height: .greatestFiniteMagnitude)
    let height = ceil(
      text.boundingRect(
        with: limit,
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
      ).height)
    measurement = (width, height)
    return height
  }

  func size(at proposal: CGFloat?) -> CGSize {
    let width =
      proposal.flatMap { $0.isFinite ? max(0, $0) : nil }
      ?? ceil(text.size().width) + switchSpace
    #if os(macOS)
      let minimum = switchSize.height
    #else
      let minimum = max(44, switchSize.height)
    #endif
    return CGSize(width: width, height: max(minimum, textHeight(at: width)))
  }

  private func placeSwitch() {
    let size = switchSize
    let originX = style?.rtl == true ? 0 : max(0, bounds.width - size.width)
    let frame = CGRect(
      origin: CGPoint(x: originX, y: floor((bounds.height - size.height) / 2)), size: size)
    if toggle.frame != frame { toggle.frame = frame }
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      placeSwitch()
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reveal?.revealIfMounted()
    }
    override func mouseUp(with event: NSEvent) {
      if toggle.isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
        toggle.performClick(nil)
      }
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      placeSwitch()
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
      super.touchesEnded(touches, with: event)
      if toggle.isEnabled, let touch = touches.first, bounds.contains(touch.location(in: self)) {
        toggle.setOn(!toggle.isOn, animated: true)
        toggle.sendActions(for: .valueChanged)
      }
    }
  #endif

  override func draw(_ rect: CGRect) {
    #if os(macOS)
      if let highlight {
        highlight.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
    #endif
    let height = textHeight(at: bounds.width)
    let frame = CGRect(
      x: style?.rtl == true ? switchSpace : 0, y: floor((bounds.height - height) / 2),
      width: max(0, bounds.width - switchSpace), height: height)
    text.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
  }
}
