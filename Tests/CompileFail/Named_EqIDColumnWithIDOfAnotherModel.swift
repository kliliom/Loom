// expect-error: instance method 'eq' requires the types 'EntityID<User, Int>' and 'EntityID<File, UUID>' be equivalent
//
// `03-query-dsl.md` §11, §3.6, §6.6 rule 33: `$0.userID.eq(file.id)`. The named comparisons follow
// the typed-id rule of the operators: both sides identify the same entity.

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

func filesOfUser(db: Database, like file: File) {
  _ = db.from(UserFile.self).where { $0.userID.eq(file.id) }
}
