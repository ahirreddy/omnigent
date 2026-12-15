import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The secondary controls share the primary action group's native layout and responder chain.
final class ComposerEditorActionViews {
  private let dictate = ComposerEditorButtonView(frame: .zero)
  private let expand = ComposerEditorButtonView(frame: .zero)
  #if os(macOS)
    private let chord = NSTextField(labelWithString: "")
  #else
    private let chord = UILabel()
  #endif
  struct Metrics: Equatable {
    var chord = CGSize.zero
    var dictate = CGSize.zero
    var expand = CGSize.zero
    var beforeSend = false
    var spacing: CGFloat = 0

    var reservedWidth: CGFloat {
      func occupied(_ size: CGSize) -> CGFloat { size.width > 0 ? spacing + size.width : 0 }
      return occupied(chord) + occupied(dictate) + occupied(expand)
    }

    var height: CGFloat { max(chord.height, dictate.height, expand.height) }
  }

  private(set) var metrics = Metrics()

  init(in parent: ComposerActionGroupBase) {
    parent.addSubview(chord)
    parent.addSubview(dictate)
    parent.addSubview(expand)
    #if os(macOS)
      chord.textColor = .secondaryLabelColor
      chord.font = .preferredFont(forTextStyle: .callout)
      chord.setAccessibilityElement(false)
      chord.cell?.setAccessibilityElement(false)
      chord.setAccessibilityIdentifier("composer-send-chord")
    #else
      chord.textColor = .secondaryLabel
      chord.font = .preferredFont(forTextStyle: .callout)
      chord.adjustsFontForContentSizeCategory = true
      chord.isAccessibilityElement = false
      chord.accessibilityIdentifier = "composer-send-chord"
    #endif
  }

  func remove() {
    for control in [chord, dictate, expand] { control.removeFromSuperview() }
  }

  func update(_ controls: ComposerEditorActions, environment: NativeViewContext) {
    if let command = controls.dictate {
      var enabled = environment
      enabled.isEnabled = environment.isEnabled && controls.dictateEnabled
      dictate.update(command, environment: enabled)
    }
    if dictate.isHidden != (controls.dictate == nil) { dictate.isHidden = controls.dictate == nil }
    if let command = controls.expand { expand.update(command, environment: environment) }
    #if os(macOS)
      let hideExpand = controls.expand == nil
    #else
      let hideExpand = controls.expand?.shortcutOnly != false
    #endif
    if expand.isHidden != hideExpand { expand.isHidden = hideExpand }
    let hideChord = controls.sendChord == nil
    if chord.isHidden != hideChord { chord.isHidden = hideChord }
    if let sendChord = controls.sendChord {
      let title = sendChord.title
      #if os(macOS)
        if chord.stringValue != title {
          chord.stringValue = title
          chord.toolTip = sendChord.help
        }
      #else
        if chord.text != title { chord.text = title }
      #endif
    }
    metrics = Metrics(
      chord: chord.isHidden ? .zero : chord.intrinsicContentSize,
      dictate: dictate.isHidden ? .zero : dictate.intrinsicContentSize,
      expand: expand.isHidden ? .zero : expand.intrinsicContentSize,
      beforeSend: controls.beforeSend, spacing: controls.spacing)
  }

  func placeChord(_ frame: (CGSize, CGFloat) -> CGRect) {
    if metrics.chord.width > 0 { chord.frame = frame(metrics.chord, metrics.spacing) }
  }

  func placeButtons(_ frame: (CGSize, CGFloat) -> CGRect) {
    for (button, size) in [(dictate, metrics.dictate), (expand, metrics.expand)] {
      button.frame = size.width == 0 ? .zero : frame(size, metrics.spacing)
    }
  }
}
