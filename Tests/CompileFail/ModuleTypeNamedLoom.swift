// expect-error: 'Record' is not a member type of enum
//
// `01-models-and-macros.md` §11, §6.8: a module that declares a type named `Loom` next to a model. The
// expansion writes `Loom.Record`, which then names a member of that type.

import Foundation
import Loom

enum Loom {}

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}
