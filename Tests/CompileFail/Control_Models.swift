// expect-success
//
// Positive control: the further example models of the specs compile without a warning. Together they
// use every argument of `@Table` and `@Column`, `#Index` and `#Unique`, representations, a transient, a
// version column, the `Self` spellings, a nested model, a self-reference, relationships with `via:` and
// `inverse:`, keyword-named columns and columns named like the locals of generated code
// (`01-models-and-macros.md` §4.3, §6.4, §6.8; `02-identifiers.md` §4.5; `04-writes.md` §5.6, §5.7;
// `05-relationships.md` §4.1, §4.2; `09-schema-and-migrations.md` §5.1).

import Foundation
import Loom

@Table
public struct User {
  public typealias RawID = Int
  public var id: ID
  public var name: String
  @Relation(inverse: \Document.authorID) public var authored: [Document]
  @Relation(inverse: \Document.editorID) public var edited: [Document]
}

@Table
public struct Document {
  public typealias RawID = Int
  public var id: ID
  public var authorID: User.ID
  @Column(index: false, onDelete: .setNull, onUpdate: .noAction) public var editorID: User.ID?
  public var title: String
}

@Table
struct File {
  typealias RawID = Int
  var id: ID
  var path: String
}

@Table
struct Revision {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID
  var previousFileID: File.ID?
  @Relation(via: \Revision.fileID) var file: File?
  @Relation(via: \Self.previousFileID) var previous: File?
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

@Table(checks: [#"length("label") > 0"#])
struct Tag {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID
  var label: String
  var createdAt: Date
  @Column(index: true) var rank: Int
  @Column(unique: true) var slug: String

  #Unique<Tag>(\.ownerID, \.label)
  #Index<Self>(\.createdAt, name: "tag_created")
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

@Table struct Setting { var id: String; var value: String }
@Table struct Counter { var id: Int; var hits: Int }
@Table struct LogLine { var message: String; var at: Double }

@Table
struct Node {
  typealias RawID = Int
  var id: Self.ID
  var parentID: Self.ID?
  var children: [Node]
}

enum Status: String, Bindable {
  case draft
  case active
}

enum Defaults {
  static let epoch = Date(timeIntervalSince1970: 0)
}

@Table("kv", strict: false, withoutRowID: true)
struct Product {
  static let start = 10
  @Column(primaryKey: true) var kind: Self.Kind
  @Column(primaryKey: true) var scope: String
  var count: Int = Self.start
  @Column(default: .value(0)) var stock: Int
  @Column(default: .value(-1.5)) var ratio: Double
  @Column(default: .value(Status.draft)) var status: Status
  @Column(as: TextDate.self, default: .value(Defaults.epoch)) var born: Date?
  @Column(as: UUIDText.self) var token: UUID
  @Column(as: EpochMilliseconds.self) var seenAt: Date?
  @Column("tag_list", formerly: ["tags"]) var tags: [String]
  @Column(references: .table("kv", column: "scope"), onDelete: .cascade) var parentScope: String?
  @Column(autoincrement: false) var note: String?

  enum Kind: String, Bindable {
    case plain
    case special
  }
}

@Table
struct Event {
  typealias RawID = Int
  @Column(autoincrement: true) var id: ID
  var name: String { didSet {} }
}

enum Outer {
  @Table
  struct Tag {
    typealias RawID = Int
    var id: ID
    var label: String
  }

  @Table
  struct Inner {
    typealias RawID = Int
    var id: ID
    var tagID: Outer.Tag.ID
    var parentID: Outer.Inner.ID?
    var tag: Outer.Tag?
    var children: [Outer.Inner]
  }
}

@Table
struct Names {
  typealias RawID = Int
  var id: ID
  var result: Int
  var qualifier: String
  var index: Int
  var stmt: String
  var value: Int?
  var row: Int
  var draft: Int
  var `default`: Int
  var `inout`: Int
  var `in`: File.ID
  var file: File?
}

@Table
struct Cell {
  @Column(primaryKey: true) var index: Int
  @Column(primaryKey: true) var stmt: String
  @Column(primaryKey: true) var result: Int
  var value: String
}

@View("v_events")
public struct EventSummary {
  @Column(as: TextDate.self) public var at: Date
  @Column var tags: [String]
  public var title: String?
  @Transient public var isSelected: Bool = false
  public static let definition: ViewDefinition = .sql("SELECT 1")
}

func useModels() -> [String] {
  let key: User.ID = 42
  let draft = AuditEntry.Draft(payload: [:], actor: "a")
  let product = Product.Draft(
    kind: .plain,
    scope: "s",
    token: UUID(),
    seenAt: nil,
    tags: [],
    parentScope: nil,
    note: nil
  )
  let names = Names(
    id: 1,
    result: 1,
    qualifier: "q",
    index: 1,
    stmt: "s",
    row: 1,
    draft: 1,
    default: 1,
    `inout`: 1,
    in: 1
  )
  return [
    "\(key)", draft.actor, "\(product.stock)", "\(names.id)", Tag.schema.name, Outer.Inner.updateSQL,
    Cell.upsertSQL, EventSummary.selectList,
  ]
}
