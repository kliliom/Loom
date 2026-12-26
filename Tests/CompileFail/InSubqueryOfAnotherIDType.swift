// expect-error: missing argument label 'subquery:' in call
//
// `03-query-dsl.md` §11, §6.6 rule 34: `in(_:)` with a subquery that selects another entity's id. A
// `User.ID` column accepts only a `Subquery<User.ID>`; this one is a `Subquery<File.ID>`.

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

func userFilesOfSomeFiles(db: Database) {
  _ = db.from(UserFile.self).where { $0.userID.in(db.from(File.self).select(\.id).subquery) }
}
