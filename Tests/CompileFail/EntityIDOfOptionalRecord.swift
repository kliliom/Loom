// expect-error: type 'UserFile?' does not conform to protocol 'Record'
//
// `03-query-dsl.md` §11, §3.4: `EntityID<UserFile?, Int>`. `Optional` does not conform to `Record`,
// so it identifies nothing.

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

func optionalRecordID() -> EntityID<UserFile?, Int>? {
  nil
}
