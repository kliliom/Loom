// expect-error: referencing instance method 'update(_:to:on:allRows:)'
// expect-error: (aka 'Int') and 'UserFile' be equivalent
//
// `03-query-dsl.md` §11, §3.5, requirement 11: `update` on a projected query. The constraint `Row
// == From` of the bulk writes fails: the row is `Int`.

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

func updateProjected(db: Database) async throws {
  _ = try await db.from(UserFile.self).where { $0.size > 1 }.select(\.size).update(\.count, to: 0)
}
