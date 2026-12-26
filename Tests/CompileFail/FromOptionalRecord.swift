// expect-error: requires that 'UserFile?' conform to 'Record'
//
// `03-query-dsl.md` §11, §3.4: `db.from(UserFile?.self)`. `Optional` is a `JoinedRecord` when it
// wraps a record, never a `Record`: an optional record is accepted only where a left join produced
// it.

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

func optionalRecords(db: Database) {
  _ = db.from(UserFile?.self)
}
