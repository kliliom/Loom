import Foundation
import LoomCore

/// Errors raised by the ORM layer. LoomCore's `LoomError` is never wrapped except by the
/// constraint cases below and ``migrationFailed(name:underlying:)``. `CancellationError`,
/// `EncodingError` and `DecodingError` are never wrapped at all.
public enum LoomORMError: Error, Sendable {
  /// A by-key operation found no row. `entity` is the table or view name (`T.tableName`), `id`
  /// is `String(describing: id)`.
  case notFound(entity: String, id: String)

  /// An update with a version check matched the key but not the version; another writer changed
  /// the row first. Thrown by `update(row)` on types with `@Column(version: true)` and by the
  /// patch forms when `expectedVersion` is given. `entity` and `id` as for ``notFound``.
  case staleEntity(entity: String, id: String)

  /// `SQLITE_CONSTRAINT_UNIQUE` or `SQLITE_CONSTRAINT_PRIMARYKEY`. `columns` are the unquoted
  /// column names SQLite reported, in index order; empty when the message named an index
  /// instead of columns, which SQLite does for a unique index that has an expression among its
  /// columns (§6.1 rule 4).
  case uniqueViolation(table: String, columns: [String])

  /// A foreign-key constraint failed: `SQLITE_CONSTRAINT_FOREIGNKEY` (a child row without a
  /// parent, or a parent change that `NO ACTION` forbids), or `SQLITE_CONSTRAINT_TRIGGER`
  /// with the message `FOREIGN KEY constraint failed`, which is how SQLite reports
  /// `ON DELETE RESTRICT` and `ON UPDATE RESTRICT` (§6.1). SQLite names neither the
  /// constraint nor the row; `message` is its text. Raised by the statement that violates the
  /// constraint. Loom declares no deferred constraints. One added by a migration is checked
  /// when its transaction commits: inside `write {}` the `COMMIT` fails and surfaces as
  /// LoomCore's `LoomError`, unmapped; an autocommit statement is its own transaction, so
  /// the statement itself fails and is mapped to this case like an immediate one (§6.2).
  case foreignKeyViolation(message: String)

  /// `SQLITE_CONSTRAINT_NOTNULL`. A `NULL` reached a `NOT NULL` column — in practice only through
  /// a raw statement, a `Patch` on a nullable Swift property backing a non-null column, or a
  /// `DEFAULT` expression that evaluated to `NULL`.
  case notNullViolation(table: String, column: String)

  /// `SQLITE_CONSTRAINT_CHECK`. `message` is SQLite's text. For a check declared with
  /// `CONSTRAINT name CHECK (…)` it is the name. Checks declared with `@Table(checks:)` are
  /// unnamed, and for those it is the expression as written, with one exception SQLite makes:
  /// when the expression starts with a quoted identifier, the text is that identifier alone.
  /// `CHECK ("size" >= 0)` fails with `size`, and two checks that start with the same column
  /// give the same message; `CHECK (length("label") > 0)` fails with `length("label") > 0`
  /// (§6.1 rule 7).
  case checkViolation(message: String)

  /// Any other `SQLITE_CONSTRAINT_*` (`DATATYPE` on a `STRICT` table, `TRIGGER` from a
  /// `RAISE(ABORT)` in a user trigger, `ROWID`, `PINNED`, `VTAB`, `FUNCTION`, `COMMITHOOK`), or
  /// a constraint error without an extended code.
  case constraintViolation(message: String)

  /// A to-many property's child type declares no foreign key to the parent (05 §6.3). `parent`
  /// is the parent's table name, `property` the Swift property name.
  case unresolvedRelationship(parent: String, property: String)

  /// A to-many property's child type declares more than one foreign key to the parent and the
  /// property carries no `@Relation(inverse:)`. `candidates` are the child's column names.
  case ambiguousRelationship(parent: String, property: String, candidates: [String])

