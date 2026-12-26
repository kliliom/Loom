// expect-error: value of type 'UserFile.Columns' has no member 'fileIDD'
//
// `03-query-dsl.md` §11 (message fixtures), §6.9 rule 45: four joins, a misspelled column in the
// `on` closure of the first join, the chain written as one expression: the joins and clauses that
// follow do not hide it.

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
    .join(File.self) { $0.fileIDD == $1.id }
    .join(User.self) { $0.userID == $2.id }
    .leftJoin(Attributes.self) { $0.id == $3.userFileID }
    .join(Attributes.self, as: "other") { $0.id == $4.userFileID }
    .where { $1.path == path && $2.name == name && $4.key == name }
    .select { ($0.id, $1.path, $4.value) }
}
