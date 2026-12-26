// expect-error: cannot be applied to operands
// expect-error: 'ColumnExpression<String>' and 'Int'
//
// `03-query-dsl.md` §11 (message fixtures), §6.9 rule 45: a `String` column compared with an `Int`
// after three joins, the chain written as one expression.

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

func named(db: Database, path: String) {
  _ = db.from(UserFile.self)
    .join(File.self) { $0.fileID == $1.id }
    .join(User.self) { $0.userID == $2.id }
    .leftJoin(Attributes.self) { $0.id == $3.userFileID }
    .where { $1.path == path && $2.name == 1 && $3.key == nil }
    .select { ($0.id, $1.path, $3.value) }
}
