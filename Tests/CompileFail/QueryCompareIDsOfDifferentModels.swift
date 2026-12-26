// expect-error: operator function '==' requires the types 'EntityID<File, UUID>' and
//
// `03-query-dsl.md` §11, §6.6 rule 33 (`02-identifiers.md` §6.8 rule 2): `$0.userID == file.id` in
// the `where` closure of a `Query`. `File.ID` is `EntityID<File, UUID>` and no `==` unifies it with
// `EntityID<User, Int>`. `CompareIDsOfDifferentModels.swift` is the same comparison on
// `UserFile.columns`.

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
  _ = db.from(UserFile.self).where { $0.userID == file.id }
}
