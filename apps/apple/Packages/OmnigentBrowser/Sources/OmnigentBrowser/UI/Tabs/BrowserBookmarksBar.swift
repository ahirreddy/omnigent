import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A folder is a native pull-down menu. A link opens here or has a menu for other actions.
final class BrowserBookmarksBar: NativeLayoutView {
  private let row = NativeStack(
    .horizontal, spacing: 2, insets: ContentInsets(horizontal: 8, vertical: 0))
  private lazy var scroll = NativeScrollPane(content: row, axis: .horizontal)
  private let observation = NativeObservation()
  private let open: (URL, Bool) -> Void
  private let store: BrowserBookmarkStore
  private let report: (BrowserError) -> Void

  init(
    store: BrowserBookmarkStore, open: @escaping (URL, Bool) -> Void,
    report: @escaping (BrowserError) -> Void
  ) {
    self.open = open
    self.store = store
    self.report = report
    super.init(frame: .zero)
    identify("browser.bookmarksBar")
    #if os(macOS)
      scroll.scrollView.hasHorizontalScroller = false
    #else
      scroll.scrollView.showsHorizontalScrollIndicator = false
    #endif
    addSubview(scroll)
    observation.bind {
      store.bar.children ?? []
    } update: { [weak self] in
      self?.render($0)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      let height: CGFloat = 26
    #else
      let height: CGFloat = 44
    #endif
    return CGSize(width: limit.width ?? row.intrinsicContentSize.width, height: height)
  }

  private func render(_ items: [BrowserBookmark]) {
    row.reset()
    for item in items {
      if let children = item.children {
        let folder = BrowserPopupButton(item.title, symbol: "folder")
        folder.setGroups([menuItems(children)])
        #if os(macOS)
          folder.imagePosition = .imageLeading
          folder.font = .preferredFont(forTextStyle: .callout)
        #else
          folder.configuration?.title = item.title
          folder.configuration?.imagePadding = 4
          folder.configuration?.titleLineBreakMode = .byTruncatingTail
        #endif
        row.append(folder, fixed: min(180, ceil(folder.intrinsicContentSize.width) + 8))
      } else if let url = item.url {
        let button = link(item, url: url)
        row.append(button, fixed: min(168, ceil(button.intrinsicContentSize.width) + 8))
      }
    }
  }

  private func link(_ item: BrowserBookmark, url: URL) -> BrowserButton {
    let button = BrowserButton(item.title, style: .plain) { [open] in open(url, false) }
    let actions = [
      BrowserMenus.action("Open in New Tab") { [open] in open(url, true) },
      BrowserMenus.action("Delete", destructive: true) { [store, report] in
        do throws(BrowserError) { try store.remove(id: item.id) } catch { report(error) }
      },
    ]
    #if os(macOS)
      let menu = NSMenu()
      for action in actions { menu.addItem(action) }
      button.menu = menu
      button.toolTip = url.absoluteString
      button.font = .preferredFont(forTextStyle: .callout)
      button.cell?.lineBreakMode = .byTruncatingTail
    #else
      button.menu = UIMenu(children: actions)
      button.accessibilityHint = url.absoluteString
      button.configuration?.titleLineBreakMode = .byTruncatingTail
    #endif
    return button
  }

  private func menuItems(_ items: [BrowserBookmark]) -> [BrowserMenuElement] {
    items.compactMap { item in
      if let children = item.children {
        return BrowserMenus.submenu(item.title, items: menuItems(children))
      }
      guard let url = item.url else { return nil }
      return BrowserMenus.action(item.title) { [open] in open(url, false) }
    }
  }
}
