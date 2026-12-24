// expect-error: missing argument for parameter 'id' in call
//
// `02-identifiers.md` §11 `integerKeySpellings`, §6.4 rule 6: `UserProfile.Draft(bio:)` without `id`.
// A key typed with another record's id is explicit even when that id is an integer.

import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct UserProfile {
  var id: User.ID
  var bio: String
}

func makeDraft() -> UserProfile.Draft {
  UserProfile.Draft(bio: "…")
}
