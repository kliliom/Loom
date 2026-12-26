// expect-error: expects 2 arguments, but 3 were used in closure body
//
// `03-query-dsl.md` §11 (message fixtures), §6.9 rule 45: `$2` on a two-table query (§6.1 rule 1).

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

func large(db: Database) {
  _ = db.from(UserFile.self)
    .join(File.self) { $0.fileID == $1.id }
    .where { $0.size > 1 && $2.name == "a" }
    .select { $1.path }
}
