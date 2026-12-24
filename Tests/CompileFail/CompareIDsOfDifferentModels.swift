// expect-error: error:
//
// `02-identifiers.md` §11, §6.8 rule 2: `$0.userID == file.id`. The fixture must fail to compile; its
// message is not asserted. Written against `UserFile.columns`, the value a `where` closure receives
// as `$0` (`Query` is a later phase).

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
}

func filesOfUser(like file: File) -> some LoomCore.Expression {
  UserFile.columns.userID == file.id
}
