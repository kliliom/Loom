// expect-error: missing argument for parameter 'id' in call
//
// `02-identifiers.md` §11 `uuidKeyDefaultFollowsSpelling`, §6.3 rule 5: a bare `var id: UUID` gets
// no fresh-UUID default, so a draft built without its key does not compile.

import Foundation
import Loom

@Table
struct Token {
  var id: UUID
  var name: String
}

func makeDraft() -> Token.Draft {
  Token.Draft(name: "a")
}
