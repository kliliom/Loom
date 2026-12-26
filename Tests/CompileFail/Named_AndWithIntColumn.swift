// expect-error: instance method 'and' requires the types 'ColumnExpression<Int>.ExpressionValue' (aka 'Int') and 'Bool' be equivalent
//
// `03-query-dsl.md` §11, §3.6: `$0.size.gt(1).and($0.count)`. `and` takes a `Bool` expression;
// `count` is an `Int` column.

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

func largeAndCount(db: Database) {
  _ = db.from(UserFile.self).where { $0.size.gt(1).and($0.count) }
}
