// expect-error: generic parameter 'R' could not be inferred
//
// `03-query-dsl.md` §11, §3.6, requirement 3: `$0.size.eq(nil)`. The named comparisons accept no
// `nil` literal, so none can render `= NULL`; a NULL test is `isNull()`.

import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct File {
  typealias RawID = UUID
  var id: ID
  var path: String
}

@Table
struct UserFile {
  typealias RawID = Int
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
}

func withoutSize(db: Database) {
  _ = db.from(UserFile.self).where { $0.size.eq(nil) }
}
