// expect-error: missing argument for parameter 'token' in call
//
// `02-identifiers.md` §11 `uuidKeyDefaultFollowsSpelling`, §6.3 rule 5: `@Column(primaryKey: true) var token: UUID` gets
// no fresh-UUID default, so a draft built without its key does not compile.

import Foundation
import Loom

@Table
struct Token {
  @Column(primaryKey: true) var token: UUID
  var name: String
}

func makeDraft() -> Token.Draft {
  Token.Draft(name: "a")
}
