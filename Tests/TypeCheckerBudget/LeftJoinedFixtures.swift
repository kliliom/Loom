// A predicate over left-joined operands that `03-query-dsl.md` puts inside the budget of §6.5 and that
// Swift 6.4.2 does not type-check within it. `.bin/type-check-budget` checks this file like
// `BudgetFixtures.swift`, so the script fails while the predicate stays slow.
//
// Requirement 17 and §6.5 rule 30 say that named comparisons take linear time, and that "the figures
// are the same with optional operands". Over columns of a left-joined table that are optional in the
// model, the time grows about 2.6 times per comparison (8 take 64 ms, 12 take 2.8 s, 24 fail). Both
// subscripts of `NullableColumns` (§3.4) accept such a column, so each member access leaves the type
// checker two candidates.

import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
  var nick: String?
  var age: Int?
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
  var note: String?
  var quota: Int?
}

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var key: String
  var value: String
}

/// 12 named comparisons over left-joined columns that are optional in the model.
func namedOverLeftJoinedOptionalColumns(db: Database, note: String, quota: Int) {
  _ = db.from(User.self).leftJoin(UserFile.self) { $0.id.eq($1.userID) }.where {
    $1.note.eq(note).or($1.quota.gt(quota)).or($1.note.neq(note)).or($1.quota.lte(quota))
      .or($1.note.eq(note)).or($1.quota.gt(quota)).or($1.note.neq(note)).or($1.quota.lte(quota))
      .or($1.note.eq(note)).or($1.quota.gt(quota)).or($1.note.neq(note)).or($1.quota.lte(quota))
  }
}
