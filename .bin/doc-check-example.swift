// The running example of the specs (`Specs/00-overview.md`, "The user-facing shape"). `.bin/doc-check`
// compiles this file into the module `LoomDocExample`, which every documentation snippet imports, so
// a snippet can use these types without declaring them. A type the snippet declares itself takes
// precedence over the one of the same name here.
//
// Not part of any SwiftPM target.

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

@View("v_custom_data")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}

@Repository(UserFile.self)
final class UserFileRepository {
  func large(minSize: Int) async throws -> [UserFile] {
    try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
  }
}
