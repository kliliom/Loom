// expect-error: 'schema' is reserved for generated members
//
// `01-models-and-macros.md` §6.6: a user member with the name of a generated one.

import Foundation
import Loom

@Table
struct Account {
  typealias RawID = Int
  var id: ID
  var name: String
  static let schema = "main"
}
