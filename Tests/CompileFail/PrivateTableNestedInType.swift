// expect-error: 'Hidden' is inaccessible due to 'private' protection level
//
// `01-models-and-macros.md` §11, §6.4: a `@Table private struct` nested in another type. The generated
// extensions are at file scope and cannot name it.

import Foundation
import Loom

enum Outer {
  @Table
  private struct Hidden {
    typealias RawID = Int
    var id: ID
    var name: String
  }
}
