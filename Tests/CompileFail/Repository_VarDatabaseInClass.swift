// expect-error: stored property 'database' of 'Sendable'-conforming class 'UserFileRepository' is mutable
//
// `06-repositories.md` §11, §4 rule 2, §8: a user-declared `var database` in a class. A struct may
// declare it `var`; in a class the `Sendable` check of §4 rule 6 refuses it, at the property.

import Foundation
import Loom

@Table
struct UserFile {
  typealias RawID = Int
  var id: ID
  var size: Int
  var count: Int
}

@Repository(UserFile.self)
final class UserFileRepository {
  var database: Database
}
