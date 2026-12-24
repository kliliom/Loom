// expect-error: #Index must be declared inside a @Table struct
//
// `01-models-and-macros.md` §6.6: `#Index` outside the body of a `@Table` struct, here at file scope.
// (In a struct that is not a model the compiler refuses the generic argument first: `Root: TableRecord`.)

import Foundation
import Loom

@Table
struct Tag {
  typealias RawID = Int
  var id: ID
  var label: String
}

#Index<Tag>(\.label)
