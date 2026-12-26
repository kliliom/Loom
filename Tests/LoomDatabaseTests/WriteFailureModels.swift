// swift-format-ignore-file
//
// The models of `WriteTriggerTests` and `WriteFailureTests` (`04-writes.md` §11), declared with the real macros.

import Foundation
import Loom

// MARK: Triggers and drifted keys

/// A rowid table with one integer and one text column; the triggers of `WriteTriggerTests` are created on it.
@Table("tg_item")
struct TgItem {
  typealias RawID = Int
  var id: ID
  var n: Int
  var label: String
}

/// A table with a version column; `byKeyStatementsFailAtPrepareOnDriftedTable` creates it without `revision`.
@Table("tg_doc")
struct TgDoc {
  typealias RawID = Int
  var id: ID
  var title: String
  @Column(version: true) var revision: Int
}

// MARK: Leaks and encoding

/// One unique column, one check, one nullable column and one foreign key: the four ways an insert fails.
@Table("tg_secret", checks: [#""quantity" >= 0"#])
struct TgSecret {
  typealias RawID = Int
  var id: ID
  @Column(unique: true) var code: String
  var note: String?
  var quantity: Int
  var ownerID: User.ID
}

@Table("tg_ratio")
struct TgRatio {
  typealias RawID = Int
  var id: ID
  @Column(as: JSON<Double>.self) var ratio: Double
}

// MARK: Returned rows that cannot be decoded (`04` §6.1 rule 8)

enum TgJobStatus: String, Bindable, Codable, Sendable {
  case queued
  case done
}

enum TgDefaults {
  static let noTags: [String] = []
}

/// What the decode-failure scenarios need of a patch and of a row.
protocol TgSizedPatch {
  var size: Field<Int> { get set }
}

protocol TgSized {
  var size: Int { get set }
}

// A `String`-backed enum column.

@Table("job")
struct TgJob: TgSized {
  typealias RawID = Int
  var id: ID
  var size: Int
  var status: TgJobStatus
}

@Table("job_frozen")
struct TgFrozenJob: TgSized {
  typealias RawID = Int
  var id: ID
  var size: Int
  @Column(update: false) var status: TgJobStatus
}

@Table("job_defaulted")
struct TgDefaultedJob: TgSized {
  typealias RawID = Int
  var id: ID
  var size: Int
  @Column(default: .value(TgJobStatus.queued), insert: false) var status: TgJobStatus
}

// A JSON-valued column.

@Table("job_json")
struct TgJSONJob: TgSized {
  typealias RawID = Int
  var id: ID
  var size: Int
  @Column var tags: [String]
}

@Table("job_json_frozen")
struct TgFrozenJSONJob: TgSized {
  typealias RawID = Int
  var id: ID
  var size: Int
  @Column(update: false) var tags: [String]
}

@Table("job_json_defaulted")
struct TgDefaultedJSONJob: TgSized {
  typealias RawID = Int
  var id: ID
  var size: Int
  @Column(default: .value(TgDefaults.noTags), insert: false) var tags: [String]
}

// A non-optional column whose table lets it be `NULL`.

@Table("job_null")
struct TgNullJob: TgSized {
  typealias RawID = Int
  var id: ID
  var size: Int
  var label: String
}

@Table("job_null_frozen")
struct TgFrozenNullJob: TgSized {
  typealias RawID = Int
  var id: ID
  var size: Int
  @Column(update: false) var label: String
}

@Table("job_null_defaulted")
struct TgDefaultedNullJob: TgSized {
  typealias RawID = Int
  var id: ID
  var size: Int
  @Column(default: .value("x"), insert: false) var label: String
}

extension TgJob.Patch: TgSizedPatch {}
extension TgFrozenJob.Patch: TgSizedPatch {}
extension TgJSONJob.Patch: TgSizedPatch {}
extension TgFrozenJSONJob.Patch: TgSizedPatch {}
extension TgNullJob.Patch: TgSizedPatch {}
extension TgFrozenNullJob.Patch: TgSizedPatch {}
