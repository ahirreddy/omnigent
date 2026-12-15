import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The tab's overflow menu is separate from the active window's Browser menu.
final class BrowserPageMenu: NativeLayoutView {
  private let model: BrowserTabModel
  private let environment: BrowserEnvironment
  private let sheet: (BrowserTabSheet) -> Void
  private let popup = BrowserPopupButton(
    "More", symbol: "ellipsis.circle", identifier: "browser.tabMenu")
  private let observation = NativeObservation()

  init(
    model: BrowserTabModel, environment: BrowserEnvironment,
    sheet: @escaping (BrowserTabSheet) -> Void
  ) {
    self.model = model
    self.environment = environment
    self.sheet = sheet
    super.init(frame: .zero)
    addSubview(popup)
    observation.observe { [weak self] in self?.update() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func update() {
    var groups = [bookmarks()]
    #if os(iOS)
      if model.offersDesignTools {
        let tools = model.designTools
        groups.append(
          BrowserDesignTool.allCases.map { tool in
            BrowserMenus.action(
              tool.title, icon: tool.systemImage, checked: tools.tool == tool,
              identifier: "browser.menu.design.\(tool.rawValue)"
            ) { tools.toggle(tool) }
          })
      }
    #endif
    groups.append([
      BrowserMenus.action("Find…", perform: model.findSeedingSelection),
      BrowserMenus.submenu(
        "Zoom",
        items: [
          BrowserMenus.action("Zoom In", perform: model.zoomIn),
          BrowserMenus.action("Zoom Out", perform: model.zoomOut),
          BrowserMenus.action("Actual Size", perform: model.resetZoom),
        ]),
      BrowserMenus.action(model.isMuted ? "Unmute Tab" : "Mute Tab", perform: model.toggleMute),
      BrowserMenus.action("Reload Ignoring Cache", perform: model.reloadIgnoringCache),
    ])
    var tools = [
      BrowserMenus.action("Print…", perform: model.printPage),
      BrowserMenus.action("View Source", perform: model.viewSource),
    ]
    #if os(macOS)
      tools.append(BrowserMenus.action("Developer Tools", perform: model.showDevTools))
    #endif
    groups.append(tools)
    groups.append(settings())
    #if os(iOS)
      groups.append([
        BrowserMenus.action("Close Tab", identifier: "browser.closeTab") { [environment, model] in
          environment.pageClosed(model)
        }
      ])
    #endif
    popup.setGroups(groups)
  }

  private func bookmarks() -> [BrowserMenuElement] {
    var items = [
      BrowserMenus.action("History") { [sheet] in sheet(.history) },
      BrowserMenus.action("Bookmarks") { [sheet] in sheet(.bookmarks) },
    ]
    if environment.onOpenTab != nil {
      items.append(BrowserMenus.action("Import Tabs…") { [sheet] in sheet(.importTabs) })
    }
    items.append(
      BrowserMenus.action(
        model.isBookmarked ? "Remove Bookmark" : "Bookmark This Page",
        perform: model.toggleBookmark))
    let settings = environment.settings
    items.append(
      BrowserMenus.action("Show Bookmarks Bar", checked: settings.showsBookmarksBar) {
        settings.showsBookmarksBar.toggle()
      })
    return items
  }

  private func settings() -> [BrowserMenuElement] {
    var items = [
      BrowserMenus.action("Downloads") { [sheet] in sheet(.downloads) },
      BrowserMenus.action("Site Permissions…") { [sheet] in sheet(.siteSettings) },
      BrowserMenus.action("Clear Browsing Data…") { [sheet] in sheet(.clearData) },
      BrowserMenus.action("Profiles…") { [sheet] in sheet(.profiles) },
    ]
    let controller = model.controller
    if controller.offeredEngines.count > 1 {
      items.append(
        BrowserMenus.submenu(
          "Browser Engine",
          items: controller.offeredEngines.map { kind in
            BrowserMenus.action(kind.displayName, checked: controller.activeEngine == kind) {
              controller.switchEngine(to: kind)
            }
          }))
    }
    return items
  }
}
