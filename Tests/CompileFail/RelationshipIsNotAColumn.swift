// expect-error: value of type 'UserFile.Columns' has no member 'file'
//
// `03-query-dsl.md` §11, §5 row 13: `db.from(UserFile.self).where { $0.file.isNull() }`. `file` is
// a relationship property, not a column, so `UserFile.Columns` has no such member.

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

func userFilesWithoutFile(db: Database) {
  _ = db.from(UserFile.self).where { $0.file.isNull() }
}
