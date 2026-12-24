// expect-success
//
// Positive control: the running example of `00-overview.md` compiles, without a warning, against the
// built module with the macro plugin loaded. If this file fails, the search paths or the plugin are
// broken and no other fixture's failure means anything.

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
  typealias RawID = Int
  var id: ID
  var path: String
}

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var key: String
  var value: String
}

@Table
struct UserFile {
  typealias RawID = UUID
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
  var total: Int { size * count }
  var file: File?
  var attributes: [Attributes]
}

@Table
struct Membership {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var groupID: Group.ID
  var role: String
}

@Table
struct Group {
  typealias RawID = Int
  var id: ID
  var name: String
}

@View("customer_event")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}

@View("v_file_usage")
struct FileUsage {
  var id: File.ID
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#
  )
}

func useRunningExample() -> [String] {
  let draft = UserFile.Draft(userID: 1, fileID: 2, size: 3, count: 4)
  var patch = UserFile.Patch()
  patch.size = .set(draft.size)
  let key = Membership.ID(userID: 1, groupID: 2)
  return [UserFile.insertSQL, Membership.updateSQL, FileUsage.selectByIDSQL, "\(key)", "\(patch.assignments.count)"]
}
