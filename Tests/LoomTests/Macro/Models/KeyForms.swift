// swift-format-ignore-file
//
// The models of `Tests/LoomTests/Fixtures/KeyForms.swift`, declared with the real macros. Each input is the text
// quoted above the hand-written expansion of the same name there.

import Foundation
import Loom

@Table
struct Group {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct Membership {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var groupID: Group.ID
  var role: String
}

@Table
struct Setting {
  var id: String
  var value: String
}

@Table
struct Counter {
  var id: Int
  var hits: Int
}

@Table
struct LogLine {
  var message: String
  var at: Double
}

@View("v_file_usage")
struct FileUsage {
  var id: File.ID
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#)
}

@Table
struct UserProfile {
  var id: User.ID
  var bio: String
}

@Table
struct Favorite {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var fileID: File.ID
}

@Table
struct Stamp {
  typealias RawID = Int
  var id: ID
  @Column(default: .value("x"), insert: false) var tag: String
}

@Table
struct Coupon {
  @Column(primaryKey: true) var code: String
  var discount: Int
}

@Table
struct Ticket {
  typealias RawID = String
  var id: ID
  var title: String
}

@Table
struct Serial {
  typealias RawID = Int
  @Column(autoincrement: true) var id: ID
  var label: String
}

@Table(withoutRowID: true)
struct Ledger {
  typealias RawID = Int
  var id: ID
  var note: String
}

@Table
struct Slot {
  @Column(primaryKey: true) var index: Int
  @Column(primaryKey: true) var stmt: String
  @Column(primaryKey: true) var result: Int
  var value: String
}
