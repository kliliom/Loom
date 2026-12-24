// swift-format-ignore-file
//
// The models of `Tests/LoomTests/Fixtures/RunningExample.swift`, declared with the real macros. Each input is the text
// quoted above the hand-written expansion of the same name there.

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
  var file: File?
  var attributes: [Attributes]
  var total: Int { size * count }
}

@View("v_custom_data")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}

@Table("audit_log", formerly: ["audit"])
public struct AuditEntry {
  public typealias RawID = Int
  public var id: ID
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) public var createdAt: Date?
  @Column(as: JSON<[String: String]>.self) public var payload: [String: String]
  @Column(update: false) public let actor: String
  @Column(version: true) public var revision: Int
  @Transient public var isSelected: Bool = false
}
