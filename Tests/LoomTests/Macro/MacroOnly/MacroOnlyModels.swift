import Foundation
import Loom

// Models that exist only with the real macros: shapes the hand-written fixtures cannot hold
// because they need a second type of the same name, a nesting, an access level or a spelling.

// MARK: Nested models (`01-models-and-macros.md` §6.4)

/// `targetResolvedAtRuntime` (`02-identifiers.md` §11): a second `User`, stored in `accounts`.
/// Nested models name their siblings by the full name.
enum Accounts {
  @Table("accounts")
  struct User {
    typealias RawID = Int
    var id: ID
    var name: String
    var logins: [Accounts.Login]
  }

  @Table
  struct Login {
    typealias RawID = Int
    var id: ID
    var userID: Accounts.User.ID
    var at: Double
    var user: Accounts.User?
  }

  @View("v_login_count")
  struct LoginCount {
    var id: Accounts.User.ID
    var logins: Int
    static let definition: ViewDefinition = .sql(
      #"SELECT "user_id" AS "id", COUNT(*) AS "logins" FROM "login" GROUP BY "user_id""#
    )
  }

  /// A `fileprivate` model nested in another type: no modifier on the generated members.
  @Table
  fileprivate struct Hidden {
    var id: Int
    var note: String
  }

  static func hiddenRoundTrip(on db: Database) async throws -> Bool {
    try await db.exec(raw: try Hidden.schema.createTableSQL())
    let inserted = try await db.query(raw: Hidden.insertSQL, binder: Hidden.insertBinder(Hidden.Draft(note: "n"))) {
      stmt,
      index,
      _ in try Hidden.read(from: stmt, startingAt: &index)
    }
    return inserted == [Hidden(id: 1, note: "n")]
  }
}

/// Two levels of nesting, `Self` in written types and `#Index<Self>`.
struct Forest {
  enum Deep {
    @Table
    struct Leaf {
      typealias RawID = Int
      var id: Self.ID
      var parentID: Self.ID?
      var label: String
      var weight: Int = Self.defaultWeight
      var children: [Self]
      static let defaultWeight = 3

      #Index<Self>(\.label)
      #Unique<Self>(\.label, \.weight, name: "uq_leaf")
    }
  }
}

// MARK: Shared key (`02` §11 `sharedKeyIsAForeignKey`, `05` §11 `sharedKeyToOne`)

@Table
struct FileMeta {
  var id: File.ID
  var note: String
  var file: File?
}

// MARK: Access levels (`01` §6.4)

@Table
public struct PublicNote {
  @Column(primaryKey: true) public var entryID: AuditEntry.ID
  @Column(primaryKey: true) public var slot: Int
  @Column(default: .value("")) public var text: String
  @Column(as: EpochMilliseconds.self) public var editedAt: Date?
  @Column(version: true) public var revision: Int
  @Transient public var isDirty: Bool = false
}

@View("v_public_note")
public struct PublicNoteView {
  public var id: Int
  public var text: String
  public static let definition: ViewDefinition = .sql(#"SELECT "slot" AS "id", "text" FROM "public_note""#)
}

@Table
package struct PackageNote {
  package typealias RawID = UUID
  package var id: ID
  package var text: String
  package var entryID: AuditEntry.ID?
  package var entry: AuditEntry?
}

@Table
private struct PrivateNote {
  typealias RawID = Int
  var id: ID
  var text: String
}

@Table
private struct FilePrivateNote {
  var id: String
  var text: String
}

enum HiddenNotes {
  @DatabaseActor
  static func roundTrip(on db: Database) async throws -> Bool {
    try await db.exec(raw: try PrivateNote.schema.createTableSQL())
    try await db.exec(raw: try FilePrivateNote.schema.createTableSQL())
    let first = try await db.query(
      raw: PrivateNote.insertSQL,
      binder: PrivateNote.insertBinder(PrivateNote.Draft(text: "a"))
    ) {
      stmt,
      index,
      _ in try PrivateNote.read(from: stmt, startingAt: &index)
    }
    let second = try await db.query(
      raw: FilePrivateNote.insertSQL,
      binder: FilePrivateNote.insertBinder(FilePrivateNote.Draft(id: "k", text: "b"))
    ) { stmt, index, _ in try FilePrivateNote.read(from: stmt, startingAt: &index) }
    return first == [PrivateNote(id: 1, text: "a")] && second == [FilePrivateNote(id: "k", text: "b")]
  }
}

// MARK: Key spellings (`02` §6.3 rule 5, §6.4 rule 6, §11 `integerKeySpellings`)

@Table struct KeyInt64 {
  typealias RawID = Int64
  var id: ID
  var note: String
}

@Table struct KeyInt32Column {
  @Column(primaryKey: true) var code: Int32
  var note: String
}

typealias SerialNumber = Int

@Table struct KeyAliasRaw {
  typealias RawID = SerialNumber
  var id: ID
  var note: String
}

@Table struct KeyAliasBare {
  var id: SerialNumber
  var note: String
}

@Table struct KeyForeignColumn {
  @Column(primaryKey: true) var userID: User.ID
  var note: String
}

@Table struct KeyQualifiedUUID {
  typealias RawID = Foundation.UUID
  var id: ID
  var note: String
}

@Table struct KeyAliasedUUID {
  typealias Key = UUID
  typealias RawID = Key
  var id: ID
  var note: String
}

@Table struct KeyBareUUID {
  var id: UUID
  var note: String
}

@Table struct KeyUUIDColumn {
  @Column(primaryKey: true) var token: UUID
  var note: String
}

/// `rawIDWithRedundantPrimaryKeyOnID`: expands like `@Column("pk") var id: ID`.
@Table struct KeyRenamed {
  typealias RawID = Int
  @Column("pk", primaryKey: true) var id: ID
  var note: String
}

// MARK: Names (`01` §6.8)

/// Columns named like the locals, parameters and static members of the generated code.
@Loom.Table
struct WideNames {
  typealias RawID = Int
  var id: ID
  var result: Int
  var qualifier: Int
  var index: Int
  var stmt: Int
  var value: Int
  var row: Int
  var draft: Int
  var rows: Int
  var database: Int
  var binder: Int
  var column: Int
  var patch: Int
  var isEmpty: Int
  var description: Int
  var tableName: Int
  var schema: Int
  var columns: Int
  var columnNames: Int
  var selectList: Int
  var foreignKeys: Int
  var read: Int
  var rowID: Int
  var hasRelationships: Int
  var loadRelationships: Int
  var insertSQL: Int
  var upsertSQL: Int
  var insertBinder: Int
  var updateBinder: Int
  var versionColumn: Int
  var primaryKeyColumns: Int
  var primaryKeyPredicate: Int
  var primaryKeyIsRowID: Int
}

/// Property names that need backticks (rule 5).
@Table
struct Escaped {
  typealias RawID = Int
  var id: ID
  var `default`: Int
  var `class`: String
  var `in`: String?
}

@Loom.View("v_escaped")
struct EscapedView {
  var `default`: Int
  static let definition: ViewDefinition = .sql(#"SELECT "default" FROM "escaped""#)
}
