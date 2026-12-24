// expect-error: missing argument for parameter 'id' in call
//
// `02-identifiers.md` §11 `uuidKeyDefaultFollowsSpelling`, §6.3 rule 5: a `RawID` that names `UUID` through an alias gets
// no fresh-UUID default, so a draft built without its key does not compile.

import Foundation
import Loom

@Table
struct Token {
  typealias Key = UUID
  typealias RawID = Key
  var id: ID
  var name: String
}

func makeDraft() -> Token.Draft {
  Token.Draft(name: "a")
}