  /// A query created with `T.all()` was executed without `on:` and without a bound database.
  case unboundQuery

  /// DEBUG schema validation found differences between the live schema and `Schema` (09 §6).
  case schemaMismatch([SchemaDifference])

  /// A step of `migrate` threw. `name` is the migration's name, `Migrator.baselineName`
  /// (`"_loom_baseline"`) for the creation of a fresh database including its seed, or
  /// `Migrator.viewsName` (`"_loom_views"`) for the view pass. `underlying` is the original
  /// error: whatever the body threw, a `LoomError` from a statement, `BEGIN` or `COMMIT`
  /// (including `.busy`), ``foreignKeyViolation(message:)`` from the check after a body or
  /// after the seed, or, in DEBUG, ``schemaMismatch(_:)`` when the last pending migration
  /// left tables that differ from `Schema`. The step's transaction was rolled back and the
  /// migration log is unchanged by it; migrations the same run committed before this step
  /// stay committed. `CancellationError` is never wrapped (§6.7). ``isBusy(_:)`` tells whether the
  /// step failed on a lock.
  case migrationFailed(name: String, underlying: any Error)

  /// The log continues past the declared migrations: a newer build wrote the database. The
  /// names are the log's extra entries, in log order. Loom does not downgrade (09 §6.7).
  case unknownMigrations([String])

  /// The log and the `Migrator` disagree before the end of the declared list. At the first
  /// position where they differ the migrator lists `expected` and the log holds `found`: a
  /// migration that already shipped was renamed, removed or reordered, a new one was inserted
  /// before it, or the database comes from another branch of the code. A log that only
  /// continues past the list is ``unknownMigrations(_:)`` instead.
  case migrationHistoryMismatch(expected: String, found: String)

  /// The database holds tables or other objects but no migration log: Loom did not create it.
  /// Nothing was written to it: `Database.open` finds this out before it sets the journal
  /// mode, so the file is byte-for-byte what it was (10 §6.1). Adopting such a database is on
  /// the roadmap (09 §12).
  case unmanagedDatabase

  /// A request Loom refuses: outside 1.0's scope, unavailable in this configuration, or unsafe
  /// as written. `message` says which (§6.8 lists every use).
  case unsupported(String)
}

extension LoomORMError: LocalizedError {
  /// Human-readable description. Contains no column values. `notFound` and `staleEntity`
  /// contain the primary key (requirement 7).
  public var errorDescription: String? {
    switch self {
    case .notFound(let entity, let id):
      return "\(entity) with id \(id) was not found."
    case .staleEntity(let entity, let id):
      return "\(entity) with id \(id) was modified by another writer; reload and retry."
    case .uniqueViolation(let table, let columns):
      return columns.isEmpty
        ? "Unique constraint violated on \(table)."
        : "Unique constraint violated on \(table)(\(columns.joined(separator: ", ")))."
    case .foreignKeyViolation(let message):
      return "Foreign key constraint violated: \(message)."
    case .notNullViolation(let table, let column):
      return column.isEmpty
        ? "A NOT NULL constraint was violated on \(table)."
        : "\(table).\(column) must not be NULL."
    case .checkViolation(let message):
      return "Check constraint violated: \(message)."
    case .constraintViolation(let message):
      return "Constraint violated: \(message)."
    case .unresolvedRelationship(let parent, let property):
      return "\(parent).\(property): no foreign key to \(parent) found on the child type."
    case .ambiguousRelationship(let parent, let property, let candidates):
      return "\(parent).\(property): several foreign keys to \(parent) on the child type "
        + "(\(candidates.joined(separator: ", "))); add @Relation(inverse:)."
    case .unboundQuery:
      return "Query has no database; use db.from(T.self) or fetch(on:)."
    case .schemaMismatch(let differences):
      // `committedMigrations` is a note on the list, not a difference (09 §3.1).
      let count = differences.count { difference in
        if case .committedMigrations = difference { return false }
        return true
      }
      return (["Schema differs from the declared models (\(count) difference(s)):"] + differences.map(\.line))
        .joined(separator: "\n")
    case .migrationFailed(let name, let underlying):
      let text = Self.text(ofUnderlying: underlying)
      switch name {
      case Migrator.baselineName: return "Creating the database schema failed: \(text)"
      case Migrator.viewsName: return "Creating the views failed: \(text)"
      default: return "Migration \"\(name)\" failed: \(text)"
      }
    case .unknownMigrations(let names):
      return "Database was written by a newer build: it contains migrations this build does not know "
        + "(\(names.joined(separator: ", ")))."
    case .migrationHistoryMismatch(let expected, let found):
      return "Migration history differs from this build's list: expected \"\(expected)\" where the database has "
        + "\"\(found)\". A migration that already shipped was renamed, removed or reordered, or a new one was "
        + "inserted before it."
    case .unmanagedDatabase:
      return "Database has tables or other objects but no Loom migration log; Loom did not create it."
    case .unsupported(let message):
      return message
    }
  }

