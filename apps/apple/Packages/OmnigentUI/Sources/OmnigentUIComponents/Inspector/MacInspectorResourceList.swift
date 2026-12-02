#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacInspectorResourceList: View {
    let sections: [EventSection]
    @State private var expanded: Set<String> = []
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      content.onChange(of: sections.map(\.id)) { _, ids in expanded.formIntersection(ids) }
    }

    @ViewBuilder private var content: some View {
      if typeSize != .large {
        ForEach(sections) { section in
          SectionDisclosure(
            section: section,
            expansion: Binding(
              get: { expanded.contains(section.id) },
              set: { open in
                if open { expanded.insert(section.id) } else { expanded.remove(section.id) }
              }))
        }
      } else {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(blocks) { block in
            switch block {
            case .headers(_, let rows):
              MacInspectorResourceHeaders(rows: rows) { id in
                if !expanded.insert(id).inserted { expanded.remove(id) }
              }
            case .details(let section):
              DetailSectionsView(sections: section.details, rowID: section.id)
                .padding(.horizontal, Theme.Spacing.small)
                .padding(.vertical, Theme.Spacing.small)
              if sections.last?.id != section.id { Divider() }
            }
          }
        }
      }
    }

    /// A header keeps its native button when it opens. Only the rows after it move below its detail view.
    private var blocks: [Block] {
      var result: [Block] = []
      var headers: [MacInspectorResourceHeader] = []
      var previous: String?
      for section in sections {
        let open = !section.details.isEmpty && expanded.contains(section.id)
        headers.append(
          .init(
            id: section.id, title: section.title, summary: section.summary,
            action: section.details.isEmpty ? .none : .disclosure(expanded: open)))
        if open {
          result.append(.headers(previous, headers))
          result.append(.details(section))
          headers = []
          previous = section.id
        }
      }
      if !headers.isEmpty { result.append(.headers(previous, headers)) }
      return result
    }

    private enum BlockID: Hashable {
      case headers(String?)
      case details(String)
    }

    private enum Block: Identifiable {
      case headers(String?, [MacInspectorResourceHeader])
      case details(EventSection)
      var id: BlockID {
        switch self {
        case .headers(let previous, _): .headers(previous)
        case .details(let section): .details(section.id)
        }
      }
    }
  }

  struct MacInspectorResourceHeader: Equatable {
    let id: String
    let title: String
    let summary: String
    enum Action: Equatable {
      case none
      case disclosure(expanded: Bool)
      case session(destination: String?, enabled: Bool)

      var hasButton: Bool { self != .none }

      var isEnabled: Bool {
        switch self {
        case .none: false
        case .disclosure: true
        case .session(_, let enabled): enabled
        }
      }
    }
    let action: Action
  }

  struct MacInspectorResourceHeaders: NSViewRepresentable {
    let rows: [MacInspectorResourceHeader]
    let activate: (String) -> Void
    func makeNSView(context: Context) -> MacInspectorResourceColumn {
      let column = MacInspectorResourceColumn()
      column.setAccessibilityElement(true)
      column.setAccessibilityRole(.group)
      return column
    }
    func updateNSView(_ column: MacInspectorResourceColumn, context: Context) {
      column.show(rows, direction: context.environment.layoutDirection, activate: activate)
    }
    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MacInspectorResourceColumn,
      context: Context
    ) -> CGSize? {
      guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
      return CGSize(width: width, height: nsView.height(at: width))
    }
  }
#endif
