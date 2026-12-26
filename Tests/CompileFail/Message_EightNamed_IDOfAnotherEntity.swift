// expect-error: instance method 'eq' requires the types 'EntityID<File, UUID>' and 'EntityID<User, Int>' be equivalent
//
// `03-query-dsl.md` §11 (message fixtures), §6.9 rule 45: inside a predicate of eight named
// comparisons after two joins, an id of another entity (§6.6 rule 33).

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

func matching(db: Database, user: User, file: File, path: String, name: String) {
  _ = db.from(UserFile.self)
    .join(File.self) { $0.fileID == $1.id }
    .join(User.self) { $0.userID == $2.id }
    .where {
      $0.size.gt(1024).or($0.count.eq(0)).or($1.path.eq(path)).or($2.name.eq(name))
        .or($0.userID.eq(user.id)).or($0.fileID.eq(user.id)).or($0.size.lt(16)).or($0.count.neq(5))
    }
    .select { ($0.id, $1.path, $2.name) }
}
