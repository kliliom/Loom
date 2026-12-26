// expect-error: type 'UserFileRepository' does not conform to protocol 'Repository'
//
// `06-repositories.md` §11, §4 rule 2, §8: a user-declared `database` of type `Database?`. The macro
// leaves the member to the type, and the protocol asks for a `Database` exactly; the compiler reports
// it at the conformance.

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
  let database: Database?

  init(database: Database?) {
    self.database = database
  }
}
