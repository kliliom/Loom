// expect-error: requires the types 'UUID' and 'Int' be equivalent
//
// `02-identifiers.md` §11 `integerLiteral`: `let id: User.ID = 42` compiles for an integer key and
// does not for a `UUID` key.

import Foundation
import Loom

@Table
struct UserFile {
  typealias RawID = UUID
  var id: ID
  var size: Int
}

func check() -> UserFile.ID {
  let id: UserFile.ID = 42
  return id
}
