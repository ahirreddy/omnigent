import SwiftUI

/// The identity of each visible line stays stable as related sessions and server pages arrive.
enum ProjectFolderEntry: Identifiable {
  case folder
  case composing
  case notice
  case session(SessionSummary)
  case more

  enum ID: Hashable {
    case folder
    case composing
    case notice
    case session(String)
    case more
  }

  static func collapsed(isComposing: Bool) -> [Self] {
    isComposing ? [.folder, .composing] : [.folder]
  }

  var id: ID {
    switch self {
    case .folder: .folder
    case .composing: .composing
    case .notice: .notice
    case .session(let session): .session(session.id)
    case .more: .more
    }
  }
}

extension View {
  func sidebarProjectBackground(_ part: SidebarBoxPart) -> some View {
    modifier(ProjectBackground(part: part))
  }
}

private struct ProjectBackground: ViewModifier {
  let part: SidebarBoxPart
  #if os(macOS)
    @Environment(\.isAppKitSidebarList) private var inTable
  #endif

  @ViewBuilder func body(content: Content) -> some View {
    #if os(macOS)
      if inTable {
        content.padding(.horizontal, SidebarBoxMetrics.padding)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background { SidebarProjectBox(part: part).padding(.horizontal, -Theme.Spacing.medium) }
      } else {
        content.listRowBackground(SidebarProjectBox(part: part))
      }
    #else
      content.listRowBackground(SidebarProjectBox(part: part))
    #endif
  }
}

#if os(macOS)
  extension ProjectFolderEntry {
    func tableRow(
      project: SessionProject, opensBoard: Bool,
      destination: (SessionSummary) -> SidebarDestination,
      content: @escaping @MainActor () -> AnyView
    ) -> MacSidebarTable.Row {
      let tag: SidebarDestination?
      let title: String?
      switch self {
      case .folder:
        tag = opensBoard ? .project(project.id) : nil
        title = project.name
      case .composing:
        tag = .newSession
        title = "New session"
      case .session(let session):
        tag = destination(session)
        title = session.title
      case .notice, .more:
        tag = nil
        title = nil
      }
      return .init(
        id: .projectEntry(project.id, id), destination: tag, title: title, content: content)
    }
  }
#endif
