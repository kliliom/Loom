// expect-error: 'kind' is a 'let' with an initial value; make it a 'var' or remove the value
//
// `01-models-and-macros.md` §6.6 and §11 `InitialValueTests`: the macro's diagnostic reaches the compiler's output.

import Foundation
import Loom

@Table
struct Fixture {
  typealias RawID = Int
  var id: ID
  let kind: String = "a"
}
