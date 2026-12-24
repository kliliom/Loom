// expect-error: static stored properties not supported in generic types
//
// `01-models-and-macros.md` §11, §6.7: a `@Table struct` nested in a generic type.

import Foundation
import Loom

struct Box<Element> {
  @Table
  struct Entry {
    typealias RawID = Int
    var id: ID
    var name: String
  }
}
