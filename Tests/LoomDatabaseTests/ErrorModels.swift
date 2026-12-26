// swift-format-ignore-file
//
// The models of `ErrorMappingTests` and `ErrorPropagationTests` (`11-errors.md` §11). The first group is created by
// a `Migrator`, so its constraints are the ones the macros render. The second group addresses tables that the tests
// create with raw DDL, on a database opened without a migrator: their constraints are in `ErSupport`, and where a
// model deliberately differs from its table the comment says how.

import Foundation
import Loom

// MARK: Created by a migrator

@Table("user")
struct ErUser {
  typealias RawID = Int
  var id: ID
  @Column(unique: true) var email: String
}

@Table("er_pair")
struct ErPair {
  typealias RawID = Int
  var id: ID
  var a: Int
  var b: Int

  #Unique<ErPair>(\.a, \.b)
}

@Table("er_edge", withoutRowID: true)
struct ErEdge {
  @Column(primaryKey: true) var source: Int
  @Column(primaryKey: true) var target: Int
  var weight: Int
}

@Table("er_parent")
struct ErParent {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table("er_restricted")
struct ErRestricted {
  typealias RawID = Int
  var id: ID
  @Column(onDelete: .restrict, onUpdate: .restrict) var parentID: ErParent.ID
}

@Table("er_no_action")
struct ErNoAction {
  typealias RawID = Int
  var id: ID
  @Column(onDelete: .noAction, onUpdate: .noAction) var parentID: ErParent.ID
}

@Table("er_labelled", checks: [#"length("label") > 0"#])
struct ErLabelled {
  typealias RawID = Int
  var id: ID
  var label: String
}

@Table("er_box", checks: [#""size" >= 0"#])
struct ErBox {
  typealias RawID = Int
  var id: ID
  var size: Int
}

@Table("er_range", checks: [#""size" >= 0"#, #""size" < 1000"#])
struct ErRange {
  typealias RawID = Int
  var id: ID
  var size: Int
}

/// A `String`-backed enum column and a JSON-valued one, for the decoding errors.
@Table("er_doc")
struct ErDoc {
  typealias RawID = Int
  var id: ID
  var title: String
  var status: Status
  @Column var samples: [Double]
}

// MARK: Addressing tables created with raw DDL

@Table("t")
struct ErNamed {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table("my table")
struct ErSpaced {
  typealias RawID = Int
  var id: ID
  @Column("a\"b") var value: String
}

@Table("a.b")
struct ErDotted {
  typealias RawID = Int
  var id: ID
  var c: String
}

@Table("u7")
struct ErU7 {
  typealias RawID = Int
  var id: ID
  @Column("last, first") var lastFirst: String
  @Column("x.y") var xy: String
}

@Table("u5")
struct ErU5 {
  typealias RawID = Int
  var id: ID
  var name: String
  var kind: String
}

/// The column is `NOT NULL` in the table; the optional property is what lets a `NULL` reach it.
@Table("n1")
struct ErN1 {
  typealias RawID = Int
  var id: ID
  @Column("we.ird") var weird: String?
}

/// The column is `NOT NULL` in the table.
@Table("er_note")
struct ErNote {
  typealias RawID = Int
  var id: ID
  var body: String?
  var tag: String
}

/// The foreign key is `DEFERRABLE INITIALLY DEFERRED` in the table, which no macro argument renders.
@Table("er_deferred")
struct ErDeferred {
  typealias RawID = Int
  var id: ID
  @Column(references: .none) var parentID: ErParent.ID
}

@Table("er_sized")
struct ErSized {
  typealias RawID = Int
  var id: ID
  var size: Int
}

/// The column is `INTEGER` in the `STRICT` table; the `String` property is what binds text to it.
@Table("er_strict")
struct ErStrict {
  typealias RawID = Int
  var id: ID
  var amount: String
}

/// The key is `INTEGER PRIMARY KEY` in the table; the `String` key is what binds text to the rowid alias.
@Table("er_text_key")
struct ErTextKey {
  var id: String
  var label: String
}

@Table("er_guarded")
struct ErGuarded {
  typealias RawID = Int
  var id: ID
  var name: String
}

/// `token` is `UNIQUE`, `code` has `CHECK (length("code") < 5)` and `memo` is `NOT NULL` in the table.
@Table("er_secret")
struct ErSecret {
  typealias RawID = Int
  var id: ID
  var token: String
  var code: String
  var memo: String?
}
