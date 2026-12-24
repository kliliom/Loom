// expect-error: local type cannot have attached extension macro
//
// `01-models-and-macros.md` §11, §6.7: a `@Table struct` declared in a function body. An extension
// macro cannot extend a local type.

import Foundation
import Loom

func makeModel() {
  @Table
  struct Local {
    typealias RawID = Int
    var id: ID
    var name: String
  }
  _ = Local.self
}
