// expect-error: invalid redeclaration of 'init(id:name:)'
//
// `01-models-and-macros.md` §11, §6.1: an `init` with the memberwise signature in an extension of a
// model. The macro cannot see it; the compiler reports the redeclaration.

import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}

extension User {
  init(id: ID, name: String) {
    self.init(id: id, name: name.uppercased())
  }
}
