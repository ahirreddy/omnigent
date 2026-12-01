#if os(macOS)
  import AppKit

  typealias CompletionPlatformView = NSView
#else
  import UIKit

  typealias CompletionPlatformView = UIView
#endif

/// Item indices also address native rows. A section label belongs to its first item.
struct ComposerCompletionRows {
  typealias Item = ComposerCompletions.Item

  let items: [Item]
  let highlighted: Int?
  let titleSize: CGFloat
  let detailSize: CGFloat
  let attachFolder: ((Item) -> Void)?
  let pick: (Item) -> Void

  var buttonHeight: CGFloat {
    #if os(macOS)
      max(24, ceil(titleSize * 1.4) + 8)
    #else
      max(44, ceil(titleSize * 1.4) + 8)
    #endif
  }

  func sectionHeight(at index: Int) -> CGFloat {
    guard items[index].section != nil else { return 0 }
    return ceil(detailSize * 1.4) + 2 + (index == 0 ? 0 : 8)
  }

  func height(upTo limit: CGFloat) -> CGFloat {
    var height: CGFloat = 0
    for index in items.indices {
      height += buttonHeight + sectionHeight(at: index)
      if height >= limit { return limit }
    }
    return height
  }

  func needsReload(after previous: Self?) -> Bool {
    guard let previous else { return true }
    return titleSize != previous.titleSize || detailSize != previous.detailSize
      || (attachFolder == nil) != (previous.attachFolder == nil) || items != previous.items
  }

  func activate(_ index: Int, attach: Bool) {
    guard items.indices.contains(index) else { return }
    let item = items[index]
    if attach {
      if item.isFolder { attachFolder?(item) }
    } else {
      pick(item)
    }
  }
}

struct CompletionCellLayout {
  let labels: CompletionPlatformView
  let symbol: CompletionPlatformView
  let primary: CompletionPlatformView
  let heading: CompletionPlatformView
  let actions: CompletionPlatformView

  func install(in parent: CompletionPlatformView, height: NSLayoutConstraint) {
    for view in [labels, actions, heading] {
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    NSLayoutConstraint.activate([
      symbol.widthAnchor.constraint(equalToConstant: 16),
      labels.leadingAnchor.constraint(equalTo: primary.leadingAnchor),
      labels.trailingAnchor.constraint(lessThanOrEqualTo: primary.trailingAnchor),
      labels.centerYAnchor.constraint(equalTo: primary.centerYAnchor),
      height,
      actions.leadingAnchor.constraint(
        equalTo: parent.leadingAnchor, constant: Theme.Spacing.medium),
      actions.trailingAnchor.constraint(
        equalTo: parent.trailingAnchor, constant: -Theme.Spacing.medium),
      actions.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
      heading.leadingAnchor.constraint(equalTo: actions.leadingAnchor),
      heading.trailingAnchor.constraint(lessThanOrEqualTo: actions.trailingAnchor),
      heading.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -Theme.Spacing.tiny),
    ])
  }
}
