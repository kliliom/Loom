// expect-error: declare 'typealias RawID' inside the struct
//
// `01-models-and-macros.md` §6.6, `02-identifiers.md` §6.3 rule 4: `RawID` declared in an extension is invisible to the macro.

import Foundation
import Loom

@Table
struct Account {
  var id: ID
  var name: String
}

extension Account {
  typealias RawID = Int
}
