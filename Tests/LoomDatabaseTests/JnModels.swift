// swift-format-ignore-file
//
// Models of `JoinTests` (`03-query-dsl.md` §11): the records the left-join decoding rule of §6.3 rule 15 is pinned
// with, beyond the running example.

import Foundation
import Loom

/// A table with a key whose other columns are all nullable: a matched row can hold NULL in every one of them.
@Table("jn_card")
struct JnCard {
  var id: User.ID
  var nick: String?
  var bio: String?
}

/// A table without a key whose columns are all nullable: it can hold a row of NULLs alone, the limit of the rule.
@Table("jn_note")
struct JnNote {
  var userID: User.ID?
  var text: String?
}

/// A keyed view whose key column can be NULL: one row per `jn_note` row, keyed by its nullable `user_id`.
@View("jn_v_note")
struct JnNoteView {
  var id: User.ID
  var text: String?
  static let definition: ViewDefinition = .sql(#"SELECT "user_id" AS "id", "text" FROM "jn_note""#)
}