  /// The text of an embedded error. Never `localizedDescription`: for an error that is not a
  /// `LocalizedError` Foundation answers with a generic sentence and the cause is lost.
  ///
  /// Foundation's two coding errors are rendered here as the case and the number of components
  /// of the coding path. Their own description quotes the offending JSON value, and a path
  /// component can be a key of a stored dictionary, which is column data.
  static func text(ofUnderlying error: any Error) -> String {
    func describe(_ type: String, _ caseName: String, _ context: Swift.DecodingError.Context) -> String {
      let count = context.codingPath.count
      return "\(type).\(caseName) (coding path: \(count) \(count == 1 ? "component" : "components"))"
    }
    if let decoding = error as? DecodingError {
      switch decoding {
      case .typeMismatch(_, let context): return describe("DecodingError", "typeMismatch", context)
      case .valueNotFound(_, let context): return describe("DecodingError", "valueNotFound", context)
      case .keyNotFound(_, let context): return describe("DecodingError", "keyNotFound", context)
      case .dataCorrupted(let context): return describe("DecodingError", "dataCorrupted", context)
      @unknown default: return "DecodingError"
      }
    }
    if let encoding = error as? EncodingError {
      switch encoding {
      case .invalidValue(_, let context):
        let count = context.codingPath.count
        return "EncodingError.invalidValue (coding path: \(count) \(count == 1 ? "component" : "components"))"
      @unknown default: return "EncodingError"
      }
    }
    return (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
  }
}

extension LoomORMError: CustomStringConvertible {
  /// The case name, a colon, and the text of ``errorDescription``:
  /// `uniqueViolation: Unique constraint violated on user(email).`
  ///
  /// Declared so that `String(describing:)` and string interpolation print a text Loom
  /// composed. Without it Swift prints a reflection of the associated values, and for
  /// `migrationFailed` that includes the underlying error's own debug text.
  public var description: String {
    "\(caseName): \(errorDescription ?? "")"
  }

