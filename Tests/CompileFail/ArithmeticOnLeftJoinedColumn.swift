// expect-error: cannot convert value of type 'ColumnExpression<Int?>'
//
// `03-query-dsl.md` §11, §6.9 rule 43, §6.5 rule 32: `$1.size + 1` on a left-joined column. After
// `leftJoin` the column is `ColumnExpression<Int?>`, and arithmetic needs a `Numeric` value type,
// which `Optional` is not. `$1.size.ifNull(0) + 1` is the form that compiles.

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

func sizesPlusOne(db: Database) {
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }.select { $1.size + 1 }
}
