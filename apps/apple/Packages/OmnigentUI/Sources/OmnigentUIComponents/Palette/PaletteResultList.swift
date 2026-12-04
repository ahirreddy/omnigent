import Foundation

struct PaletteResultList {
  let sections: [PaletteSection]
  let query: String
  let quickPick: Bool
  let selection: String?
  let status: PaletteSearchStatus?
  let highlighted: (PaletteEntry) -> (title: AttributedString, detail: AttributedString)
  let activate: (PaletteEntry) -> Void

}