  private var caseName: String {
    switch self {
    case .notFound: return "notFound"
    case .staleEntity: return "staleEntity"
    case .uniqueViolation: return "uniqueViolation"
    case .foreignKeyViolation: return "foreignKeyViolation"
    case .notNullViolation: return "notNullViolation"
    case .checkViolation: return "checkViolation"
    case .constraintViolation: return "constraintViolation"
    case .unresolvedRelationship: return "unresolvedRelationship"
    case .ambiguousRelationship: return "ambiguousRelationship"
    case .unboundQuery: return "unboundQuery"
    case .schemaMismatch: return "schemaMismatch"
    case .migrationFailed: return "migrationFailed"
    case .unknownMigrations: return "unknownMigrations"
    case .migrationHistoryMismatch: return "migrationHistoryMismatch"
    case .unmanagedDatabase: return "unmanagedDatabase"
    case .unsupported: return "unsupported"
    }
  }
}

/// Manual conformance: `migrationFailed` compares `name` and `String(describing: underlying)`;
/// every other case compares its associated values. Good enough for tests and
/// `removeDuplicates`-style use; not an identity of the underlying error.
extension LoomORMError: Equatable {
  public static func == (lhs: LoomORMError, rhs: LoomORMError) -> Bool {
    switch (lhs, rhs) {
    case (.notFound(let lEntity, let lID), .notFound(let rEntity, let rID)):
      return lEntity == rEntity && lID == rID
    case (.staleEntity(let lEntity, let lID), .staleEntity(let rEntity, let rID)):
      return lEntity == rEntity && lID == rID
    case (.uniqueViolation(let lTable, let lColumns), .uniqueViolation(let rTable, let rColumns)):
      return lTable == rTable && lColumns == rColumns
    case (.foreignKeyViolation(let lMessage), .foreignKeyViolation(let rMessage)):
      return lMessage == rMessage
    case (.notNullViolation(let lTable, let lColumn), .notNullViolation(let rTable, let rColumn)):
      return lTable == rTable && lColumn == rColumn
    case (.checkViolation(let lMessage), .checkViolation(let rMessage)):
      return lMessage == rMessage
    case (.constraintViolation(let lMessage), .constraintViolation(let rMessage)):
      return lMessage == rMessage
    case (.unresolvedRelationship(let lParent, let lProperty), .unresolvedRelationship(let rParent, let rProperty)):
      return lParent == rParent && lProperty == rProperty
    case (
      .ambiguousRelationship(let lParent, let lProperty, let lCandidates),
      .ambiguousRelationship(let rParent, let rProperty, let rCandidates)
    ):
      return lParent == rParent && lProperty == rProperty && lCandidates == rCandidates
    case (.unboundQuery, .unboundQuery):
      return true
    case (.schemaMismatch(let lDifferences), .schemaMismatch(let rDifferences)):
      return lDifferences == rDifferences
    case (.migrationFailed(let lName, let lUnderlying), .migrationFailed(let rName, let rUnderlying)):
      return lName == rName && String(describing: lUnderlying) == String(describing: rUnderlying)
    case (.unknownMigrations(let lNames), .unknownMigrations(let rNames)):
      return lNames == rNames
    case (.migrationHistoryMismatch(let lExpected, let lFound), .migrationHistoryMismatch(let rExpected, let rFound)):
      return lExpected == rExpected && lFound == rFound
    case (.unmanagedDatabase, .unmanagedDatabase):
      return true
    case (.unsupported(let lMessage), .unsupported(let rMessage)):
      return lMessage == rMessage
    default:
      return false
    }
  }
}

extension LoomORMError {
  // PHASE 3 GAP: `constraintError(from:table:)` (`11-errors.md` §3), the mapping of SQLite
  // constraint failures to the constraint cases above, arrives with the write methods
  // (`13-roadmap.md` Phase 3). The cases and their descriptions are complete.

  /// Whether `error` reports lock contention: a `LoomError` whose `sqlite` code is `.busy`, or
  /// ``migrationFailed(name:underlying:)`` whose `underlying` is such a `LoomError`.
  ///
  /// A `Database.open` that meets another connection's lock fails in either shape, depending
  /// on which of its statements had to wait (§6.7). A caller that retries tests with this
  /// function and never with a message. `false` for every other error, including
  /// `CancellationError`.
  public static func isBusy(_ error: any Error) -> Bool {
    func isBusyLoomError(_ error: any Error) -> Bool {
      (error as? LoomError)?.sqlite == .busy
    }
    if isBusyLoomError(error) {
      return true
    }
    if case .migrationFailed(_, let underlying)? = error as? LoomORMError {
      return isBusyLoomError(underlying)
    }
    return false
  }
}
