import SwiftUI

#if os(macOS)
  import AppKit
  typealias PlanChecklistViewBase = NSView
  typealias PlanSymbol = NSImage
#else
  import UIKit
  typealias PlanChecklistViewBase = UIView
  typealias PlanSymbol = UIImage
#endif

extension SectionReading.TodoState {
  var accessibilityValue: String {
    switch self {
    case .completed: String(localized: "Done")
    case .inProgress: String(localized: "In progress")
    case .pending: String(localized: "Not started")
    }
  }

  var symbolName: String {
    switch self {
    case .completed: "checkmark.circle.fill"
    case .inProgress: "circle.dotted.circle"
    case .pending: "circle"
    }
  }
}

struct PlanChecklistStyle: Equatable {
  let font: PlatformFont
  let activeFont: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let tertiary: PlatformColor
  let completed: PlatformColor
  let rtl: Bool

  init(_ environment: EnvironmentValues) {
    #if os(macOS)
      let size = NSFont.preferredFont(forTextStyle: .callout).pointSize
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
      let size = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
    #endif
    let bold = environment.legibilityWeight == .bold
    font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    activeFont = .systemFont(ofSize: size, weight: bold ? .bold : .medium)
    primary = PlatformColor(Color(Color.primary.resolve(in: environment)))
    secondary = PlatformColor(Color(Color.secondary.resolve(in: environment)))
    tertiary = MessageTextPlatform.labelColors(isDark: environment.colorScheme == .dark).tertiary
    completed = PlatformColor(Theme.running.resolve(in: environment))
    rtl = environment.layoutDirection == .rightToLeft
  }
}

struct PlanStepAppearance {
  let attributes: [NSAttributedString.Key: Any]
  let symbol: PlanSymbol?
  let symbolWidth: CGFloat
  let rtl: Bool
  let accessibilityValue: String

  init(_ state: SectionReading.TodoState, style: PlanChecklistStyle) {
    let completed = state == .completed
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = style.rtl ? .right : .left
    var attributes: [NSAttributedString.Key: Any] = [
      .font: state == .inProgress ? style.activeFont : style.font,
      .foregroundColor: completed ? style.secondary : style.primary, .paragraphStyle: paragraph,
    ]
    if completed { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    self.attributes = attributes
    rtl = style.rtl
    symbolWidth = ceil(style.font.pointSize)
    accessibilityValue = state.accessibilityValue
    let tint =
      completed ? style.completed : (state == .pending ? style.tertiary : style.primary)
    #if os(macOS)
      symbol = NSImage(systemSymbolName: state.symbolName, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [tint]))
    #else
      symbol = UIImage(systemName: state.symbolName)?.withTintColor(
        tint, renderingMode: .alwaysOriginal)
    #endif
  }
}

final class PlanChecklistStep: PlanChecklistViewBase {
  private var title = NSAttributedString(string: "")
  private var stepAppearance: PlanStepAppearance?
  private var measuredWidth: CGFloat?
  private var measuredHeight: CGFloat = 0
  private var naturalSize: CGSize?

  func configure(_ todo: SectionReading.Todo, appearance: PlanStepAppearance) {
    stepAppearance = appearance
    title = NSAttributedString(string: todo.text, attributes: appearance.attributes)
    measuredWidth = nil
    naturalSize = nil
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityLabel(todo.text)
      setAccessibilityValue(appearance.accessibilityValue)
      needsDisplay = true
    #else
      isOpaque = false
      contentMode = .redraw
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      accessibilityLabel = todo.text
      accessibilityValue = appearance.accessibilityValue
      setNeedsDisplay()
    #endif
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    @objc var drawnText: String { title.string }
  #endif

  private var symbolWidth: CGFloat { stepAppearance?.symbolWidth ?? 0 }
  private var textStart: CGFloat { symbolWidth + Theme.Spacing.small }
  var idealWidth: CGFloat {
    if naturalSize == nil { naturalSize = title.size() }
    return textStart + ceil(naturalSize?.width ?? 0)
  }

  func height(at width: CGFloat) -> CGFloat {
    if measuredWidth != width {
      let size = CGSize(width: max(1, width - textStart), height: .greatestFiniteMagnitude)
      let bounds = title.boundingRect(
        with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      measuredHeight = max(symbolWidth + 1, ceil(bounds.height))
      measuredWidth = width
    }
    return measuredHeight
  }

  override func draw(_ rect: CGRect) {
    guard let appearance = stepAppearance else { return }
    let width = bounds.width
    let symbolFrame = CGRect(
      x: appearance.rtl ? width - symbolWidth : 0, y: 1, width: symbolWidth, height: symbolWidth)
    appearance.symbol?.draw(in: symbolFrame)
    let textFrame = CGRect(
      x: appearance.rtl ? 0 : textStart, y: 0, width: max(0, width - textStart),
      height: bounds.height)
    title.draw(with: textFrame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
  }
}
