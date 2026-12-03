import SwiftUI

#if os(macOS)
  import AppKit
  typealias LinkedRequestBaseView = NSView
  private typealias RequestTextLabel = NSTextField
#else
  import UIKit
  typealias LinkedRequestBaseView = UIView
  private typealias RequestTextLabel = UILabel
#endif

/// Reused native labels fit narrow inspectors and larger type without reserving the badge width.
final class LinkedPullRequestFace: LinkedRequestBaseView {
  #if os(macOS)
    private let stack = NSStackView()
  #else
    private let stack = UIStackView()
  #endif
  private let title = label()
  private let metadata = label()
  private let detail = label()
  private let badges = label()
  private var request: PullRequestSummary?
  private var badgeValues: [LinkedPullRequestBadge] = []
  private var currentStyle: Appearance?
  private(set) var spoken = ""
  private(set) var hints = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      stack.orientation = .vertical
      stack.alignment = .leading
      title.maximumNumberOfLines = 2
      setAccessibilityElement(false)
    #else
      stack.axis = .vertical
      stack.alignment = .fill
      title.numberOfLines = 2
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
    #endif
    stack.spacing = Theme.Spacing.extraSmall
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    for row in [title, metadata, detail, badges] {
      stack.addArrangedSubview(row)
      #if os(macOS)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      #endif
    }
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private static func label() -> RequestTextLabel {
    #if os(macOS)
      let view = NSTextField(wrappingLabelWithString: "")
      view.setAccessibilityElement(false)
    #else
      let view = UILabel()
      view.numberOfLines = 0
    #endif
    return view
  }

  #if os(macOS)
    @objc var drawnText: String {
      [title, metadata, detail, badges].filter { !$0.isHidden }.map(\.stringValue).joined(
        separator: "\n")
    }

    func measure(width: CGFloat) {
      guard title.preferredMaxLayoutWidth != width else { return }
      for row in [title, metadata, detail, badges] { row.preferredMaxLayoutWidth = width }
    }
  #endif

  /// Rebind the cell only when its display or environment changed.
  func show(
    _ request: PullRequestSummary, extras: PullRequestRowExtras?, appearance: Appearance, now: Date
  ) {
    let values = LinkedPullRequestBadge.badges(extras, now: now)
    guard self.request != request || values != badgeValues || currentStyle != appearance else {
      return
    }
    self.request = request
    currentStyle = appearance
    badgeValues = values
    set(title, appearance.text(request.title, caption: false))
    let status = appearance.fragment(
      request.status.title, symbol: PullRequestStatusIcon.symbol(request.status),
      color: PullRequestStatusIcon.color(request.status))
    let repository = "\(request.repo) \(request.numberLabel)"
    status.append(appearance.text("   \(repository)"))
    set(metadata, status)
    set(detail, appearance.text(request.detail ?? ""))
    let badgesText = NSMutableAttributedString(string: "")
    for value in values {
      if badgesText.length > 0 { badgesText.append(appearance.text("   ")) }
      badgesText.append(appearance.fragment(value.text, symbol: value.symbol, color: value.color))
    }
    set(badges, badgesText)
    let parts = [request.title, request.status.title, repository, request.detail ?? ""]
    spoken = (parts + values.map { $0.spoken ?? $0.text }).filter { !$0.isEmpty }.joined(
      separator: ", ")
    hints = values.compactMap(\.help).joined(separator: "\n")
    #if os(macOS)
      badges.toolTip = hints.isEmpty ? nil : hints
      badges.setAccessibilityIdentifier(extras?.offline == nil ? nil : "pr-row-offline")
    #else
      badges.accessibilityIdentifier = extras?.offline == nil ? nil : "pr-row-offline"
    #endif
  }

  private func set(_ label: RequestTextLabel, _ value: NSAttributedString) {
    #if os(macOS)
      label.attributedStringValue = value
    #else
      label.attributedText = value
    #endif
    label.isHidden = value.length == 0
  }
}

extension LinkedPullRequestFace {
  struct Appearance: Equatable {
    let titleFont: PlatformFont
    let captionFont: PlatformFont
    let primary: PlatformColor
    let secondary: PlatformColor
    private let colors: [ThemeColor: PlatformColor]

    init(_ environment: EnvironmentValues) {
      #if os(macOS)
        titleFont = .preferredFont(forTextStyle: .body)
        captionFont = .preferredFont(forTextStyle: .caption1)
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
        titleFont = .preferredFont(forTextStyle: .body, compatibleWith: traits)
        captionFont = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      #endif
      primary = PlatformColor(ThemeColor.primary.resolve(in: environment))
      secondary = PlatformColor(Theme.secondary.resolve(in: environment))
      let tones: [ThemeColor] = [.secondary, .prGreen, .prRed, .prAmber, .prPurple]
      colors = Dictionary(
        uniqueKeysWithValues: tones.map { ($0, PlatformColor($0.resolve(in: environment))) })
    }

    func tint(_ status: PullRequestSummary.Status) -> PlatformColor {
      colors[PullRequestStatusIcon.color(status)] ?? secondary
    }

    func text(_ value: String, caption: Bool = true) -> NSAttributedString {
      NSAttributedString(
        string: value,
        attributes: [
          .font: caption ? captionFont : titleFont, .foregroundColor: caption ? secondary : primary,
        ])
    }

    func fragment(_ value: String, symbol: String?, color: ThemeColor) -> NSMutableAttributedString
    {
      let tone = colors[color] ?? secondary
      let result = NSMutableAttributedString(string: "")
      if let symbol {
        let attachment = NSTextAttachment()
        #if os(macOS)
          attachment.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [tone]))
        #else
          attachment.image = UIImage(systemName: symbol)?.withTintColor(
            tone, renderingMode: .alwaysOriginal)
        #endif
        attachment.bounds = CGRect(
          x: 0, y: -1, width: captionFont.pointSize, height: captionFont.pointSize)
        result.append(NSAttributedString(attachment: attachment))
        result.append(text(" "))
      }
      result.append(
        NSAttributedString(string: value, attributes: [.font: captionFont, .foregroundColor: tone]))
      return result
    }
  }
}
