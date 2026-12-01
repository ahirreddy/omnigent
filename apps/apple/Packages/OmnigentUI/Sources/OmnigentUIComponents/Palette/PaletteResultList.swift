import SwiftUI

struct PaletteResultList: View {
  let sections: [PaletteSection]
  let query: String
  let quickPick: Bool
  let selection: String?
  let status: PaletteSearchStatus?
  let highlighted: (PaletteEntry) -> (title: AttributedString, detail: AttributedString)
  let activate: (PaletteEntry) -> Void

  var body: some View {
    #if os(iOS)
      MobilePaletteResults(content: self)
    #else
      MacPaletteResults(content: self)
    #endif
  }
}
