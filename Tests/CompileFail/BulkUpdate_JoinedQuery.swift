// expect-error: has no member 'update'
//
// `03-query-dsl.md` §11, §3.5, requirement 11: `update` on a joined query. Bulk writes are members
// of `Query` alone; a query with a join is another type.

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

func updateJoined(db: Database) async throws {
  _ = try await db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.update(\.size, to: 0)
}
