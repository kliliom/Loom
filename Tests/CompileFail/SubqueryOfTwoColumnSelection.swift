// expect-error: type '(Int, Int)' cannot conform to 'Bindable'
//
// `03-query-dsl.md` §11, §3.5: `.subquery` on a two-column selection. `subquery` exists where `Row:
// Bindable`; a tuple is not `Bindable`.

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

func sizesAndCounts(db: Database) {
  _ = db.from(UserFile.self).select(\.size, \.count).subquery
}
