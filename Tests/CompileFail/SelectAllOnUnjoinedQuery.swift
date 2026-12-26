// expect-error: selectAll() needs a join; an unjoined query already returns whole records
//
// `03-query-dsl.md` §11, §3.3: `selectAll()` on an unjoined query. It returns one record per table,
// so `Query` declares it unavailable with a message of its own.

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

func wholeRecords(db: Database) {
  _ = db.from(UserFile.self).selectAll()
}
