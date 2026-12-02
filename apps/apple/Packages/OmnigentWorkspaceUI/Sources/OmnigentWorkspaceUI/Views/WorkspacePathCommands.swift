import Foundation

extension PathMenu {
  struct Command {
    let title: String
    var symbol: String?
    var identifier: String?
    let perform: () -> Void
  }

  var commandGroups: [[Command]] {
    var file: [Command] = []
    if isFile {
      if let quickLook = actions.quickLook {
        file.append(
          Command(title: String(localized: "Quick Look"), symbol: "eye") { quickLook(path) })
      }
      if let share = actions.share {
        file.append(
          Command(title: String(localized: "Share…"), symbol: "square.and.arrow.up") { share(path) }
        )
      }
      if let download = actions.download {
        file.append(
          Command(
            title: String(localized: "Download…"), symbol: "arrow.down.circle",
            identifier: "workspace.download"
          ) { download(path) })
      }
    }
    var location = [Command(title: String(localized: "Copy Path")) { WorkspacePlatform.copy(path) }]
    if let absolute = source.absoluteLocation(of: path) {
      location.append(
        Command(title: String(localized: "Copy Absolute Path")) { WorkspacePlatform.copy(absolute) }
      )
      if let reveal = actions.reveal {
        location.append(
          Command(title: String(localized: "Reveal in \(WorkspacePlatform.fileManagerName)")) {
            reveal(absolute)
          })
      }
      if let open = actions.openExternally {
        location.append(Command(title: String(localized: "Open in Editor")) { open(absolute) })
      }
    }
    var groups = [leadingCommands, file, location].filter { !$0.isEmpty }
    if let mention = actions.mention {
      groups.append([Command(title: String(localized: "Mention in Message")) { mention(path) }])
    }
    return groups
  }
}

#if os(iOS)
  import UIKit

  extension PathMenu {
    var mobileConfiguration: UIContextMenuConfiguration {
      UIContextMenuConfiguration(identifier: path as any NSCopying, previewProvider: nil) { _ in
        UIMenu(
          children: commandGroups.map { group in
            UIMenu(
              options: .displayInline,
              children: group.map { command in
                UIAction(
                  title: command.title, image: command.symbol.flatMap(UIImage.init(systemName:))
                ) { _ in command.perform() }
              })
          })
      }
    }

    var mobileAccessibilityActions: [UIAccessibilityCustomAction] {
      commandGroups.joined().map { command in
        UIAccessibilityCustomAction(name: command.title) { _ in
          command.perform()
          return true
        }
      }
    }
  }
#endif
