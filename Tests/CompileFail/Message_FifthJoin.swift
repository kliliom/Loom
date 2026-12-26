// expect-error: a query joins at most 4 tables; use a view or raw SQL for more
//
// `03-query-dsl.md` §11 (message fixtures), §6.9 rule 41: a fifth `join`, the five joins written as
// one expression. The error is the message of `Query5`'s unavailable `join`.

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

func sixTables(db: Database) {
  _ = db.from(UserFile.self)
    .join(File.self) { $0.fileID == $1.id }
    .join(User.self) { $0.userID == $2.id }
    .leftJoin(Attributes.self) { $0.id == $3.userFileID }
    .join(Attributes.self, as: "other") { $0.id == $4.userFileID }
    .join(Attributes.self, as: "sixth") { $0.id == $5.userFileID }
}
