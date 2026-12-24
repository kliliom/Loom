// expect-error: cannot convert value of type 'Bool' to specified type 'Flag.Bool'
//
// `01-models-and-macros.md` §11, §6.8: a type nested in a model and named `Bool` hides `Swift.Bool`
// in the generated members.

import Foundation
import Loom

@Table
struct Flag {
  typealias RawID = Int
  var id: ID
  var name: String

  struct Bool {}
}
