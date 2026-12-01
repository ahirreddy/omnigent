#if os(iOS)
  import SwiftUI

  extension SidebarView {
    func mobileProjectRows(
      _ project: SessionProject, index: SidebarFamilies.Index, expanded: Bool
    ) -> some View {
      let folder = expanded ? projectGroup(project, index: index) : nil
      let composing = composing(in: project)
      let entries = folder?.entries ?? ProjectFolderEntry.collapsed(isComposing: composing)
      let expansion = projectExpansion(project.id)
      return ForEach(entries) { entry in
        if case .folder = entry {
          MobileProjectHeader(
            placement: ProjectFolderClick(
              project: project, opensBoard: opensBoard(project),
              isBoardShown: selection == .project(project.id),
              box: expanded || composing ? .top : .single,
              toggle: { withAnimation { expansion.wrappedValue.toggle() } }),
            folder: { folder ?? projectGroup(project, index: index) })
        } else {
          (folder ?? projectGroup(project, index: index)).showing(entry)
        }
      }
    }
  }

  /// The list can count one header without resolving its hidden members, pages or actions.
  private struct MobileProjectHeader<Row: View>: View {
    let placement: ProjectFolderClick
    let folder: () -> ProjectFolder<Row>
    @State private var isHovered = false

    var body: some View {
      HStack(spacing: 0) {
        ObservationScope("project folder") {
          folder().folderLabel(hovered: $isHovered, placement: EmptyModifier())
        }
      }
      .modifier(placement)
    }
  }
#endif
