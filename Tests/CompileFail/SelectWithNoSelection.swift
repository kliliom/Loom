// expect-error: no exact matches in call to instance method 'select'
//
// `03-query-dsl.md` §11, §3.3, requirement 5: `select()` with nothing selected does not exist. A
// single selection has an overload of its own and the tuple overloads take two fixed selections
// before the pack.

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

func nothingSelected(db: Database) {
  _ = db.from(UserFile.self).select()
}
