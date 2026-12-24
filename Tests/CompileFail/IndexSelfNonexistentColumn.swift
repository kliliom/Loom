// expect-error: value of type 'Note' has no member 'nonexistent'
// expect-error: 'nonexistent' is not a column of 'Note'
//
// `01-models-and-macros.md` §11: `#Index<Self>(\.nonexistent)`: the compiler's error for the key path, and the
// macro's beside it.

import Foundation
import Loom

@Table
struct Note {
  typealias RawID = Int
  var id: ID
  var createdAt: Date

  #Index<Self>(\.nonexistent)
}
