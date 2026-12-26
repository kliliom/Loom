// expect-error: instance method 'eq' requires the types 'String' and 'Int' be equivalent
//
// `03-query-dsl.md` §11, §3.6: `eq` between a `String` column and an `Int`.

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

func usersNamedOne(db: Database) {
  _ = db.from(User.self).where { $0.name.eq(1) }
}
