// expect-error: has no member 'where'
//
// `03-query-dsl.md` §11, §3.1, §8: `where` on a `some QueryProtocol` value. The members that take a
// closure over the tables belong to the concrete query types, because their parameter list depends
// on the type; the protocol has only the shared members.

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

func large(_ query: some QueryProtocol<UserFile, UserFile>) {
  _ = query.where { $0.size > 1024 }
}
