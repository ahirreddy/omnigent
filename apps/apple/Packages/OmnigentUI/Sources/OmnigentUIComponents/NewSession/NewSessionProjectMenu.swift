import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The new-session page's project chip (the web's "Work in a project"): the session is filed in
/// the chosen project from its creation.
struct NewSessionProjectMenu {
  /// The chosen project's name; `nil` for none.
  let project: String?
  /// The caller's projects, by name.
  let projects: [String]
  let select: @MainActor (String?) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let menu = contentMenu(
      project ?? "No project", symbol: "rectangle.stack", iconOnly: false, sectionTitle: "Projects",
      in: context
    ) {
      var items: [TabMenuEntry] = [.action(.init(title: "No Project") { select(nil) })]
      if !projects.isEmpty { items.append(.divider) }
      items += projects.map { name in
        .action(.init(title: name, symbol: project == name ? "checkmark" : nil) { select(name) })
      }
      return items
    }
    menu.explain("Work in a project: the session is filed there from the start")
    menu.describeContent("Project, \(project ?? "none")")
    return menu.named("new-session-project")
  }
}
