// expect-error: expects 4 arguments, but 3 were used in closure body
//
// `03-query-dsl.md` §11 (message fixtures), §6.9 rule 45: a closure over four tables that stops at
// `$2` (§6.1 rule 1), the chain written as one expression.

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

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var key: String
  var value: String
}

func named(db: Database, path: String, name: String) {
  _ = db.from(UserFile.self)
    .join(File.self) { $0.fileID == $1.id }
    .join(User.self) { $0.userID == $2.id }
    .leftJoin(Attributes.self) { $0.id == $3.userFileID }
    .where { $1.path == path && $2.name == name }
    .select { ($0.id, $1.path, $3.value) }
}
