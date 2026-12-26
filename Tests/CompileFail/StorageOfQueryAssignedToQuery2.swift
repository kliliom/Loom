// expect-error: cannot assign value of type 'QueryStorage<Query<UserFile, UserFile>>' to type 'QueryStorage<Query2<UserFile, File, UserFile>>'
//
// `03-query-dsl.md` §11, §3.1: assigning the `storage` of a `Query` to a `Query2`.
// `QueryStorage<Q>` is tied to its query type, so code outside Loom can only copy it between two
// queries of the same type.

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

func copyStorage(db: Database) {
  let plain = db.from(UserFile.self)
  var joined = db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }
  joined.storage = plain.storage
}
