// swift-format-ignore-file
//
// The models `ConflictPolicyTests` and `BatchInsertTests` need beside the fixtures (`04-writes.md` §11).

import Foundation
import Loom

/// A rowid-keyed table with a `UNIQUE` column (`insertIfAbsentReturnsNilOnUniqueColumn`).
@Table("cf_account")
struct CfAccount {
  typealias RawID = Int
  var id: ID
  @Column(unique: true) var email: String
  var name: String
}

/// A child of `UserFile` whose foreign key cascades (`upsertDoesNotCascade`); the running example's `Attributes`
/// has the default `RESTRICT`.
@Table("cf_child")
struct CfChild {
  typealias RawID = Int
  var id: ID
  @Column(onDelete: .cascade) var userFileID: UserFile.ID
  var key: String
}
