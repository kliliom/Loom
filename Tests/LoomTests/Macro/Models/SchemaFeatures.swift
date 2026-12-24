// swift-format-ignore-file
//
// The models of `Tests/LoomTests/Fixtures/SchemaFeatures.swift`, declared with the real macros. Each input is the text
// quoted above the hand-written expansion of the same name there.

import Foundation
import Loom

@Table(checks: [#"length("label") > 0"#])
struct Tag {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID
  var label: String
  var createdAt: Date

  #Unique<Tag>(\.ownerID, \.label)
  #Index<Tag>(\.createdAt)
}

@Table("coverage_item", formerly: ["coverage_old"], checks: [#""quantity" >= 0"#, #"length("code") > 0"#])
struct Coverage {
  typealias RawID = Int
  @Column(autoincrement: true) var id: ID
  @Column(unique: true) var code: String
  @Column("headline", formerly: ["title"]) var title: String
  var note: String?
  @Column(default: .value(0)) var quantity: Int
  @Column(default: .value(1)) var ratio: Double
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) var createdAt: Date?
  @Column(index: false, onDelete: .setNull, onUpdate: .noAction) var ownerID: User.ID?
  @Column(onDelete: .cascade) var fileID: File.ID
  @Column(references: .table("legacy_user", column: "pk")) var legacyID: Int?
  @Column(index: true) var rank: Int
  var score: Double

  #Index<Coverage>(\.score, \.rank)
  #Unique<Coverage>(\.title, \.note, name: "uq_coverage_headline")
}

@Table(strict: false, withoutRowID: true)
struct Loose {
  var id: Int
  var raw: Opaque
  var label: String?
}

@Table("defaults_row")
struct Defaults {
  typealias RawID = Int
  var id: ID
  @Column(default: .value(0)) var zero: Int
  @Column(default: .value(-5)) var minusFive: Int?
  @Column(default: .value(true)) var yes: Bool
  @Column(default: .value(false)) var no: Bool
  @Column(default: .value(1)) var one: Double
  @Column(default: .value(-0.5)) var minusHalf: Double
  @Column(default: .value(0.00001)) var small: Double
  @Column(default: .value(1e30)) var large: Double
  @Column(default: .value("it's")) var quoted: String
  @Column(default: .value("")) var empty: String
  @Column(default: .value(Status.draft)) var status: Status
  @Column(default: .value(DefaultValues.bytes)) var bytes: Data
  @Column(default: .value(DefaultValues.uuid)) var uuid: UUID
  @Column(default: .value(DefaultValues.epoch)) var epoch: Date
  @Column(as: TextDate.self, default: .value(DefaultValues.epoch)) var epochText: Date?
  @Column(default: .value(DefaultValues.noTags)) var tags: [String]
  @Column(default: .value(DefaultValues.counts)) var counts: [String: Int]
  @Column(as: UUIDText.self, default: .value(DefaultValues.uuid)) var uuidText: UUID
  @Column(as: EpochMilliseconds.self, default: .value(DefaultValues.epoch)) var epochMillis: Date
  @Column(default: .value("x"), insert: false) var fixed: String
}

@Table
struct Represented {
  typealias RawID = Int
  var id: ID
  @Column(as: UUIDText.self) var token: UUID
  @Column(as: UUIDText.self) var optionalToken: UUID?
  @Column(as: EpochMilliseconds.self) var seenAt: Date
  @Column(as: EpochMilliseconds.self) var leftAt: Date?
  @Column(as: TextDate.self) var createdAt: Date
  @Column(as: JSON<[String: String]>.self) var payload: [String: String]
  @Column(as: JSON<Int>.self) var number: Int
  @Column(as: JSON<Double>.self) var ratio: Double
}

@Table
struct EveryType {
  typealias RawID = Int
  var id: ID
  var int: Int
  var int32: Int32
  var int64: Int64
  var bool: Bool
  var float: Float
  var double: Double
  var string: String
  var data: Data
  var uuid: UUID
  var date: Date
  var textDate: TextDate
  var optionalInt: Int?
  var optionalString: String?
  var optionalData: Data?
  var status: Status
  var optionalStatus: Status?
  @Column var tags: [String]
  @Column var counts: [String: Int]
  var mood: Mood
  @Column(references: .none) var fileID: File.ID?
}

@Table
struct InitialValues {
  typealias RawID = Int
  var id: ID
  var count: Int = 0
  @Column var tags: [String] = []
  var note: String?
  let kind: String
  @Transient var isSelected: Bool = false
  @Transient var cache: Int?
}

@Table
struct Tally {
  typealias RawID = Int
  var id: Self.ID
  var count: Int = Self.start
  static let start = 10
}

@Table
struct Hygiene {
  typealias RawID = Int
  var id: ID
  var result: Int
  var qualifier: String
  var index: Int
  var stmt: String
  var value: String?
  var row: Int
  var draft: Int
  var tableName: String
  var schema: String
}

@Table
struct Marker {
  typealias RawID = Int
  var id: ID
  @Column(version: true) var v: Int
}
