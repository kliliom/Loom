// expect-error: recursively contains it
//
// `01-models-and-macros.md` §11, `05-relationships.md` §6.7 rule 2 and §11: two tables with a to-one
// property to each other. The macro cannot see the cycle; the compiler reports it.

import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var profileID: Profile.ID?
  var profile: Profile?
}

@Table
struct Profile {
  typealias RawID = Int
  var id: ID
  var userID: User.ID
  var user: User?
}
