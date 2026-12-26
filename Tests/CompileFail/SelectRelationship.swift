// expect-error: value of type 'UserFile.Columns' has no member 'file'
//
// `03-query-dsl.md` §11, §3.3 and `05-relationships.md` §11: `select(\.file)`. A relationship
// property is not a member of `Columns`.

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
  var file: File?
}

func filesOfUserFiles(db: Database) {
  _ = db.from(UserFile.self).select(\.file)
}
