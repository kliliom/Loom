# 09 — Schema and migrations

## 1. Purpose

This spec defines the schema metadata the macros emit, how it renders to DDL, the `Migrator` that brings a database file to the current schema, the value-based migration DSL, DEBUG-time validation of the live schema against the models, and the test helpers that keep migrations and models in step. The guiding rule is Room's and GRDB's: shipped migrations are never edited, renames are never guessed, and no table, column, index or row is dropped unless a migration says so or a developer asked for it in a DEBUG build. Views hold no data; the migrator sets them aside while migrations run and brings them to their current definitions afterwards.

## 2. Requirements

1. MUST: `@Table` emits a `TableSchema` from which `CREATE TABLE` and `CREATE INDEX` statements render deterministically.
2. MUST: tables are `STRICT` by default; storage types map to the STRICT set (`INTEGER`, `REAL`, `TEXT`, `BLOB`, `ANY`).
3. MUST: a table listed in `Schema` comes out the same whether a fresh install creates it or migrations build it, down to index names, the origin of each uniqueness rule and `AUTOINCREMENT`. Everything the macros can declare (`01` §3.5–3.6: columns, keys, single-column foreign keys, single- and multi-column indexes, unique indexes, `CHECK` constraints, and the table options `STRICT` and `WITHOUT ROWID`) is expressible in the migration DSL, by `createTable` and by `rebuildTable` alike, and `assertMigratedSchemaMatchesFresh` (§3.4) compares the two results strictly. `TableBuilder` can also produce what no model declares (a table-level `UNIQUE`, a composite foreign key); those are for tables outside `Schema`.
4. MUST: a fresh database is created directly from the current `Schema`; migrations are recorded as applied without being replayed, and the optional `seed` runs once.
5. MUST: every database Loom created carries a baseline row in `_loom_migrations`, so a database created while the app had no migrations is recognised later.
6. MUST: an existing database replays only the migrations not yet recorded in `_loom_migrations`, each in its own exclusive transaction, with `PRAGMA foreign_key_check` passing before the record is written.
7. MUST: the migration DSL is name-based, and `MigrationContext` gives a body no access to the `Database`. Bodies therefore cannot use `@Table` types, which describe the current schema, not the schema at that point in history.
8. MUST: the migrator refuses databases whose log contains migrations the app does not know.
9. MUST: after `migrate`, every view in `Schema` exists with its current `ViewDefinition`. A view whose stored SQL already equals the rendered definition is left untouched.
10. MUST: in DEBUG builds `migrate` validates the live schema against `Schema` and reports every difference in one `LoomORMError.schemaMismatch` (§6.3 rule 21).
11. MUST: no table, column, index or row is dropped, renamed or rebuilt automatically in release builds.
12. MUST: `foreign_keys`, `legacy_alter_table` and the double-quoted-string flags are returned to the values they had before `migrate`, also when a migration fails and when the calling task is cancelled.
13. MUST: `PRAGMA user_version` is written in the same transaction as the log rows, so it equals the number of applied migrations at every commit.
14. SHOULD: a `rebuildTable` helper implements SQLite's documented 12-step table rebuild.
15. SHOULD: test helpers verify that replaying migrations produces the same schema as a fresh install, and that the model has not changed without a migration.
16. MAY: `Schema.renderDDL()` prints the current DDL to seed a migration.
17. MUST: `migrate` runs with double-quoted string literals off and with `legacy_alter_table` off, the final rename of `rebuildTable` excepted (§6.11). `ALTER TABLE` then behaves as the SQLite documentation describes on every build, Apple's included, and a quoted name that matches no column is an error instead of a text constant.
18. MUST: no view exists while a migration body runs. Views that `Schema` does not list are put back unchanged when the body has finished (§6.12).
19. MUST: every transaction of `migrate` that writes reads the log again under its exclusive lock before it writes. A second connection that finds the work done treats the database as up to date. `migrate` MUST NOT write to a database it then refuses (§6.13).
20. MUST: `AlterTable.addColumn` refuses, before the `ALTER TABLE` runs, the column shapes that SQLite rejects only when the table has rows, and on a `STRICT` table a default of another storage class than the column's, which SQLite 3.54.0 rejects only when the table has rows and SQLite 3.43.2 does not reject at all (§6.15).
21. MUST: in DEBUG builds with `validateInDebug`, the last pending migration does not commit when the tables it leaves differ from `Schema`. Migrations the same run committed before it stay committed, and the error names them (§6.3 rule 21).
22. MUST: migration names are non-empty, unique within a `Migrator`, and do not start with `_loom_`.
23. MUST: every error `migrate` throws has the type and wrapping given in §8.
24. MUST: `MigrationContext`, `AlterTable`, `Migrator.migrate`, `validateSchema` and `hasCompletedMigrations`, and the functions of `MigrationTesting` are isolated to `DatabaseActor`. A step whose body awaits nothing but the DSL then holds the actor from `BEGIN` to `COMMIT` (§6.13 rule 47).
25. MUST: `MigrationContext.execute` and `fetch` refuse `BEGIN`, `COMMIT`, `END` and `ROLLBACK` before the statement is prepared; no call of the migration DSL can end the transaction of its step (§6.17 rule 57).
26. MUST: `AlterTable.dropColumn` refuses a column that is the child side of a foreign key before the `ALTER TABLE` runs, so a database built by a fresh install and one built by migrations accept the same later migration (§6.17 rule 58).
27. MUST: names of tables, views, indexes, triggers and columns are compared without regard to ASCII case, as SQLite resolves them; migration names are compared exactly (§6.18 rule 59).
28. MUST: with `foreignKeyCheck` set, a fresh install does not commit when a row `seed` wrote violates a foreign key, whatever the connection's `foreign_keys` setting (§6.9 rule 38).
29. MUST: a cancelled task gets `CancellationError` from `migrate`, never `.migrationFailed`, whatever error the interrupted step produced (§6.14 rule 48).
30. MUST: the strict comparison of `MigrationTesting` covers virtual tables and triggers, so a schema object that only a migration or only `seed` creates fails `assertMigratedSchemaMatchesFresh` (§6.16 rule 56, §6.19 rule 60).
31. MUST: an `INSTEAD OF` trigger survives every drop and re-creation of its view by the migrator, whatever case its `ON` clause spells the view's name in (§6.12 rule 43, §6.3 rule 19).

## 3. Public API

### 3.1 Metadata

```swift
import LoomCore

/// SQLite storage types valid in `STRICT` tables.
public enum SQLStorageType: String, Sendable, Hashable {
  case integer = "INTEGER", real = "REAL", text = "TEXT", blob = "BLOB", any = "ANY"

  /// Maps a LoomCore `defaultSQLStorageType` spelling to a STRICT type:
  /// `INTEGER`/`INT`/`BOOLEAN` → `.integer`; `REAL`/`DOUBLE`/`FLOAT` → `.real`; `TEXT` → `.text`;
  /// `BLOB` → `.blob`; anything else → `.any`.
  public static func strict(_ declared: String) -> SQLStorageType
}

/// `ON DELETE` / `ON UPDATE` actions.
public enum ForeignKeyAction: String, Sendable, Hashable {
  case noAction = "NO ACTION", restrict = "RESTRICT", setNull = "SET NULL", setDefault = "SET DEFAULT", cascade = "CASCADE"
}

/// One column of a table schema.
public struct ColumnSchema: Sendable, Hashable {
  public var name: String
  public var storage: SQLStorageType
  public var nullable: Bool
  /// Rendered verbatim after `DEFAULT`; a literal (`0`, `TRUE`, `1.0`, `'x'`, `X'dead'`) or a
  /// parenthesised expression. For a model column the macro fills it as `01` §6.9 says.
  public var defaultSQL: String?
  public var unique: Bool
  public var formerNames: [String]
  public init(name: String, storage: SQLStorageType, nullable: Bool, defaultSQL: String? = nil, unique: Bool = false, formerNames: [String] = [])
}

/// A foreign-key constraint. Exactly one of `target` and `targetTable` is set.
public struct ForeignKeySchema: Sendable {
  public var columns: [String]
  /// A Loom table record; `tableName` and `schema.primaryKey` are read when rendering.
  public var target: (any TableRecord.Type)?
  /// An explicit table name for `@Column(references: .table(_:column:))`.
  public var targetTable: String?
  /// Explicit target columns; `nil` means the target's primary key.
  public var targetColumns: [String]?
  public var onDelete: ForeignKeyAction
  public var onUpdate: ForeignKeyAction
  /// `false` for `@Column(index: false)`: no index is derived for these columns (§6.1 rule 6).
  public var index: Bool
  public init(columns: [String], target: any TableRecord.Type, targetColumns: [String]? = nil, onDelete: ForeignKeyAction = .restrict, onUpdate: ForeignKeyAction = .cascade, index: Bool = true)
  public init(columns: [String], targetTable: String, targetColumns: [String], onDelete: ForeignKeyAction = .restrict, onUpdate: ForeignKeyAction = .cascade, index: Bool = true)
}

/// An index. `name` defaults to `idx_<table>_<col1>_<col2>` or `uq_<table>_…` when unique.
public struct IndexSchema: Sendable, Hashable {
  public var columns: [String]
  public var unique: Bool
  public var name: String?
  public init(columns: [String], unique: Bool = false, name: String? = nil)
}

/// Everything needed to create and validate one table.
public struct TableSchema: Sendable {
  public var name: String
  /// Earlier names of the table (`@Table(_:formerly:)`). Read by `validateSchema` only: a
  /// missing table found under one of them is reported with `presentAs` (§6.4 rule 24).
  /// Nothing renames a table because of this list, and `rebuildTable` does not read it.
  public var formerNames: [String]
  public var columns: [ColumnSchema]
  public var primaryKey: [String]
  public var autoincrement: Bool
  public var foreignKeys: [ForeignKeySchema]
  /// Declared indexes, unique or not: `@Column(index: true)`, `#Index` and `#Unique` fill this.
  /// The entries a model declares are in source order of the struct body: that of
  /// `@Column(index: true)` at the position of its property, that of a freestanding `#Index`
  /// or `#Unique` at its own position (`01` §3.6). `@Column(unique: true)` adds no entry: it
  /// sets `ColumnSchema.unique` (§6.1 rule 5). Foreign-key indexes are not listed here either:
  /// `createIndexSQL()` derives them and renders them after the declared ones (§6.1 rule 6).
  public var indexes: [IndexSchema]
  /// Table-level `UNIQUE (…)` constraints. Only `TableBuilder.unique` produces these; on a
  /// model, `#Unique` expresses multi-column uniqueness as a unique index (§6.1 rule 5). The
  /// macros always pass `[]`.
  public var uniques: [[String]]
  /// `CHECK` expressions, rendered verbatim. `@Table(checks:)` fills this.
  public var checks: [String]
  public var strict: Bool
  public var withoutRowID: Bool

  public init(
    name: String,
    formerNames: [String] = [],
    columns: [ColumnSchema],
    primaryKey: [String] = [],
    autoincrement: Bool = false,
    foreignKeys: [ForeignKeySchema] = [],
    indexes: [IndexSchema] = [],
    uniques: [[String]] = [],
    checks: [String] = [],
    strict: Bool = true,
    withoutRowID: Bool = false
  )

  /// `CREATE TABLE …` for this table. Throws `LoomORMError.unsupported` when a foreign key
  /// targets a table record that has no primary key (§6.1 rule 4). With `strict == false` an
  /// `.any` column is rendered without a type name (§6.1 rule 7).
  public func createTableSQL() throws -> String
  /// One `CREATE INDEX` per entry in `indexes`, then one per foreign key whose `index` is true
  /// and whose columns no other index covers (§6.1 rule 6).
  public func createIndexSQL() -> [String]
}

/// How a view is defined.
public enum ViewDefinition: Sendable {
  /// Raw `SELECT` text (trusted, from source): one statement. Trailing whitespace and a
  /// terminating `;` are ignored (§6.3 rule 19).
  case sql(String)
  /// An unbound query; its `statement().sql` must have no bound parameters.
  case query(any SQLRenderable)
}

/// Something that renders to a `SQLStatement`. Unbound queries conform: `QueryProtocol`
/// (`03-query-dsl.md` §3.1) refines it.
public protocol SQLRenderable: Sendable {
  func statement() -> SQLStatement
}

/// The current schema of an application.
public struct Schema: Sendable {
  public var tables: [any TableRecord.Type]
  public var views: [any ViewRecord.Type]
  public init(tables: [any TableRecord.Type], views: [any ViewRecord.Type] = [])

  /// All `CREATE` statements in dependency order, as one script: each statement is followed by
  /// a line feed, `;` and a line feed (§6.1 rule 8). The same `Schema` renders the same text
  /// in every process. For seeding migrations and tests. Throws what `createTableSQL()` throws.
  public func renderDDL() throws -> String
}

/// One difference between the live database and `Schema`.
public enum SchemaDifference: Sendable, Hashable {
  /// `presentAs` is an entry of the table's `formerNames` under which a table exists in the
  /// database: a rename is pending (§6.4 rule 24). `nil` when there is none, and always `nil`
  /// in the strict comparison of `MigrationTesting`, which compares two databases.
  case missingTable(String, presentAs: String?)
  case extraTable(String)                                       // warning
  /// `presentAs` is a `formerNames` entry found in the table instead: a rename is pending.
  case missingColumn(table: String, column: String, presentAs: String?)
  case extraColumn(table: String, column: String)               // warning
  case columnType(table: String, column: String, expected: SQLStorageType, actual: String)
  case columnNullability(table: String, column: String, expectedNullable: Bool)
  case columnDefault(table: String, column: String, expected: String?, actual: String?)
  case primaryKey(table: String, expected: [String], actual: [String])
  /// The key's `AUTOINCREMENT` keyword is present where the model has none, or the reverse.
  case autoincrement(table: String, expected: Bool)
  /// A foreign-key constraint that one side has and the other lacks (§6.4 rule 24). `detail`
  /// names the constraint and the side that lacks it.
  case foreignKey(table: String, detail: String)
  /// No index or `UNIQUE` constraint with these columns and this uniqueness exists.
  case missingIndex(table: String, columns: [String], unique: Bool)
  case extraIndex(table: String, name: String)                  // warning
  /// An index with the model's name exists but covers other columns or differs in uniqueness.
  /// `detail` says what was found and what was expected.
  case indexDefinition(table: String, name: String, detail: String)
  case checks(table: String, expected: [String], actual: [String])
  case strict(table: String, expected: Bool)
  case withoutRowID(table: String, expected: Bool)
  case missingView(String)
  case extraView(String)                                        // warning
  case viewColumns(view: String, expected: [String], actual: [String])
  /// The view exists but SQLite cannot compile it: its definition names a table or column
  /// that does not exist. `message` is SQLite's text.
  case invalidView(view: String, message: String)
  /// A trigger that exists in one database and not in the other, or whose text differs;
  /// `detail` says which. Reported only by the strict comparison of `MigrationTesting`
  /// (§6.16); `validateSchema` does not look at triggers, because no model declares one.
  case trigger(table: String, name: String, detail: String)
  /// A virtual table whose stored `CREATE VIRTUAL TABLE` text, normalised, differs between the
  /// two databases. Reported only by the strict comparison of `MigrationTesting` (§6.16); a
  /// virtual table present in one database only is `missingTable`, with `presentAs` `nil`, or
  /// `extraTable`.
  case virtualTable(table: String, expected: String, actual: String)
  /// Not a difference but a note on the list it is in: the names of the migrations this run of
  /// `migrate` had committed, in the order they ran, before the DEBUG comparison inside the
  /// last pending migration failed (§6.3 rule 21). They are not rolled back, and the other
  /// differences may come from any of them. First element of the list when present. Never
  /// reported by `validateSchema` and never part of an unwrapped `.schemaMismatch`.
  case committedMigrations([String])

  /// `true` for differences that only add to what the model needs (extra tables, columns,
  /// indexes, views). The strict comparison of `MigrationTesting` treats these as failures too.
  /// `false` for `committedMigrations`.
  public var isWarning: Bool { get }
}
```

**`detail`.** The `detail` of `foreignKey`, `indexDefinition` and `trigger` is diagnostic text for the person who reads the failure. It is made of names and schema text and never holds a value of a row. The same two schemas give the same text, so two comparisons of an unchanged database return equal lists. Its wording is not specified: it is outside the promise `11` §6.9 makes for `errorDescription` texts, which covers the fixed part of the line `11` §3 prints for these cases and not the `detail` in it. Code does not parse `detail`, and a test matches these three differences by case, table and name (§6.4 rules 24 and 25, §6.16 rule 56).

### 3.2 Migrations

```swift
/// One named, append-only schema change.
public struct Migration: Sendable {
  public typealias Body = @DatabaseActor @Sendable (MigrationContext) async throws -> Void
  public let name: String
  public let body: Body
  /// `name` must be non-empty and must not start with `_loom_`, which is reserved for the
  /// migrator's own log rows and step names (precondition).
  public init(_ name: String, _ body: @escaping Body)
}

/// Brings a database to the current schema.
public struct Migrator: Sendable {
  /// What `seed` runs: a closure on the database, inside the creating transaction.
  public typealias Seed = @DatabaseActor @Sendable (Database) async throws -> Void

  /// `"_loom_baseline"`: the name of the baseline log row, and the `name` of
  /// `.migrationFailed` when creating a fresh database fails (§8).
  public static let baselineName: String
  /// `"_loom_views"`: the `name` of `.migrationFailed` when the view step fails (§8).
  public static let viewsName: String

  /// Append-only. Never reorder, rename or edit an entry that has shipped. Names must be
  /// unique; `migrate` checks this again because the array can be changed after `init`.
  public var migrations: [Migration]
  /// The current schema, used for fresh installs, views and validation.
  public var schema: Schema
  /// Runs once, on a fresh install, inside the transaction that creates the schema and after
  /// its tables, indexes and views exist. For what every installation needs and `Schema` does
  /// not create: rows (reference data, a default account) and schema objects `Schema` cannot
  /// describe (a virtual table such as an FTS5 index, a trigger). It sees the current schema,
  /// so it uses `@Table` types like any other code. Migration bodies do not run on fresh
  /// installs, so what they insert or create is not there: whatever `seed` provides, one
  /// migration provides for the databases that already exist (§6.9, §6.19).
  public var seed: Seed? = nil
  /// Run `PRAGMA foreign_key_check` after each migration body and after `seed`. Default `true`.
  public var foreignKeyCheck: Bool = true
  /// Validate the live schema while and after migrating, in DEBUG builds only (§6.3 rule 21).
  /// Default `true`.
  public var validateInDebug: Bool = true
  /// In DEBUG builds, lets `Database.open` delete and recreate a database whose tables do not
  /// validate or whose log does not match `migrations`, provided this `open` migrated nothing
  /// (`10` §6.1 step 5). Default `false`. Ignored in release builds, and by `migrate(_:)`
  /// called directly.
  public var eraseDatabaseOnSchemaChange: Bool = false

  /// Precondition: the names in `migrations` are unique.
  public init(migrations: [Migration], schema: Schema)

  /// Runs the algorithm in §6.3. Called by Loom's `Database.open` (`10` §6.1). Errors: §8.
  @DatabaseActor
  public func migrate(_ db: Database) async throws

  /// Compares the live schema with `schema`. Throws `.schemaMismatch` with every non-warning
  /// difference; warnings are returned. Reads only.
  @DatabaseActor @discardableResult
  public func validateSchema(_ db: Database) async throws -> [SchemaDifference]

  /// `true` when the log, without its baseline row, lists exactly the names of `migrations`
  /// in order. `false` in every other case: no log table, no rows, fewer rows, other names.
  /// Reads only, so it works on a read-only database, and it never creates the log table.
  @DatabaseActor
  public func hasCompletedMigrations(_ db: Database) async throws -> Bool
}
```

### 3.3 Migration DSL

```swift
/// The API available inside a migration body. Name-based: it holds no `Database` and offers no
/// way to reach one, so a body cannot use `@Table` types (Requirement 7).
///
/// Isolated to `DatabaseActor`, like the body that receives it. A call from the body does not
/// leave the actor, so a step that awaits nothing else runs from `BEGIN` to `COMMIT` with no
/// other task in between (§6.13 rule 47). The builder closures of `createTable` and
/// `rebuildTable` are called synchronously on the actor and need not be `@Sendable`.
@DatabaseActor
public struct MigrationContext: Sendable {
  /// `CREATE TABLE` from a builder, followed by the builder's indexes.
  public func createTable(_ name: String, strict: Bool = true, withoutRowID: Bool = false, _ build: (inout TableBuilder) -> Void) async throws
  /// `ALTER TABLE` operations.
  public func alterTable(_ name: String) -> AlterTable
  public func dropTable(_ name: String, ifExists: Bool = false) async throws
  public func createIndex(_ name: String, on table: String, columns: [String], unique: Bool = false, ifNotExists: Bool = false) async throws
  public func dropIndex(_ name: String, ifExists: Bool = false) async throws
  /// SQLite's table rebuild (§6.5), for changes `ALTER TABLE` cannot make. `copying` says where
  /// each column of the new table gets its values. A new column that no entry names gets its
  /// default; an old column that no entry reads is dropped. `strict` and `withoutRowID` are
  /// the options of the new table, as in `createTable`; they are not taken from the old one,
  /// so a table declared `@Table(strict: false)` or `@Table(withoutRowID: true)` is rebuilt
  /// with the same arguments (§6.5 rule 30, step 2).
  public func rebuildTable(_ name: String, strict: Bool = true, withoutRowID: Bool = false, _ build: (inout TableBuilder) -> Void, copying: [ColumnCopy]) async throws
  /// Creates a view that `Schema` does not list. Views of `Schema` are never created in a
  /// migration: the view step creates them from their current definitions (§6.3 rule 19).
  /// With `ifNotExists`, nothing happens when a view of that name exists or was set aside
  /// when the body started (§6.12).
  public func createView(_ name: String, sql: String, ifNotExists: Bool = false) async throws
  /// Drops a view for good: one this body created, or one that was set aside when the body
  /// started, which is then not put back (§6.12 rule 44). A raw `DROP VIEW` cannot do the
  /// latter, because no view exists while a body runs.
  public func dropView(_ name: String, ifExists: Bool = false) async throws
  /// Runs one statement. Interpolated values are bound, as in any `SQLStatement`. Throws
  /// `LoomORMError.unsupported` before the statement is prepared when it is `BEGIN`, `COMMIT`,
  /// `END` or `ROLLBACK`: the migrator owns the transaction (§6.17 rule 57). `SAVEPOINT`,
  /// `RELEASE` and `ROLLBACK TO` pass.
  public func execute(_ statement: SQLStatement) async throws
  /// Runs a multi-statement script through LoomCore `execScript`. The text is executed as is;
  /// it cannot bind values. The migrator owns the transaction: a `COMMIT`, `END` or `ROLLBACK`
  /// in the script is refused before it runs (`12` §6.6), and a `BEGIN` fails in SQLite because
  /// a transaction is already open. Either way the migration rolls back.
  ///
  /// Named differently from `execute(_:)` on purpose. With one name for both, a string literal
  /// with an interpolation would resolve to the `String` overload and splice the value into
  /// the SQL text.
  public func executeScript(_ script: String) async throws
  /// Reads rows during a data migration. Refuses transaction control as `execute(_:)` does.
  public func fetch<each V: Bindable>(_ statement: SQLStatement, as: (repeat each V).Type) async throws -> [(repeat each V)]
}

/// Builds a `TableSchema` by name.
public struct TableBuilder: Sendable {
  public mutating func column(_ name: String, _ storage: SQLStorageType, nullable: Bool = false, default: String? = nil, unique: Bool = false)
  public mutating func primaryKey(_ columns: String..., autoincrement: Bool = false)
  /// Adds the constraint and, like the macros, an index on `columns` unless one covers them
  /// (§6.1 rule 6). Pass `index: false` to leave the columns unindexed.
  public mutating func foreignKey(_ columns: [String], references table: String, columns targetColumns: [String], onDelete: ForeignKeyAction = .restrict, onUpdate: ForeignKeyAction = .cascade, index: Bool = true)
  /// A table-level `UNIQUE (…)` constraint. No model declares one: `#Unique` renders a unique
  /// index. On a table listed in `Schema` write `index(…, unique: true)` instead, otherwise
  /// `assertMigratedSchemaMatchesFresh` fails (§6.16 rule 56).
  public mutating func unique(_ columns: String...)
  public mutating func check(_ sql: String)
  /// An index named as the model names it: `idx_<table>_<cols>`, or `uq_<table>_<cols>` when
  /// unique, unless `name` is given.
  public mutating func index(_ columns: String..., unique: Bool = false, name: String? = nil)
}

/// One column of a rebuilt table and where its values come from.
public struct ColumnCopy: Sendable {
  /// The new column `to` receives the old column `from`.
  public static func column(_ from: String, to: String) -> ColumnCopy
  /// The new column `to` receives `sql`, an expression evaluated on each old row: for example
  /// `CAST("size" AS INTEGER)` to change a column's type in a `STRICT` table. Raw SQL
  /// (trusted, from source).
  public static func expression(_ sql: String, to: String) -> ColumnCopy
}

/// `ALTER TABLE` operations. Isolated to `DatabaseActor`, like `MigrationContext`.
@DatabaseActor
public struct AlterTable: Sendable {
  /// `ALTER TABLE … ADD COLUMN`. Throws `LoomORMError.unsupported` before the `ALTER TABLE`
  /// runs for three column shapes (§6.15): `nullable: false` without a non-`NULL` default and
  /// a default that is not a literal, both of which SQLite accepts only while the table is
  /// empty; and, on a `STRICT` table, a literal default of another storage class than
  /// `storage`, which SQLite 3.54.0 accepts only while the table is empty and SQLite 3.43.2
  /// accepts always, storing the value as it is. The first two need `rebuildTable`; the third
  /// needs a literal of the column's own class. SQLite appends the column: it is the table's
  /// last, wherever the model declares it (§6.9 rule 37).
  public func addColumn(_ name: String, _ storage: SQLStorageType, nullable: Bool = true, default: String? = nil) async throws
  /// Adds a foreign-key column the way the model renders one: `ADD COLUMN … REFERENCES "table"
  /// ("column") ON DELETE … ON UPDATE …`, then `CREATE INDEX "idx_<table>_<name>"` unless
  /// `index` is `false` (§6.1 rule 6). Two statements. The restrictions of the plain form
  /// apply. Existing rows receive the default; when that value has no parent row, the
  /// migrator's foreign-key check fails the migration. The constraint is stored inline on the
  /// column, where a fresh install stores a table constraint; the pragmas, validation and the
  /// strict comparison report the two alike (§6.15 rule 52).
  public func addColumn(_ name: String, _ storage: SQLStorageType, nullable: Bool = true, default: String? = nil, references table: String, column: String, onDelete: ForeignKeyAction = .restrict, onUpdate: ForeignKeyAction = .cascade, index: Bool = true) async throws
  /// SQLite 3.25+. Rewrites the name in the table's indexes and checks, in triggers, and in
  /// the `REFERENCES` clauses of child tables. No view text is rewritten, because no view
  /// exists while a body runs (§6.12); the view step creates the views of `Schema` from their
  /// current definitions.
  public func renameColumn(_ from: String, to: String) async throws
  /// SQLite 3.35+. Throws `LoomORMError.unsupported` before the `ALTER TABLE` runs when the
  /// column is the child side of a foreign key (§6.17 rule 58). SQLite decides that case by
  /// how the key was written: it refuses a column of a table-level `FOREIGN KEY` constraint,
  /// which is what a fresh install renders, and drops one whose `REFERENCES` clause is inline,
  /// which is what `addColumn(references:)` writes. SQLite also refuses a column that is part
  /// of the primary key, `UNIQUE`, indexed, named in a `CHECK`, in the `WHERE` of a partial
  /// index, in a generated column or in a trigger; a column that other tables reference is a
  /// key or `UNIQUE` column and is refused as such. Use `rebuildTable` for all of these.
  public func dropColumn(_ name: String) async throws
  /// Renames the table and rewrites the `REFERENCES` clauses of child tables and the triggers
  /// that mention it. This is SQLite's behaviour with `legacy_alter_table` off, which the
  /// migrator guarantees (§6.11).
  public func rename(to newName: String) async throws
}
```

### 3.4 Test support

Shipped as a separate library product `LoomTesting` (target `Sources/LoomTesting`, depends on `Loom` and on Swift Testing; for test targets only).

```swift
public enum MigrationTesting {
  /// A fresh in-memory database in the state a device is in after migrations `0..<count`:
  /// `initialSchema` executed as a script, the log with its baseline row, then each of those
  /// migrations applied by the migrator's own step (§6.16 rule 53). Never the fresh-install
  /// fast path, no view step, no validation, no `seed`. Insert the rows migration `count`
  /// should transform, then call ``applyNext(_:of:to:)``.
  @DatabaseActor
  public static func database(migrator: Migrator, initialSchema: String, applying count: Int) async throws -> Database

  /// Applies the next `count` migrations that `db`'s log does not hold, with the migrator's own
  /// step and nothing else (§6.16 rule 54).
  @DatabaseActor
  public static func applyNext(_ count: Int = 1, of migrator: Migrator, to db: Database) async throws

  /// Builds one database by replay (`initialSchema`, every migration, the view step) and one
  /// by a fresh install of `migrator.schema`, and compares the two strictly (§6.16 rule 56).
  /// Fails the test with the list of `SchemaDifference`s; extra tables, columns, indexes, views,
  /// triggers and virtual tables are failures too. `seed` runs on the fresh database, so what it
  /// creates must also come out of the replay (§6.19 rule 60).
  ///
  /// `laterSchemas` adds starting points: the DDL snapshot of a later release, keyed by the
  /// number of migrations that release declared. Each is replayed from as well, which covers
  /// databases that release created by its own fresh-install path.
  @DatabaseActor
  public static func assertMigratedSchemaMatchesFresh(_ migrator: Migrator, initialSchema: String, laterSchemas: [Int: String] = [:], sourceLocation: SourceLocation = #_sourceLocation) async throws

  /// Compares `migrator.schema.renderDDL()` with the text in `snapshotURL`. Fails when they
  /// differ, printing a diff; with `LOOM_UPDATE_SNAPSHOTS=1` rewrites the file instead.
  @DatabaseActor
  public static func assertNoPendingModelChanges(_ migrator: Migrator, snapshot snapshotURL: URL, sourceLocation: SourceLocation = #_sourceLocation) async throws
}

/// `sql` in the normalised form of `00-overview.md` (Conventions): whitespace runs collapsed to
/// one space, no space after `(` or before `)` and `,`, trimmed. Text inside string literals and
/// quoted identifiers is left alone. Test plans compare rendered SQL through this function.
public func normalizedSQL(_ sql: String) -> String
```

The four functions are isolated to `DatabaseActor`, like the `Migrator` methods they call. A test that is not isolated awaits them as it awaits any call on a `Database`; `normalizedSQL` is a pure function and is not isolated.

`initialSchema` is the DDL of the first shipped version, kept in the test target as a string or a resource (the output of `renderDDL()` at that time). Replay needs a starting point because there is no "001-initial" migration (§5.3). The snapshot file that `assertNoPendingModelChanges` maintains is that text for the current release; a project that keeps one copy per release has its `laterSchemas` for free.

## 4. Macro expansion

`@Table` emits `static let schema: TableSchema` (shown in `01` §4.1) and `@View` relies on the user's `static let definition`. Nothing else is generated here.

## 5. Generated SQL

### 5.1 Running example DDL (fresh install, dependency order)

The listings of this section end each statement with `;` on its last line, for reading. `renderDDL()` returns the same statements in the same order with the `;` on a line of its own (§6.1 rule 8).

```sql
CREATE TABLE "user" (
  "id" INTEGER PRIMARY KEY,
  "name" TEXT NOT NULL
) STRICT;

CREATE TABLE "file" (
  "id" BLOB NOT NULL,
  "path" TEXT NOT NULL,
  PRIMARY KEY ("id")
) STRICT;

CREATE TABLE "user_file" (
  "id" BLOB NOT NULL,
  "user_id" INTEGER NOT NULL,
  "file_id" BLOB NOT NULL,
  "size" INTEGER NOT NULL,
  "count" INTEGER NOT NULL,
  PRIMARY KEY ("id"),
  FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
  FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
) STRICT;
CREATE INDEX "idx_user_file_user_id" ON "user_file" ("user_id");
CREATE INDEX "idx_user_file_file_id" ON "user_file" ("file_id");

CREATE TABLE "attributes" (
  "id" INTEGER PRIMARY KEY,
  "user_file_id" BLOB NOT NULL,
  "key" TEXT NOT NULL,
  "value" TEXT NOT NULL,
  FOREIGN KEY ("user_file_id") REFERENCES "user_file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
) STRICT;
CREATE INDEX "idx_attributes_user_file_id" ON "attributes" ("user_file_id");

CREATE VIEW "v_custom_data" AS SELECT "key" AS "other_name" FROM "attributes";
```

`AuditEntry` from `01` §4.3:

```sql
CREATE TABLE "audit_log" (
  "id" INTEGER PRIMARY KEY,
  "created_at" TEXT DEFAULT (CURRENT_TIMESTAMP),
  "payload" TEXT NOT NULL,
  "actor" TEXT NOT NULL,
  "revision" INTEGER NOT NULL DEFAULT 0
) STRICT;
```

`Membership` (composite key, `02` §4.4). The key's own index serves lookups by `user_id`, so only `group_id` gets a foreign-key index (§6.1 rule 6):

```sql
CREATE TABLE "membership" (
  "user_id" INTEGER NOT NULL,
  "group_id" INTEGER NOT NULL,
  "role" TEXT NOT NULL,
  PRIMARY KEY ("user_id", "group_id"),
  FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
  FOREIGN KEY ("group_id") REFERENCES "group" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
) STRICT;
CREATE INDEX "idx_membership_group_id" ON "membership" ("group_id");
```

A model with table-level declarations (`01` §3.5):

```swift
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
```

```sql
CREATE TABLE "tag" (
  "id" INTEGER PRIMARY KEY,
  "owner_id" INTEGER NOT NULL,
  "label" TEXT NOT NULL,
  "created_at" REAL NOT NULL,
  FOREIGN KEY ("owner_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
  CHECK (length("label") > 0)
) STRICT;
CREATE UNIQUE INDEX "uq_tag_owner_id_label" ON "tag" ("owner_id", "label");
CREATE INDEX "idx_tag_created_at" ON "tag" ("created_at");
```

No `idx_tag_owner_id`: the unique index starts with `owner_id`.

### 5.2 Migrator statements

For a database created by release 1 of the running example and opened by release 3 (two pending migrations). `…` stands for the statements of the step named in the comment.

```sql
-- settings of the run (§6.11): read; changed only where they differ from what the run needs
PRAGMA foreign_keys;                    -- getForeignKeys(): 1
PRAGMA legacy_alter_table;              -- getLegacyAlterTable(): 0 on a connection Loom opened, so no statement follows.
                                        -- A connection LoomCore opened answers 1 on Apple's build: PRAGMA legacy_alter_table = 0
-- double-quoted string literals: getDoubleQuotedStringLiterals(), a C call and no statement (`12` §3.18);
-- setDoubleQuotedStringLiterals(dml: false, ddl: false) follows when either flag is on

-- classification (§6.2), the three statements inside one read {}
SELECT count(*) FROM "sqlite_schema" WHERE "name" NOT LIKE 'sqlite\_%' ESCAPE '\' AND "name" NOT LIKE '\_loom\_%' ESCAPE '\';
SELECT count(*) FROM "sqlite_schema" WHERE "type" = 'table' AND "name" = '_loom_migrations';
SELECT "name", "position" FROM "_loom_migrations" ORDER BY "position";      -- only when the table exists

-- one pending migration (§6.3 rule 17); the block repeats per migration
PRAGMA foreign_keys = 0;                -- setForeignKeys(false), once, before the first pending migration
BEGIN EXCLUSIVE TRANSACTION;            -- db.transaction(kind: .exclusive)
SELECT "name", "position" FROM "_loom_migrations" ORDER BY "position";      -- must still be what the plan was made on (§6.13)
SELECT "type", "name", "tbl_name", "sql" FROM "sqlite_schema"
  WHERE "type" = 'view' OR ("type" = 'trigger' AND "tbl_name" COLLATE NOCASE IN (SELECT "name" FROM "sqlite_schema" WHERE "type" = 'view'))
  ORDER BY "rowid";                     -- views and their INSTEAD OF triggers, set aside (§6.12). "tbl_name" holds the
                                        -- spelling of the trigger's ON clause, hence COLLATE NOCASE; it is selected
                                        -- because it says which view a trigger belongs to (rules 43 and 44)
DROP VIEW "v_custom_data";              -- one per view; none exists for "001" in this history
…                                       -- the body
CREATE VIEW "v_custom_data" AS …;       -- each view that was set aside, with its original text, then its triggers
SELECT "table", "rowid", "parent", "fkid" FROM pragma_foreign_key_check;   -- must return no rows
INSERT INTO "_loom_migrations" ("name", "position", "applied_at") VALUES (?, ?, ?);   -- position = index in Migrator.migrations
PRAGMA user_version = 1;                -- position + 1
COMMIT TRANSACTION;

-- view step (§6.3 rule 19). It reads with the set-aside statement, so it has the text of every trigger
-- that DROP VIEW removes
SELECT "type", "name", "tbl_name", "sql" FROM "sqlite_schema"
  WHERE "type" = 'view' OR ("type" = 'trigger' AND "tbl_name" COLLATE NOCASE IN (SELECT "name" FROM "sqlite_schema" WHERE "type" = 'view'))
  ORDER BY "rowid";
BEGIN EXCLUSIVE TRANSACTION;            -- only when a stored text differs from the rendered one
SELECT "name", "position" FROM "_loom_migrations" ORDER BY "position";      -- must be the baseline row and the declared list (§6.13)
SELECT "type", "name", "tbl_name", "sql" FROM "sqlite_schema" WHERE …;      -- the same statement again; the step works from this reading
DROP VIEW IF EXISTS "v_custom_data";
CREATE VIEW "v_custom_data" AS SELECT "key" AS "other_name" FROM "attributes";
…                                       -- CREATE TRIGGER, original text, for each INSTEAD OF trigger the dropped view had
COMMIT TRANSACTION;

-- end of the run, after the view step and the DEBUG validation, also on failure and cancellation:
-- clearStatementCache() when a step of the run committed (rule 18; a call, no statement), then
-- every setting the run changed (§6.11 rule 42)
PRAGMA foreign_keys = 1;                -- the value read at the start
```

A fresh install replaces the migration blocks with one transaction:

```sql
BEGIN EXCLUSIVE TRANSACTION;
…                                       -- classification again (§6.13)
CREATE TABLE IF NOT EXISTS "_loom_migrations" (
  "name" TEXT PRIMARY KEY NOT NULL,
  "position" INTEGER NOT NULL,
  "applied_at" REAL NOT NULL
) STRICT;
…                                       -- §5.1: tables, indexes, views
…                                       -- seed
SELECT "table", "rowid", "parent", "fkid" FROM pragma_foreign_key_check;   -- only with a seed and foreignKeyCheck; must return no rows
INSERT INTO "_loom_migrations" ("name", "position", "applied_at") VALUES ('_loom_baseline', -1, ?);
INSERT INTO "_loom_migrations" ("name", "position", "applied_at") VALUES (?, ?, ?);   -- one per migration
PRAGMA user_version = 2;                -- migrations.count
COMMIT TRANSACTION;
```

### 5.3 Worked migrations

The running example reached its present shape in three releases:

| Release | Model change | Migration |
|---|---|---|
| 1 | `User`, `File`, `UserFile` | none; `migrations` is empty |
| 2 | adds `Attributes` and the view `CustomerEvent` | `001-create-attributes` |
| 3 | attribute keys become case-insensitive | `002-lowercase-attribute-keys` (data only) |

```swift
let migrator = Migrator(
  migrations: [
    Migration("001-create-attributes") { m in
      try await m.createTable("attributes") { t in
        t.column("id", .integer)
        t.column("user_file_id", .blob)
        t.column("key", .text)
        t.column("value", .text)
        t.primaryKey("id")
        t.foreignKey(["user_file_id"], references: "user_file", columns: ["id"])   // also creates idx_attributes_user_file_id
      }
      // The view "v_custom_data" is not created here: the migrator brings views to their
      // definitions after the last migration (§6.3 rule 19).
    },
    Migration("002-lowercase-attribute-keys") { m in
      try await m.execute(#"UPDATE "attributes" SET "key" = lower("key")"#)
    },
  ],
  schema: Schema(tables: [User.self, File.self, UserFile.self, Attributes.self], views: [CustomerEvent.self]))
```

There is no "001-initial": fresh installs create the schema directly, and the first shipped version of the app has an empty `migrations` array. A database created by release 1 holds only the baseline row; opening it with release 3 applies both migrations. `assertMigratedSchemaMatchesFresh` passes for this history because `001` produces exactly the table and index the model renders.

"002" shows what the run's settings are for. Misspelt as `lower("kee")`, the statement fails with an error whose message starts `no such column` and the migration rolls back. On a connection with SQLite's defaults it would succeed and set every key to the text `kee` (§6.11 rule 41).

Further shapes, shown on their own because they are not part of the running example's history. Each needs the model change named beside it, otherwise DEBUG validation and `assertMigratedSchemaMatchesFresh` fail.

```swift
// Rename a column. Model: `@Column("label", formerly: ["key"]) var label: String` on Attributes,
// and the view definition selects "label". The view of release 3 still says "key"; it is set
// aside while the body runs and replaced by the new definition in the view step.
Migration("003-rename-attributes-key-to-label") { m in
  try await m.alterTable("attributes").renameColumn("key", to: "label")
}

// Split a column, which ALTER TABLE cannot do. Model: User gets `firstName` and `lastName`
// (both `@Column(default: .value(""))`) instead of `name`.
Migration("004-split-user-name") { m in
  try await m.rebuildTable("user", { t in
    t.column("id", .integer)
    t.column("first_name", .text, default: "''")
    t.column("last_name", .text, default: "''")
    t.primaryKey("id")
  }, copying: [.column("id", to: "id"), .column("name", to: "last_name")])
  try await m.execute(#"UPDATE "user" SET "first_name" = substr("last_name", 1, instr("last_name", ' ') - 1), "last_name" = substr("last_name", instr("last_name", ' ') + 1) WHERE instr("last_name", ' ') > 0"#)
}

// Add a relationship column. Model: `var ownerID: User.ID?` as the last property of File. The
// column, its constraint and idx_file_owner_id validate and compare as a fresh install's do; the
// stored CREATE TABLE text carries the constraint inline on the column (§6.15 rule 52).
Migration("005-file-owner") { m in
  try await m.alterTable("file").addColumn("owner_id", .integer, references: "user", column: "id")
}

// Change a column's type, which needs a rebuild in a STRICT table. Model: `var size: Int` on
// UserFile where a text column was shipped by mistake.
Migration("006-user-file-size-as-integer") { m in
  try await m.rebuildTable("user_file", { t in
    t.column("id", .blob)
    t.column("user_id", .integer)
    t.column("file_id", .blob)
    t.column("size", .integer)
    t.column("count", .integer)
    t.primaryKey("id")
    t.foreignKey(["user_id"], references: "user", columns: ["id"])
    t.foreignKey(["file_id"], references: "file", columns: ["id"])
  }, copying: [.column("id", to: "id"), .column("user_id", to: "user_id"), .column("file_id", to: "file_id"),
               .expression(#"CAST("size" AS INTEGER)"#, to: "size"), .column("count", to: "count")])
}
```

Adding a `NOT NULL` column to an existing table needs either a literal default on the model (`@Column(default:)`, so both paths render `DEFAULT …`) or a rebuild. `addColumn` refuses a `NOT NULL` column without a default, a non-literal default and, on a `STRICT` table, a default of the wrong storage class before the `ALTER TABLE` runs (§6.15), and a default that exists only in the migration is a `columnDefault` difference.

What `Schema` cannot describe is created twice, with one text (§6.19 rule 60). A full-text index over a model `Note` (`id`, `title`, `body`) and the triggers that keep it current:

```swift
let noteSearch = #"""
  CREATE VIRTUAL TABLE "note_fts" USING fts5("title", "body", content='note', content_rowid='id');
  CREATE TRIGGER "note_ai" AFTER INSERT ON "note" BEGIN
    INSERT INTO "note_fts" ("rowid", "title", "body") VALUES (NEW."id", NEW."title", NEW."body");
  END;
  CREATE TRIGGER "note_ad" AFTER DELETE ON "note" BEGIN
    INSERT INTO "note_fts" ("note_fts", "rowid", "title", "body") VALUES ('delete', OLD."id", OLD."title", OLD."body");
  END;
  CREATE TRIGGER "note_au" AFTER UPDATE ON "note" BEGIN
    INSERT INTO "note_fts" ("note_fts", "rowid", "title", "body") VALUES ('delete', OLD."id", OLD."title", OLD."body");
    INSERT INTO "note_fts" ("rowid", "title", "body") VALUES (NEW."id", NEW."title", NEW."body");
  END;
  """#

let searchMigrator: Migrator = {
  var migrator = Migrator(
    migrations: [
      // Databases that exist: create the objects, then index the rows that are already there.
      Migration("007-note-search") { m in
        try await m.executeScript(noteSearch)
        try await m.execute(#"INSERT INTO "note_fts" ("note_fts") VALUES ('rebuild')"#)
      }
    ],
    schema: Schema(tables: [Note.self]))
  // Fresh installs: the same text. There are no rows yet; the triggers index what comes later.
  migrator.seed = { db in
    try await db.execScript(noteSearch)
  }
  return migrator
}()
```

Both paths end with the same `sqlite_schema` rows for `note_fts`, its four shadow tables and the three triggers, which is what `assertMigratedSchemaMatchesFresh` compares (§6.16 rule 56).

### 5.4 The table rebuild for "004"

The step numbers are those of https://www.sqlite.org/lang_altertable.html#otheralter. Steps 1, 2, 10, 11 and 12 belong to the migrator; `rebuildTable` runs 3 to 9.

```sql
-- step 1: PRAGMA foreign_keys = 0, by the migrator, before the transaction
-- step 2: BEGIN EXCLUSIVE TRANSACTION, by the migrator. Every view was set aside when the body started (§6.12).
-- step 3: remember the table's indexes and triggers, and its AUTOINCREMENT high-water mark
SELECT "type", "name", "sql" FROM "sqlite_schema" WHERE "tbl_name" = ? COLLATE NOCASE AND "type" IN ('index', 'trigger') AND "sql" IS NOT NULL;
SELECT "seq" FROM "sqlite_sequence" WHERE "name" = ? COLLATE NOCASE;   -- only when "sqlite_sequence" exists
-- step 4: new table under a temporary name, without indexes, with the table options of the call
--         (here the defaults: STRICT, a rowid table)
CREATE TABLE "user_loom_new" ("id" INTEGER PRIMARY KEY, "first_name" TEXT NOT NULL DEFAULT '', "last_name" TEXT NOT NULL DEFAULT '') STRICT;
-- step 5: copy
INSERT INTO "user_loom_new" ("id", "last_name") SELECT "id", "name" FROM "user";
-- step 6: drop old
DROP TABLE "user";
-- step 7: rename, with legacy_alter_table on for this one statement (§6.5 rule 30)
PRAGMA legacy_alter_table = 1;
ALTER TABLE "user_loom_new" RENAME TO "user";
PRAGMA legacy_alter_table = 0;
-- step 8: the builder's indexes (none here), then each remembered index whose name is still free
--         (names compared without regard to ASCII case, rule 59), then each remembered trigger, with their original SQL
-- step 8, check: every trigger on the table must still compile. EXPLAIN compiles a statement and runs none of it.
EXPLAIN INSERT INTO "user" DEFAULT VALUES;
EXPLAIN UPDATE "user" SET "id" = "id", "first_name" = "first_name", "last_name" = "last_name";
EXPLAIN DELETE FROM "user";
-- step 9: views are put back by the migrator when the body has finished (§6.12 rule 44)
-- step 10: foreign key check, by the migrator, after the body
-- step 11: COMMIT, by the migrator; step 12: PRAGMA foreign_keys restored by the migrator
```

Step 6 depends on LoomCore's authorizer exempting drops from its truncate rule (`12` §6.2 rule 13). Without that exemption `DROP TABLE` is a silent no-op while change tracking is installed and step 7 fails.

## 6. Semantics and edge cases

### 6.1 DDL rendering rules

1. Column order is declaration order. Each column renders `"name" TYPE [NOT NULL] [UNIQUE] [DEFAULT …]`.
2. A single-column `Int`-family key renders inline as `"id" INTEGER PRIMARY KEY` (rowid alias), with `AUTOINCREMENT` appended only when `autoincrement` is set. Every other key renders as a table-level `PRIMARY KEY (…)` after the columns, and its columns render `NOT NULL` regardless of optionality (SQLite would otherwise allow NULL keys in rowid tables). The inline rowid alias renders without `NOT NULL`: SQLite never stores NULL there, since inserting NULL assigns the next rowid, and `pragma_table_info` reports `notnull = 0` for it (rule 24). The decision is made from the key column's storage, not from the model's `primaryKeyIsRowID`: a key typed with another record's integer id (`var id: User.ID`) renders inline as well, although Loom binds that key explicitly and does not treat it as a rowid (`02` §6.4 rule 6).
3. Table options render after the closing parenthesis, comma-separated, in the fixed order `WITHOUT ROWID`, `STRICT`: `) STRICT`, `) WITHOUT ROWID`, or `) WITHOUT ROWID, STRICT`. SQLite accepts either order; Loom fixes one so the text is deterministic.
4. Foreign keys render as table constraints after the primary key: `FOREIGN KEY (cols) REFERENCES "target" (cols) ON DELETE x ON UPDATE y`. A `TableRecord` target resolves `tableName` and, when `targetColumns` is nil, `schema.primaryKey`; a target whose `schema.primaryKey` is empty throws `LoomORMError.unsupported` at render time (`02` §6.9), which is why `createTableSQL()` and `renderDDL()` are throwing.
5. `CHECK (…)` constraints render from `checks`, after the foreign keys, in declaration order. `UNIQUE (…)` table constraints render from `uniques`. The macros never fill `uniques`: `#Unique` becomes a unique *index*, because an index can be added and dropped by a migration without rebuilding the table, and a table constraint cannot. `@Column(unique: true)` renders inline `UNIQUE` on the column.
6. Indexes: every `IndexSchema` renders `CREATE [UNIQUE] INDEX "name" ON "table" (cols)`. In addition the columns of each foreign key get an index named `idx_<table>_<cols>`, derived when the DDL is rendered, unless the key's `index` is `false` (`@Column(index: false)`) or the columns are already a leading prefix of the primary key, of a `uniques` entry, of a `unique` column, or of a declared index. The rule lives in `TableSchema`, so models, `TableBuilder` and validation share one implementation. A prefix is enough: SQLite uses the leading columns of a wider index for the parent-delete scan. `createIndexSQL()` returns the declared indexes first, in the order of `indexes`, which for a model is source order (§3.1), and the derived ones after them, in the order of `foreignKeys`.
7. STRICT mapping: `Bool` (`BOOLEAN`) and `Date` (`DOUBLE`) columns become `INTEGER` and `REAL`. `CAST` expressions in LoomCore still use the LoomCore spelling, which SQLite accepts (`CAST(x AS DOUBLE)` has REAL affinity). A custom `Bindable` with an unknown spelling becomes `ANY`, which STRICT accepts and stores untouched. In a table with `strict: false`, an `.any` column renders with no type name at all: outside STRICT tables `ANY` is an ordinary type name with NUMERIC affinity, under which the text `'00123'` is stored as the integer `123`, while a column without a type name has BLOB affinity and stores every value as given. `pragma_table_info` reports an empty type for such a column, which `SQLStorageType.strict` maps to `.any` (rule 24).
8. Statement order for a fresh install: tables are topologically sorted by foreign-key targets, and the sort is stable. The next table is always the first one in the order of `Schema.tables` that is not placed yet and whose foreign-key targets are all placed. A target is matched by table name (§6.18 rule 59); the table itself and a table that `Schema` does not list do not count as targets, so a self-reference imposes no order. When no table qualifies, the remaining ones reference each other in a cycle, and the first of them in the order of `Schema.tables` is placed. Any order creates the tables, because SQLite resolves `REFERENCES` by name at statement time, not at `CREATE` time; the order is fixed so that the same `Schema` renders the same text in every process. The snapshot of `assertNoPendingModelChanges` compares that text (§3.4), and an order taken from a `Set` or a `Dictionary` differs from one launch to the next. Each table is followed by its indexes in the order of `createIndexSQL()`; views come last, in the order of `Schema.views` (rule 19).

   `renderDDL()` writes each statement followed by a line feed, `;` and a line feed, and nothing else. The terminator stands on a line of its own because the text of a view may end in a `--` comment, which rule 19 keeps: a `;` on the same line would belong to the comment, and the next statement would run into this one (`near "CREATE": syntax error`). SQLite stores a `CREATE INDEX` statement, and a `CREATE TABLE` statement that ends in a table option (`STRICT`, `WITHOUT ROWID`), with the white space that precedes its `;`. Such a table or index created by executing this script therefore has a stored text that ends in a line feed, and the same object created by a fresh install, which executes the statements one at a time (rule 15), has none. A table without a table option and a view are stored without trailing white space either way. No comparison of this spec reads the difference: tables are compared through the pragmas and the scanner of rule 26, which works on tokens, and the strict comparison normalises the index texts it compares (§6.16 rule 56). Measured on Apple's SQLite 3.54.0.
9. Identifiers are quoted with `quotedSQLIdentifier` (`12` §3.6).

### 6.2 Classifying the database

10. `migrate` classifies the database from three reads made inside one `read {}`, so they see one snapshot (§5.2): the number of objects in `sqlite_schema` whose name starts with neither `sqlite_` nor `_loom_` (tables, indexes, views and triggers alike; the shadow tables of a virtual table are tables), whether the table `_loom_migrations` exists, and, when it does, its rows ordered by `position`. Nothing is written. The database is in one of three states:
    - **Fresh:** the log has no rows, because the table is missing or empty, and there is no other object.
    - **Loom-managed:** the log has at least one row. A database Loom created always has the baseline row `_loom_baseline` at position `-1`, even when `migrations` was empty at that time.
    - **Unmanaged:** the log has no rows but other objects exist. Loom did not create this database. `migrate` throws `LoomORMError.unmanagedDatabase` and has written nothing: the log table is created only inside the transaction of a fresh install (rule 15), never on its own. Adopting such a database is on the roadmap (§12).

    `Database.open` makes this classification itself, before it sets the journal mode, and throws `.unmanagedDatabase` from there, so that an unmanaged file is not even switched to WAL (`10` §6.1 step 2.2). `migrate` classifies again all the same: it is also called by hand, and the file can change between the two reads.
11. The baseline row is what lets release 1 of an app ship with `migrations: []` and release 2 add the first migration: without it, a release 1 database would have an empty log and look unmanaged.

### 6.3 `migrate(_:)` algorithm

12. If `db.isInTransaction` (the calling task is inside a transaction, `12` §3.8), throw `LoomORMError.unsupported("migrate must not run inside a transaction")`; `foreign_keys` cannot be toggled inside one. A transaction held by another task is not an error: `migrate`'s statements wait for it at the gate.
13. If `db.isReadOnly` (`12` §3.9), throw `LoomORMError.unsupported("migrate on a read-only database")`. `Database.open` does not call `migrate` for read-only databases, and it refuses a write-protected file that was opened without `readOnly` before it reaches the migrator (`10` §6.1 steps 1 and 4), so through `open` this rule is never met.
14. Check the names of `migrations` (non-empty, unique, none starting with `_loom_`; a violation is a precondition failure, as in the initializers). Apply the settings of the run (§6.11 rule 40). Classify (§6.2). An unmanaged database throws here.
15. **Fresh:** render `schema.renderDDL()` first, which is tables, their indexes, then views, the views with the text rule 19 renders; an `.unsupported` thrown by the rendering (rule 4, rule 19) propagates unchanged, and nothing has been started. Then, inside `db.transaction(kind: .exclusive)`: classify again (§6.13 rule 46); `CREATE TABLE IF NOT EXISTS "_loom_migrations"`; run every rendered statement, one at a time and without the terminator `renderDDL()` puts after it (§6.1 rule 8); run `seed` if set; if `seed` is set and `foreignKeyCheck` is `true`, run `foreignKeyCheck()`, whose rows throw the error of rule 17, step 5 (§6.9 rule 38); insert the baseline row and one log row per migration with `position` = index and `applied_at` = now; `setUserVersion(Int32(migrations.count))`. No migration body runs. Continue with the view step (rule 19), which finds every view as rendered and writes nothing.
16. **Loom-managed:** compare the log, without the baseline row, with `migrations.map(\.name)`, position by position. When the log is a prefix of the list, the rest of the list is pending. When the list is a proper prefix of the log, a newer build wrote the database: throw `.unknownMigrations` with the log's extra names (§6.7). Otherwise the two differ at some position: throw `.migrationHistoryMismatch(expected:found:)` with the list's name and the log's name at the first such position. That is a shipped migration that was renamed, removed or reordered, or a database from another branch of the code.
17. **Pending migrations.** `setForeignKeys(false)` once, before the first. Then, for each pending migration in order, one `transaction(kind: .exclusive)` that does the following and nothing else:
    1. reads the log again and compares it with the plan (§6.13 rule 46);
    2. sets every view aside (§6.12 rule 43);
    3. runs `body(MigrationContext)`;
    4. puts the views back (§6.12 rule 44);
    5. if `foreignKeyCheck`, runs `foreignKeyCheck()`; any row throws `LoomORMError.foreignKeyViolation(message:)` with the message `foreign key check failed: <total> rows; (<table>, <rowid>, <parent>), (<table>, <rowid>, <parent>), …`. `<total>` is the number of rows the check returned, and `<total> rows` reads `1 row` for one. At most ten triples follow, in the order SQLite reported the rows, joined by `, `; when there are more than ten rows, `, …` follows the tenth triple. `<table>` and `<parent>` are the SQL names without quotes. `<rowid>` is the decimal rowid, or `-` for a row of a `WITHOUT ROWID` table, for which SQLite reports `NULL`. One orphan in `attributes` gives `foreign key check failed: 1 row; (attributes, 7, user_file)`. The order in which SQLite reports rows of different tables is not the same on 3.54.0 and 3.43.2, so nothing depends on it;
    6. in DEBUG builds, for the last pending migration, compares the tables with `Schema` (rule 21);
    7. inserts the log row and calls `setUserVersion(Int32(position + 1))`.

    An error in any of these, or from `BEGIN` or `COMMIT`, rolls the transaction back and is thrown as `.migrationFailed(name:underlying:)` (§6.14 rule 48). The log and `user_version` are untouched, earlier migrations of the run stay committed, and later ones are not attempted. Whatever the outcome of the loop, `foreign_keys` and the other settings of the run are restored when `migrate` ends, not between its steps (§6.11 rule 42).
18. **Statement cache.** This rule describes the end of the run; after rule 15 or rule 17 the algorithm continues with rule 19. `clearStatementCache()` is called at most once per `migrate`: after the view step and the DEBUG validation, or after the error that ended the run, and immediately before the settings are restored (§6.11 rule 42). It is called only when a step of the run committed, that is the fresh install, a migration or the view step; a run that committed nothing leaves the cache as it is. The call is synchronous and cannot throw, so it has this one place on the success path, the failure path and the cancellation path. Reason: DDL changed and the run's own statements are one-off. LoomCore re-prepares a stale statement on `SQLITE_SCHEMA` anyway, but clearing is cheap, avoids one retry per statement and frees the slots.
19. **Views.** Read every view of `main` and every trigger attached to a view with the statement that sets views aside (§5.2, §6.12 rule 43); the triggers are read because `DROP VIEW` removes them. For each `ViewRecord` in `schema.views`, in the order given (a view that depends on another must be listed after it), render `CREATE VIEW "name" AS <definition>`. The stored view of a record is the one whose name equals `tableName` without regard to ASCII case (§6.18 rule 59).
    - A `.sql` definition is used up to its first `;` that stands outside string literals, quoted identifiers and comments, with trailing whitespace removed; the scanner of rule 26 finds that position. Anything but whitespace and comments after that `;` throws `.unsupported("view definition must be one SELECT statement")`. `.query` definitions render `statement()`; a statement with binders throws `.unsupported("view definitions cannot bind parameters")`.
    - SQLite stores a view as `CREATE VIEW "name" AS` followed by the text as written, without the terminating `;` and without trailing whitespace. The rendered text has that form, so stored and rendered texts are equal exactly when the definition is unchanged.
    - If the stored `sql` equals the rendered text, do nothing. Otherwise `DROP VIEW IF EXISTS` and `CREATE VIEW`, followed by the `INSTEAD OF` triggers the dropped view had, with their original text. All drops and creates of one run share one `transaction(kind: .exclusive)`; when no view differs, no transaction is opened and nothing is written. Inside the transaction the step first reads the log again and then the views and their triggers again (§6.13 rule 46). A log that is no longer exactly the baseline row followed by the declared list ends the transaction without a write, and `migrate` starts again at classification: a newer build has migrated the file meanwhile, and its views must not be replaced with this build's. Otherwise the step works from the second reading: it replaces the views that differ now, and writes nothing when none does, because another connection of the same build did the work. An error is thrown as `.migrationFailed(name: Migrator.viewsName, underlying:)`.
    - `CREATE VIEW` does not compile the view's body, so a definition that names a missing column is stored and fails when it is read. DEBUG validation reads every view of `Schema` (rule 28).
    - Views in the database that `Schema` does not list are left alone and reported as `extraView` warnings. A view that was removed from `Schema` is such a view; a migration drops it with `dropView`.
    - **Two builds on one file.** The view texts in a file are those of the build that opened it last. Two builds with the same migration list and different definitions of a view, an app and an extension from two releases for example, each replace the view when they open the file. Every such open writes, and a process of the other build that is already running then reads the view through a definition its `ViewRecord` was not written for. A release that changes a view definition and can meet an older build on the same file therefore adds a migration; an empty body is enough. The older build then fails to open with `.unknownMigrations` instead of replacing the view.
20. `user_version` is written inside the transactions of rules 15 and 17, never on its own, so it cannot disagree with the log after a crash or a failed run. There is no exception. `migrate` never reads `user_version`: the log decides, and the value is a mirror for tools that look at the file. A value that a tool changed is left as it is by a run that has nothing to apply, which keeps such a run free of writes (rule 22), and is set right by the next migration that commits.
21. **DEBUG validation**, `#if DEBUG` and `validateInDebug` only, in two places.
    - Inside the transaction of the last pending migration (rule 17, step 6): the table comparison of rules 24 to 27, between the tables as that migration leaves them and `Schema`. Only the last pending migration is checked: `Schema` describes the tables after all migrations, and the state after an earlier one has no model to be compared with. Non-warning differences throw `.schemaMismatch(differences)`, which leaves `migrate` as `.migrationFailed(name: <the last pending migration>, underlying: .schemaMismatch(…))`. Warnings are not logged at this point.

      What is rolled back is that one migration. The migrations the run committed before it stay committed: their log rows exist, and they never run again on this database. `name` therefore says which migration did not commit, not which one is wrong; the difference can come from any pending migration of the run. When the run had committed at least one, the list of differences starts with `.committedMigrations(names)`, in the order they ran, so the error itself says which those were.

      What the developer does depends on where the defect is. In the migration that was rolled back: correct its body and launch again; it runs on the same data. In a migration the run committed: correcting its body changes nothing on this database, because the log says it ran. The database is then restored from a copy made before the run or deleted, or a further migration repairs what the committed one left. `eraseDatabaseOnSchemaChange` does not delete it, because no `.migrationFailed` is erased (`10` §6.1 step 5). At the next launch the rolled-back migration is the only pending one and fails alone; that error has no `.committedMigrations` entry although the cause is the same.
    - After the view step: the whole of `validateSchema`. Non-warning differences throw `.schemaMismatch(differences)`, unwrapped. Warnings are logged.

    `migrate` itself never deletes anything; `eraseDatabaseOnSchemaChange` is implemented by `Database.open`, which owns the file and the configuration needed to reopen it (`10` §6.1). Release builds run neither check.
22. A database that is up to date costs: the reads of the three settings, one `read {}` with the reads of rule 10, the view read of rule 19, and the DEBUG validation. No write transaction, no write, no schema-cookie change. It succeeds while another connection holds the write lock of a WAL file. In a rollback-journal mode its reads wait while another connection holds the file exclusively (a migration step, or any writer while it commits) and fail with `.busy` when the busy timeout ends first (§6.13 rule 47). "No write" presupposes that the views in the file have this build's definitions (rule 19, last item). `Database.open` adds one classification of its own before `migrate` (`10` §6.1 step 2.2).
23. `migrate` must finish before the database is shared. Between migrations `foreign_keys` is off and nothing but the gate separates other tasks from the connection. `Database.open` guarantees the order; calling `migrate` by hand on a database other tasks already use is unsupported.

### 6.4 `validateSchema`

24. For each `TableRecord` in `schema.tables`: `tableList` must contain it. A table that is not there is reported as `.missingTable(name, presentAs:)` and nothing else is compared for it. `presentAs` is the first entry of the table's `formerNames`, in the order they are declared, under which `tableList` has a table, so the message says "rename pending"; it is `nil` when no entry is found. For a table that is there, `tableList.strict` and `withoutRowid` are compared. Every name in rules 24 to 28 is matched without regard to ASCII case: tables, columns, the entries of `formerNames`, the parent table and the columns of a foreign key, indexes and views (§6.18 rule 59). The pragmas return names as they were written, so `REFERENCES "USER" ("ID")` reports `USER` and `ID` for a model that says `user` and `id`. Then:
    - **Columns** are matched by name; their order is not compared, because a column added by `ALTER TABLE` is always last. For each column `tableInfo` gives the declared type, which is mapped through `SQLStorageType.strict` and compared with `storage`; `notNull`, compared with `!nullable`; and `pk`, compared with the position in `primaryKey`. `notNull` is not compared for the column of a rowid alias (a single `INTEGER` primary-key column of a rowid table): `"id" INTEGER PRIMARY KEY` reports `0` and `"id" INTEGER PRIMARY KEY NOT NULL` reports `1`, and neither can hold NULL.
    - **Foreign keys** are compared as a multiset of constraints. The rows of `foreignKeyList` that share an `id` are one constraint: the parent table, the `(from, to)` pairs in `seq` order, `onDelete` and `onUpdate`. A `to` of `nil` (`REFERENCES "parent"` without a column list, `12` §3.4) stands for the parent's primary-key columns in key order, read from the parent's `tableInfo`. A two-column constraint and two one-column constraints are therefore different. Each constraint of the model that has no equal among the constraints of the table, and each constraint of the table that has no equal among the model's, is one `.foreignKey` difference; its `detail` names the constraint (its columns, the parent table and columns, both actions) and the side that lacks it (§3.1).
    - **`AUTOINCREMENT`** is compared with `autoincrement` (`.autoincrement`). No pragma reports it; the scanner of rule 26 finds the keyword in the stored `CREATE TABLE` text.
25. **Indexes and uniqueness.** `indexList` gives each index with its origin: `c` (`CREATE INDEX`), `u` (a `UNIQUE` constraint, inline or table-level) or `pk`. Origin `pk` is ignored. The columns of an index are the rows of LoomCore's `indexInfo` with `key == true`; that helper reads `pragma_index_xinfo`, which also lists the trailing rowid or primary-key columns as non-key rows. For each index the model expects (declared indexes, foreign-key indexes, `unique` columns, `uniques`): if an index of the expected name exists with other columns or uniqueness, report `.indexDefinition`, whose `detail` gives the columns and the uniqueness found and those expected (§3.1); else if any index or constraint with the same columns and uniqueness exists, it is satisfied, whatever its name or origin; else report `.missingIndex`. A unique index and a `UNIQUE` constraint are therefore interchangeable here. A partial index (`partial == true`) never satisfies an expectation, and neither does an index with an expression among its key columns (`indexInfo` reports such a column with a `nil` name). Indexes in the database that no expectation used are `.extraIndex` warnings. This leniency is for databases in the field, which must open whatever name an index has; the test helper compares names and origins too (§6.16 rule 56).
26. **Defaults, checks and `AUTOINCREMENT`** are read from `sqlite_schema.sql`, because the pragmas report defaults loosely and the other two not at all. A small scanner tokenises the `CREATE TABLE` statement (quoted identifiers, string literals, comments, parentheses), extracts each column's `DEFAULT` operand, each `CHECK (…)` body and the `AUTOINCREMENT` keyword of the key, and normalises the first two by collapsing whitespace and removing one pair of redundant outer parentheses. Defaults are compared per column, as text: `1` and `1.0`, or `1` and `TRUE`, are two defaults, so a migration writes the text the model renders (`default: "TRUE"` for `.value(true)`, `"1.0"` for `.value(1)` on a `Double`; `01` §6.9 rule 8 lists the texts). Checks are compared as a multiset (`.checks`). A column added by `ALTER TABLE ADD COLUMN` appears in the stored text like any other, with its `REFERENCES` clause inline when it has one, so the scanner sees it. The same scanner finds the end of a view definition (rule 19).
27. Tables in the database that are not in the schema are `.extraTable` warnings, except `_loom_*` and `sqlite_*`. A virtual table is one such warning under its own name; its shadow tables (`tableList` type `shadow`) are not reported. Extra columns are warnings. A column present under a `formerNames` entry instead of its current name is reported as `.missingColumn(table:column:presentAs:)` with the former name, so the message says "rename pending"; when several entries are present, the first in the order of `formerNames` is reported. A table is treated the same way (rule 24). The table or column named in `presentAs` is the object the model describes and is not reported as `.extraTable` or `.extraColumn` as well; one that exists under another entry of `formerNames` is. A former name is only looked for when the current name is missing: a database that has both holds two objects, and the one under the former name is an extra one.
28. Views: each view of `Schema` must exist (`.missingView`). `tableInfo` on the view compiles it. When that fails, because the definition names a table or column that does not exist, the difference is `.invalidView(view:message:)` with SQLite's message; a misspelt quoted name is such a failure, since double-quoted string literals are off (§6.11). Otherwise the columns must be exactly `columnNames` in order (`.viewColumns`).
29. Relationship resolution (`05` §6.3) runs as part of validation so unresolved or ambiguous inverses surface at startup.

### 6.5 `rebuildTable`

30. Implements steps 3 to 9 of https://www.sqlite.org/lang_altertable.html#otheralter inside the migration's transaction (§5.4); steps 1, 2, 10, 11 and 12 are the migrator's own `foreign_keys` toggle, transaction and check. No view exists at that point (§6.12), so the procedure has no view to drop. In order:
    1. **Remember.** Read the `sql` of the table's own indexes and triggers: the rows of `sqlite_schema` whose `tbl_name` equals the name under `COLLATE NOCASE` (SQLite matches table names without regard to case, and a plain `=` on `tbl_name` does not). Rows with a NULL `sql` are the automatic indexes of constraints and are skipped. Read the table's row in `sqlite_sequence`, if that table and the row exist.
    2. **Create** `<name>_loom_new` from the builder, without indexes, with the table options of the call: `strict` and `withoutRowID` render as §6.1 rule 3 says, exactly as for `createTable`. The options of the old table are not read. A table the model declares `@Table(strict: false)` or `@Table(withoutRowID: true)` is therefore rebuilt with the same arguments; rebuilt without them it becomes a `STRICT` rowid table, which validation and the strict comparison report as `.strict` or `.withoutRowID`. A table of that name left by anything else makes the statement, and the migration, fail.
    3. **Copy** with one `INSERT INTO … SELECT`: each `ColumnCopy` contributes its target column and either the quoted source column or the expression text.
    4. **Drop** the old table.
    5. **Rename** the new table to `name` with `legacy_alter_table` on for that one statement: `setLegacyAlterTable(true)`, the `ALTER TABLE`, `setLegacyAlterTable(false)`, the last also when the statement fails. When the task is cancelled between the two calls, the restore at the end of the run turns the setting off (§6.11 rule 42). With the setting off, SQLite compiles every trigger in the schema during a rename and fails on one that mentions the table just dropped, such as a trigger on another table that writes to this one. With it on, nothing but the table's own row changes; child tables keep their `REFERENCES "name"` text, which is correct again after the rename.
    6. **Indexes of the builder.** Create the indexes the builder declares or derives for its foreign keys (§6.1 rule 6), under the names the model gives them.
    7. **Remembered indexes and triggers.** Re-create, with its original SQL, each remembered index whose name no index has after step 6, then each remembered trigger. Index names are compared without regard to ASCII case (§6.18 rule 59): for a table created as `"Ticket"` and rebuilt as `"ticket"`, the remembered `idx_Ticket_parent_id` is the builder's `idx_ticket_parent_id`, and replaying it fails with `index idx_Ticket_parent_id already exists`. An index over a column that no longer exists fails here with `no such column`, because double-quoted string literals are off (§6.11 rule 41); drop it in the body before the rebuild, or declare its replacement in the builder.
    8. **Compile the triggers.** `CREATE TRIGGER` does not resolve the trigger's body. `rebuildTable` therefore runs `EXPLAIN` on three statements: `INSERT INTO "name" DEFAULT VALUES`, an `UPDATE` that assigns every column to itself, and `DELETE FROM "name"`. `EXPLAIN` compiles a statement together with the triggers it would fire and executes none of it, so a trigger that reads a dropped column fails here with SQLite's message and no row is touched. It needs nothing from LoomCore beyond `exec`.
    9. **`AUTOINCREMENT`.** When step 1 read a `seq` and the builder's key is `autoincrement`, the table's row in `sqlite_sequence` is set to the larger of that value and its current one, or inserted when the copy created none (an empty table). Without this, ids of deleted rows would be handed out again.

    Two things the checks do not reach: a trigger declared `UPDATE OF` a column that was dropped is re-created and never fires, and a trigger on another table whose body names a dropped column fails when it next fires. Rewrite such triggers in the migration body.
31. With `foreign_keys = OFF`, dropping the old table does not run `ON DELETE` actions on child rows. This is why the migrator turns enforcement off rather than deferring it: `defer_foreign_keys` postpones the check but still cascades.

### 6.6 Non-destructive policy

32. Release builds never drop, rename or rebuild a table, a column or an index outside explicit migration bodies. Views hold no data and are handled by the migrator: set aside and put back around each migration body (§6.12), and replaced when their definition changed (rule 19). DEBUG erase is opt-in per `Migrator`. Extra columns, tables, indexes and views are warnings, never errors, so a database written by a newer build that only added things still opens.

### 6.7 Downgrades

33. A log that continues past the end of the declared list means a newer build wrote the database. `migrate` throws `.unknownMigrations` with the extra names; the app decides (typically: show an error, or delete the file for cache-style databases). A `destructiveOnDowngrade` flag is roadmap. A log that differs from the list before its end is not a downgrade and has its own error, `.migrationHistoryMismatch` (rule 16), so an app can tell "update the app" from "this build's migration list is wrong".

### 6.8 Seeding a migration

34. Workflow: change the model → run `MigrationTesting.assertNoPendingModelChanges` (fails, printing the DDL diff) → write the migration with the DSL or raw SQL using the printed DDL → update the snapshot with `LOOM_UPDATE_SNAPSHOTS=1` → run `assertMigratedSchemaMatchesFresh`.

### 6.9 Data in migrations and `seed`

35. Migration bodies run only on databases that existed before the migration shipped. A fresh install skips them, so a row inserted by a migration body is missing on every installation made after that release, and so is a schema object a body created that `Schema` does not describe.
36. What every installation needs beyond the tables, indexes and views of `Schema` therefore goes in two places: `Migrator.seed`, for fresh installs, and one migration, for databases that already exist. That is rows (reference data, a default account) and the schema objects of §6.19. `seed` describes the current state; when a later release changes it, `seed` is edited and a new migration brings existing databases along.
37. Data *transformations* ("002" in §5.3) belong in migrations only: a fresh database has no old-format rows. Raw SQL that moves data names its columns, because the two populations do not agree on column order. `ALTER TABLE ADD COLUMN` appends: a column the model declares in the middle is in the middle on a fresh install and last on a database that received it through `addColumn`. `SELECT *` and an `INSERT` without a column list therefore mean different things on the two. Loom's own statements always name their columns, and validation does not compare column order (rule 24).
38. `seed` receives the `Database`, not a `MigrationContext`. It runs against the current schema, with every table, index and view of `Schema` in place, so unlike a migration body it uses `@Table` and `@View` types. Its calls join the creating transaction.
    - **Foreign keys.** `seed` runs under the connection's own `foreign_keys` setting, which a fresh install does not change. On a connection `Database.open` returned with `configuration.foreignKeys` left `true`, a statement that violates a foreign key fails at once. On a connection with enforcement off (`configuration.foreignKeys == false`, or a connection LoomCore opened) it does not. When `foreignKeyCheck` is `true` the migrator therefore runs `foreignKeyCheck()` after `seed` and before the log rows (rule 15), so a seed row without its parent fails the fresh install on every connection, as `.migrationFailed(name: Migrator.baselineName, underlying: .foreignKeyViolation(message:))`.
    - **Transaction control.** `seed` holds the `Database`, and LoomCore's `exec` and `query` do not inspect statements, so nothing stops a `seed` from running `COMMIT` or `ROLLBACK` through them. (A script is covered: `execScript` refuses both inside a transaction, `12` §6.6 rule 31.) Either ends the creating transaction. LoomCore then fails the step at its next statement with `transactionScopeLost`, and after a `COMMIT` the file keeps a schema without log rows, which every later `open` refuses as unmanaged. A `seed` never issues transaction control.

### 6.10 Interaction with observation and live objects

39. `migrate` runs inside `open` before any observer exists. Migrations run later by hand (unsupported, rule 23) do not notify observers of DDL; `notifyChanges(tables:)` can be called afterwards.

### 6.11 Connection settings during `migrate`

40. `migrate` reads three connection settings before it classifies: `getForeignKeys()`, `getLegacyAlterTable()` (`12` §3.4) and `getDoubleQuotedStringLiterals()` (`12` §3.18). The run needs `legacy_alter_table` off and both double-quoted-string flags off from that point to its end, and `foreign_keys` off from before the first pending migration to after the last. A fresh install changes `foreign_keys` in neither direction (rule 38). A setting is changed only when it differs from what the run needs. What the run changed it restores once, when it ends (rule 42); `foreign_keys` therefore stays off through the view step and the DEBUG validation of a run that migrated, neither of which depends on it. A connection that `Database.open` returned already has `legacy_alter_table` and the double-quoted-string flags off (`10` §6.1 step 2), so on it a run without pending migrations changes no setting. `migrate` called by hand on a connection LoomCore opened gets the same behaviour as one Loom opened. None of the three is stored in the file.
41. What each setting is for:
    - **`legacy_alter_table` off.** `ALTER TABLE … RENAME TO` then rewrites the `REFERENCES` clauses of child tables and the triggers that mention the table, as the SQLite documentation describes. Apple's SQLite build has the setting on by default. With it on and foreign keys off, which is what a migration body would otherwise run under, SQLite rewrites neither: `rename(to:)` on a parent table makes the foreign-key check fail when child rows exist, and when there are none it commits a schema whose child table can no longer be written (`no such table: main.<old name>`). The one statement that needs the setting on is the final rename of `rebuildTable` (rule 30, step 5).
    - **Double-quoted string literals off.** By default SQLite reads a double-quoted token that matches no column as a text constant. Loom quotes every identifier with double quotes, and so do the raw statements in this spec. With the default, `UPDATE "attributes" SET "key" = lower("kee")` succeeds and sets every key to `kee`; a `CHECK`, an index or a view over a misspelt or dropped column is accepted the same way. With the flags off each of these fails with `no such column`: raw statements in a body, the checks and generated columns of `createTable` and `rebuildTable`, index columns, the index SQL that `rebuildTable` replays, and a view definition when it is read. What follows those three words depends on the library: for the statement above 3.54.0 writes `no such column: "kee" - should this be a string literal in single-quotes?` and 3.43.2 writes `no such column: kee`, and inside `ALTER TABLE` both put `error in view …: ` or the like in front. No rule of this spec depends on the message, and a test looks for `no such column` and for nothing after it. The flags govern what the connection compiles, including the stored definitions SQLite compiles again during `ALTER TABLE`; in a database Loom manages every definition was written with them off. Two things they do not reach: a column default written as a bare double-quoted token (`DEFAULT "x"`) is a text constant under either setting, and a table whose `CHECK` was stored with the lenient reading keeps accepting writes, because SQLite reads a stored schema leniently, and fails only when `ALTER TABLE` compiles it again.
    - **`foreign_keys` off.** Rule 31.
42. **Restoring.** When the run ends, whether it succeeded, a step failed or the task was cancelled, the migrator sets all three settings back to the values read at the start, provided it changed any of them at any point of the run, the rename of rule 30 included. `clearStatementCache()` comes immediately before (rule 18). The restore is three calls in this order: `setForeignKeys`, `setLegacyAlterTable`, `setDoubleQuotedStringLiterals`. Each is attempted even when an earlier one threw, the first error thrown is the restore's error, and a setting whose call failed keeps the value the run gave it. The migrator does this in an unstructured `Task` and awaits its result. LoomCore's statement path starts with `Task.checkCancellation()`, so in a cancelled task the restoring statements would throw before they ran; an unstructured task does not inherit the cancellation. The algorithm is written with `do`/`catch`, not with `await` inside `defer`. If restoring itself fails, for example because the database was closed meanwhile, `migrate` throws the restore's error when it had none of its own, and otherwise logs it as a warning (DEBUG builds, like every warning of Loom; `11` §6.10) and throws its own: a caller is never handed a successful result on a connection that still has enforcement off.

### 6.12 Views during migrations

43. **Setting aside.** Views are the only schema objects that come from `Schema` and not from migrations. A database file holds the view texts of whichever release opened it last, and no replay from `initialSchema` can reproduce them. SQLite compiles every view during `ALTER TABLE`: dropping a column that a view reads fails, and a view left without its table or column by an earlier statement makes a later `RENAME COLUMN` fail (`error in view …`). The migrator therefore removes all views for the time a body runs. At the start of each migration's transaction (rule 17, step 2) it reads the name, `tbl_name` and `sql` of every view of `main` and of every trigger attached to a view, in `sqlite_schema` order, and drops the views; their `INSTEAD OF` triggers go with them. A trigger belongs to the view that its `tbl_name` names without regard to ASCII case. SQLite stores in `tbl_name` the spelling of the trigger's `ON` clause, not the view's own, so the statement compares it under `COLLATE NOCASE` (§5.2). Compared byte for byte, a trigger written `ON "v1"` for a view created as `"V1"` is not read, `DROP VIEW` removes it, and nothing puts it back. A device and a replay test then run the body against the same schema.
44. **Putting back.** After the body (rule 17, step 4) each view that was set aside is re-created with its original text, followed by its triggers, unless the body dropped it with `dropView` or an object of that name exists now (the body created a replacement, through `createView` or in raw SQL). Both tests compare names without regard to ASCII case (§6.18 rule 59). A view that is not put back does not get its triggers back either. `CREATE VIEW` does not compile the view's body, so this succeeds even when the migration removed what the view reads. A view of `Schema` receives its current definition in the view step that follows the last migration. A view outside `Schema` keeps its text; when a migration broke it, reading it fails until a migration drops or replaces it. A rollback restores the views together with everything else.
45. **What a body has to know.**
    - `renameColumn` and `rename(to:)` rewrite no view text, because there is none.
    - A trigger whose body reads a view cannot be compiled while the views are set aside. A statement that fires it fails, and so do `renameColumn`, `dropColumn` and `rename(to:)` on any table, since SQLite compiles every trigger for those (`error in trigger …: no such table: main.<view>`). A migration that needs either drops the trigger first and re-creates it at its end, in raw SQL. Loom itself creates no triggers.
    - A view the body creates with `createView` exists for the rest of the body and brings the hazards of rule 43 back for the statements after it; create views last.
    - Temporary views belong to the connection, not to the file, and are not set aside. One that reads a table blocks `ALTER TABLE` on it in the same way. A temporary trigger on a view of `main` is stored in `sqlite_temp_schema`, is dropped with its view and is not put back. Both can only arise when `migrate` is called by hand on a connection already in use (rule 23).
    - A body cannot create an `INSTEAD OF` trigger on a view of `Schema`, because that view does not exist while the body runs (§6.19 rule 61).

### 6.13 Concurrent openers

46. **Plan outside the lock, verify inside.** Classification and the list of pending migrations are computed before any lock is held (rules 14 and 16). Every transaction of the run that writes begins by reading again what its plan rests on: the classification for a fresh install (rule 15), the log for a migration (rule 17), the log and then the views for the view step (rule 19). When the classification or the log differs from the plan, another connection has done the work or part of it. The transaction then ends without writing and `migrate` starts again at classification, with the settings of the run as they are; they are restored once, at the end (rule 42). Views that differ from the plan restart nothing: the view step works from what it read under its lock. Every restart therefore follows a change that another connection committed to the log or, for a fresh install, to the objects of the file. The log only grows, so the restarts it causes are bounded by the number of migrations plus two. A fresh install whose file gained objects without a log restarts once and ends in `.unmanagedDatabase`.
47. **Two connections that open one file at the same time**, an app and its extension for example.
    - **WAL mode.** One takes the exclusive lock and applies a step. The other keeps reading, waits at `BEGIN EXCLUSIVE` for up to the busy timeout, finds the log changed, starts over, and either finds the database up to date or goes on with what is left. Neither runs a body the other ran. When the wait outlasts the busy timeout, `BEGIN` fails with `.busy`, thrown as `.migrationFailed(name:underlying:)` like any error of a step (rule 48); nothing was written, and a later `open` succeeds.
    - **Rollback-journal modes** (`journalMode` other than `.wal`). An exclusive lock shuts out readers too, and a reader shuts out an exclusive lock. The second connection therefore waits at the first statement that reads the file: the classification of `open` or of `migrate`, the journal-mode statement of `open`, also when it asks for the mode the file has, its `synchronous` statement (`10` §6.1 step 2), the view read or the DEBUG validation. These are outside a step, so a wait that outlasts the busy timeout is a `LoomError` with `sqlite == .busy` that nothing wraps (rule 49). A step, for its part, cannot begin while another connection holds a read transaction; its `BEGIN EXCLUSIVE` waits and fails wrapped, as in WAL mode. With waits shorter than the busy timeout the outcome is that of WAL mode.
    - **One test for both shapes.** Lock contention reaches the caller wrapped or bare depending on the statement that waited, which depends on the journal mode and on timing. A caller that retries tests `LoomORMError.isBusy(error)` (`11` §3) and nothing narrower. Whichever shape it has, nothing was written by the connection that failed.
    - **Two `Database` instances in one process** are two connections to SQLite like any others, with one difference: both run on `DatabaseActor`, and LoomCore's gate belongs to one instance, so neither waits for the other there. A step whose body awaits nothing but its `MigrationContext` does not give up the actor between `BEGIN` and `COMMIT` (Requirement 24); the other instance runs before the step or after it and finds the lock free. A body that awaits anything else while its transaction is open gives the actor up: a network call, `Task.sleep`, a function of another actor, and also an `async` helper function of the migration's own that Swift runs off the actor, even when all it does is call the context. A nonisolated `async` function is one unless it is declared `nonisolated(nonsending)` (`10` §6.9). When the other instance then begins a step, its `BEGIN EXCLUSIVE` waits inside SQLite and holds the actor while it waits, the suspended body cannot resume to commit, and the wait can only end in `.busy` after the whole busy timeout, during which no `Database` in the process executes a statement. Measured with a busy timeout of 1.5 s and a body that sleeps for 200 ms: the second instance failed after 1.74 s, and the first resumed and committed only then. A migration body therefore awaits nothing but the DSL, and a helper that takes the `MigrationContext` is declared `@DatabaseActor` or `nonisolated(nonsending)`. `10` §6.9 says the same of every transaction body.

### 6.14 Which errors are wrapped

48. `migrate` has three kinds of step, each one exclusive transaction: creating a fresh database (`name` is `Migrator.baselineName`), applying one migration (`name` is the migration's), and the view step (`name` is `Migrator.viewsName`). An error thrown inside a step, including one from its `BEGIN` or `COMMIT`, from waiting for the lock, from `seed`, from the foreign-key check, from the DEBUG comparison of rule 21 and from the log insert, leaves `migrate` as `.migrationFailed(name:underlying:)` with the original error as `underlying`. The step has rolled back. The one exception is cancellation, which is never reported as a failed migration. `CancellationError` propagates as it is. And when the task is cancelled at the moment a step's error is caught (`Task.isCancelled`), `migrate` throws `CancellationError` in place of that error. The second half is for waits that cancellation does not end: without LoomCore's cancellable busy wait (`12` §3.16) a cancelled task stays in `BEGIN EXCLUSIVE` until the busy timeout and then gets `.busy`, which is the cancellation taking effect late and not a migration that failed. The step's own error is dropped in that case; the next run meets it again if it was real.
49. Everything outside a step propagates unchanged: `.unsupported` from rules 12 and 13, `.unmanagedDatabase`, `.unknownMigrations` and `.migrationHistoryMismatch` from classification, `.unsupported` for a view definition that cannot be rendered (rule 19), `.schemaMismatch` and the relationship errors from the validation after the view step, and any `LoomError` from the reads and settings, `.busy` included (rule 47).
50. Migration names cannot start with `_loom_` (Requirement 22), so the two reserved names never collide with a migration's, and no condition of `migrate` has to be recognised by the text of a message. After a failed step the database is in the state the last committed step left: the log and `user_version` agree, earlier migrations of the run stay applied, and the settings are restored (rule 42). `Database.open` then closes the connection (`10` §6.1).

### 6.15 `addColumn`

51. `addColumn` refuses three shapes of column itself, before the `ALTER TABLE` runs and whether or not the table has rows. What SQLite does with each was measured on Apple's SQLite 3.54.0 and on Apple's SQLite 3.43.2 (§12 Q10):
    - **A `NOT NULL` column without a default other than `NULL`.** Both versions refuse it on a table that has rows (`Cannot add a NOT NULL column with default value NULL`) and accept it on an empty table.
    - **A default that is not a constant.** Both versions refuse it on a table that has rows (`Cannot add a column with non-constant default`) and accept it on an empty table.
    - **On a `STRICT` table, a default of another storage class than the column's.** 3.54.0 refuses it on a table that has rows (`type mismatch on DEFAULT`) and accepts it on an empty table. 3.43.2 has no such check and accepts it on both. The rows that exist then read a value of the wrong class, and `PRAGMA quick_check` reports `non-INTEGER value in <table>.<column>` (or `non-REAL`, `non-TEXT`, `non-BLOB`) for each of them. On either version, an insert that takes such a default fails with `SQLITE_CONSTRAINT_DATATYPE` (3091). Which release between 3.43.2 and 3.54.0 introduced the check was not determined.

    A migration test on an empty table passes on every version. The same migration then fails on a device or, for the third shape on 3.43.2, succeeds and leaves values of the wrong class in a `STRICT` table. On 3.43.2 the refusal of `addColumn` is the only protection a `STRICT` table has against such a default. `addColumn` therefore makes all three checks itself:
    - `nullable == false` with `default` absent or `NULL` throws `.unsupported("addColumn: a NOT NULL column needs a literal default; use rebuildTable")`.
    - A `default` that is not a literal throws `.unsupported("addColumn: the default must be a literal; use rebuildTable")`. A literal is, after removing surrounding whitespace and any number of enclosing parentheses, a numeric literal with an optional sign, a string literal, a blob literal, `NULL`, `TRUE` or `FALSE`. `CURRENT_TIME`, `CURRENT_DATE`, `CURRENT_TIMESTAMP` and every other expression are not.
    - On a `STRICT` table, a literal `default` of another storage class than `storage` throws `.unsupported("addColumn: the default does not have the column's storage class")`. Whether the table is `STRICT` is read from `tableList`, the one statement `addColumn` runs before the `ALTER TABLE`; a table that `tableList` does not have is left to SQLite's `no such table`. What each class takes, besides `NULL`:

      | `storage` | Accepted by `addColumn` | SQLite accepts in addition, on a `STRICT` table with rows, on both versions |
      |---|---|---|
      | `.integer` | decimal digits with an optional sign and a value in the `Int64` range; `TRUE`, `FALSE` | hexadecimal integers; reals and strings whose value is a whole number (`1.0`, `1e2`, `'12'`) |
      | `.real` | a decimal numeric literal with an optional sign and an optionally signed exponent (`1`, `-0.5`, `.5`, `1e3`, `1e-05`, `1e+30`; `9.0e999` and `-9.0e999`, which SQLite reads as the two infinities) | hexadecimal integers, `TRUE`, `FALSE`, strings that read as a number (`'1.5'`) |
      | `.text` | a string literal | numeric literals, each stored as text. `TRUE` and `FALSE` too, with a difference between the versions: a row inserted afterwards stores the text `1` or `0` on both, and the rows that existed read as that text on 3.54.0 and as the integer `1` or `0` on 3.43.2, where `PRAGMA quick_check` reports `non-TEXT value in <table>.<column>` for them |
      | `.blob` | a blob literal, `X'…'` or `x'…'`, with hexadecimal digits in either case | nothing |
      | `.any` | every literal | — |

      The defaults that 3.54.0 refuses on a `STRICT` table with rows, and that 3.43.2 stores as they are, include `INTEGER DEFAULT 'abc'`, `INTEGER DEFAULT 1.5`, `INTEGER DEFAULT 9223372036854775808`, `INTEGER DEFAULT x'00'`, `REAL DEFAULT 'abc'`, `TEXT DEFAULT x'00'`, `BLOB DEFAULT 'x'` and `BLOB DEFAULT 0`; each of them runs on an empty table on both versions. A table that is not `STRICT` takes every literal for every type on both versions, and `addColumn` does not apply this check to it. One pair of literals leaves a trace there as well: a `TEXT` column added with `DEFAULT TRUE` or `DEFAULT FALSE` to a table that is not `STRICT` reads as text in the rows that existed on 3.54.0 and as an integer on 3.43.2 (`quick_check`: `NUMERIC value in <table>.<column>`).

    SQLite accepts more than these three checks do: a few constant expressions such as `(CAST('1' AS INTEGER))`, and the literal forms in the last column of the table above. The narrower checks are deliberate. They need no expression parser. They cover the forms `@Column(default:)` renders (`01` §6.9; each of its texts was run through `ADD COLUMN` on a `STRICT` table with rows, on 3.54.0 and on 3.43.2). They let nothing through that SQLite 3.54.0 rejects, and nothing they let through leaves a value of another storage class in a `STRICT` table on 3.43.2.

    **A raw statement.** `execute("ALTER TABLE … ADD COLUMN …")` passes through none of these checks; what happens is SQLite's decision alone:
    - A `NOT NULL` column without a default, and a default that is not a constant, are refused on a table with rows and accepted on an empty one, on both versions.
    - On a `STRICT` table, a default of another storage class is refused on a table with rows by 3.54.0. 3.43.2 accepts it, stores the value as it is and reports nothing until `quick_check` runs or an insert takes the default.
    - Three shapes that `addColumn` cannot write are refused on a table with rows and accepted on an empty one, on both versions: a `STORED` generated column (`cannot add a STORED column`), a default that fails the column's own `CHECK` (`CHECK constraint failed`) and, while foreign keys are enforced, a `REFERENCES` column with a default other than `NULL` (rule 52). A `PRIMARY KEY` or `UNIQUE` column is refused on every table.

    A body adds columns with `addColumn`. A raw `ADD COLUMN` is for a column `addColumn` cannot express, and its test runs on a table that has rows (§11).

    **Cost on 3.54.0.** On a `STRICT` table that has rows, SQLite 3.54.0 reads the whole table after `ADD COLUMN`, with or without a default, as `PRAGMA quick_check` does. Measured on 2,000,000 rows (87 MB): 133 to 144 ms for one `ADD COLUMN`, against less than 1 ms on the same table without `STRICT`. The same pass makes `ADD COLUMN` fail when the table already holds a row SQLite would not accept now, with `CHECK constraint failed` or `type mismatch on DEFAULT`, although the new column has no part in it. Ordinary writes cannot produce such a row; a schema edited by hand and writes made under `ignore_check_constraints` can. SQLite 3.43.2 makes no such pass: a plain `ADD COLUMN` on a `STRICT` table that holds a row violating its `CHECK` succeeds there. A migration that meets such a row therefore fails on 3.54.0 and passes on 3.43.2. How long `ADD COLUMN` takes on 3.43.2 was not measured.

    **`REAL NOT NULL` on 3.43.2.** A `REAL NOT NULL` column added to a table that has rows with the default `1.5`, `1e-05` or `9.0e999` reads correctly in every row on both versions, on a `STRICT` table and on any other. On 3.43.2, `PRAGMA quick_check` and `PRAGMA integrity_check` nevertheless report `NULL value in <table>.<column>` for each row that existed, until a statement rewrites those rows (measured: the report is gone after a `DROP COLUMN` on the table), and a raw `ADD COLUMN … CHECK (…)` on the table in that state fails with `NOT NULL constraint failed`. `DEFAULT 1.0` and `DEFAULT 1` do not show it, and 3.54.0 shows none of it. Loom runs no integrity check and `addColumn` writes no `CHECK`, so no rule of this spec depends on it. An application that runs `PRAGMA integrity_check` itself after such a migration sees these lines on 3.43.2.
52. The `references:` form renders the clause inline on the column and creates the index of §6.1 rule 6 under the model's name, so `foreignKeyList`, validation and the strict comparison report what they report for a fresh install. The stored `CREATE TABLE` text is not the same: a fresh install declares the key as a table constraint, `FOREIGN KEY ("owner_id") REFERENCES …`, and `ADD COLUMN` can only write it inline. SQLite treats the two forms alike except in `DROP COLUMN`, which `dropColumn` evens out by refusing both (§6.17 rule 58). With foreign keys enforced, SQLite refuses a `REFERENCES` column with a non-`NULL` default on a table that has rows (`Cannot add a REFERENCES column with non-NULL default value`) and accepts it on an empty one, on 3.54.0 and on 3.43.2. A body runs with enforcement off (rule 17), so the column is accepted either way, and the foreign-key check after the body verifies the rows.

### 6.16 Test helpers

53. `MigrationTesting.database(migrator:initialSchema:applying:)` opens `Database.openInMemory(configuration:)` with a default configuration without a migrator, so the connection has the settings `open` applies. It executes `initialSchema` as a script, creates the log with its baseline row, and applies migrations `0..<count`, each with the step of rule 17 exactly as `migrate` runs it: the settings of §6.11, the exclusive transaction, views set aside and put back, the foreign-key check, the log row, `user_version`. It runs no fresh-install path, no view step, no `seed` and neither validation of rule 21: the models describe the final schema, not this one. `count` must not exceed `migrations.count`.
54. `applyNext(_:of:to:)` runs the same step for the next `count` migrations that the log does not hold. The log must be a prefix of the list (the errors of rule 16 otherwise), and a failing step throws what `migrate` throws for it. Together with rule 53 this is how a test puts rows into the schema of release N and checks what migration N+1 makes of them.
55. `assertMigratedSchemaMatchesFresh` builds a replayed database for each starting point: `initialSchema` with no migration applied, and each `laterSchemas[k]` with the first `k` recorded as applied. To each it applies the remaining migrations and the view step. It builds one fresh database with `migrator` through the fast path, and compares every replayed database with it (rule 56). `seed` runs on the fresh database only. That is what puts the schema objects `seed` creates into the comparison (§6.19 rule 60); rows are not compared.
56. **The strict comparison** takes two databases and reports, as `SchemaDifference` values with the fresh database as "expected":
    - tables: the same names, except `sqlite_*`, and for each ordinary table every comparison of rules 24 and 26 made between the two databases. SQLite's own tables are left out because a history can leave them behind: `sqlite_sequence` outlives the last `AUTOINCREMENT` table and cannot be dropped (`table sqlite_sequence may not be dropped`), and `sqlite_stat1` appears with `ANALYZE`;
    - virtual tables (`tableList` type `virtual`): the same names and the same `normalizedSQL(sql)` (`.virtualTable`). Their shadow tables (type `shadow`) are created by the module from that text and are compared by name only;
    - indexes of origin `c`: the same names per table, and for each the same columns, uniqueness and, for a partial index or one with an expression among its key columns, the same normalised `sql` (`.indexDefinition` for an index both databases have under one name; its `detail` says which of the three differs); uniqueness rules of origin `u`: the same column lists;
    - triggers: the same names per table and the same `normalizedSQL(sql)` (`.trigger`, whose `detail` says whether the trigger is missing from the replayed database, exists only there, or differs in text);
    - views: the same names and the same stored `sql`.

    Nothing is a warning and nothing is interchangeable. A `UNIQUE` constraint on one side and a unique index on the other, an index under another name, a missing `AUTOINCREMENT`, and a trigger or a virtual table that only a migration or only `seed` created are all failures. Names are matched without regard to ASCII case (§6.18 rule 59). This is the check behind Requirement 3: `t.unique("owner_id", "label")` in a migration against `#Unique<Tag>(\.ownerID, \.label)` on the model fails in the release that introduces it, not when a later migration tries to drop an index that only half the databases have.

### 6.17 Guards of the migration DSL

57. **Transaction control in a body.** The migrator owns the transaction of a step and writes the log row in it after the body has returned. A `COMMIT` from the body would make the body's work so far durable without that row. LoomCore does not inspect statements: it executes the `COMMIT`, fails the step at its next statement with `transactionScopeLost`, and what was committed stays, so the next run executes the body again on a schema it has already half changed. `MigrationContext.execute` and `fetch` therefore read the statement text before they hand it to LoomCore, and throw `LoomORMError.unsupported("a migration body cannot run BEGIN, COMMIT, END or ROLLBACK; the migrator owns the transaction")` when its first token is one of these four keywords in any ASCII case. `ROLLBACK` followed directly by the keyword `TO` is a rollback to a savepoint and passes, as do `SAVEPOINT` and `RELEASE`.
    - The first token is found as SQLite's tokenizer finds it, by skipping, in any number and order: spaces, tabs, line feeds, form feeds, carriage returns, `--` comments up to the end of the line, `/* … */` comments, semicolons, and the UTF-8 byte-order mark (U+FEFF). A keyword is a whole run of identifier characters, so `COMMITTED` is not `COMMIT`.
    - Every statement that SQLite runs as a commit or a rollback of the transaction begins this way (measured on 3.54.0 and on 3.43.2): `COMMIT`, `END` or `ROLLBACK`, optionally followed by `TRANSACTION` and a name. `EXPLAIN COMMIT` ends nothing and passes. `ROLLBACK TRANSACTION TO SAVEPOINT s` is refused although SQLite reads it as a rollback to a savepoint; a body writes `ROLLBACK TO s`.
    - `BEGIN` is refused so that all four have one message. SQLite would fail it with `cannot start a transaction within a transaction`.
    - `executeScript` has its own guard: LoomCore refuses a transaction-ending statement anywhere in a script before it runs (`12` §6.6 rules 31 to 33).
    - The error is thrown inside the body. Unless the body catches it, the step fails with `.migrationFailed(name:underlying:)` and rolls back with nothing committed.
    - `seed` is not covered, because it holds the `Database` (rule 38).
58. **`dropColumn` and foreign keys.** `dropColumn` calls `foreignKeyList` for the table and, when the column is the child column (`from`) of any constraint, throws `LoomORMError.unsupported("dropColumn: the column is part of a foreign key; use rebuildTable")` before the `ALTER TABLE` runs. SQLite decides this case by how the key was written. It refuses to drop a column that a table-level `FOREIGN KEY (…)` constraint names (`error in table file after drop column: unknown column "owner_id" in foreign key definition`), and it drops a column whose `REFERENCES` clause is inline. A fresh install writes the first form and `addColumn(references:)` the second (rule 52). `foreignKeyList` reports both alike, so the strict comparison cannot tell them apart. Without the check, a later `dropColumn("owner_id")` would succeed on every database upgraded through "005" and fail on every database installed since. The other refusals of `DROP COLUMN` (§3.3) follow from keys, indexes, checks and triggers, which the strict comparison does compare; they are the same on both populations and are left to SQLite.

### 6.18 Names

59. **ASCII case.** SQLite resolves the names of tables, views, indexes, triggers and columns without regard to the case of the letters `A` to `Z`, and hands them back from `sqlite_schema` and the pragmas as they were written. A table created as `"Ticket"` is `ticket` to every statement; `pragma_foreign_key_list` reports a parent written `REFERENCES "USER" ("ID")` as `USER` and `ID`; a trigger's `tbl_name` is the spelling of its `ON` clause. Wherever Loom matches a name it read from the database against a name from `Schema`, from a builder, from an argument or from another row, it therefore ignores ASCII case:
    - tables, columns, former names, foreign-key parents and columns, index names and view names in `validateSchema` and in the strict comparison (rules 24 to 28 and 56);
    - the foreign-key targets that order the tables of `renderDDL()` (rule 8);
    - view names in the view step, in setting views aside and in putting them back (rules 19, 43 and 44), which includes "an object of that name exists" and the names given to `dropView` and `createView(ifNotExists:)`;
    - the index names of `rebuildTable` (rule 30, step 7);
    - the table and column names in the checks of rules 51 and 58.

    Only ASCII letters fold. `"É"` and `"é"` are two different tables to SQLite, so the comparison is not Swift's `lowercased()` and not a locale-aware one; in SQL it is `COLLATE NOCASE`. Migration names are not SQL names: the log is compared with `migrations` exactly (rule 16).

### 6.19 Schema objects that `Schema` cannot describe

60. `Schema` lists table records and view records. A virtual table (an FTS5 index, an R-tree), a trigger and an index the model cannot declare (over an expression, partial) have no declaration, so neither the fresh install nor `validateSchema` knows them. They are handled as reference rows are (rule 36): `seed` creates them on a fresh install, where every table and view of `Schema` already exists, and one migration creates them on the databases that already exist. Both run the same text; one shared string keeps them equal (§5.3, "007"). The strict comparison checks it, since it runs `seed` on the fresh side and compares virtual tables, triggers and indexes by name and text (rule 56). Filling such an object from the rows that exist, with the `'rebuild'` command of an FTS5 index for example, belongs in the migration only. `validateSchema` reports a virtual table as one `extraTable` warning and such an index as `extraIndex`, and does not look at triggers (rules 25 and 27).
61. **`INSTEAD OF` triggers on a view of `Schema`** are the one object rule 60 does not reach. `seed` can create such a trigger, because the views exist when it runs. A migration body cannot: the view is set aside while the body runs (§6.12), and `CREATE TRIGGER … ON "v_custom_data"` fails with `no such table: main.v_custom_data`. A trigger created in `seed` alone would exist on fresh installs only, and the strict comparison fails on it. In 1.0 the application therefore creates such a trigger itself after `open`, at every launch, with `CREATE TRIGGER IF NOT EXISTS` through LoomCore's `exec`; when the trigger exists, that statement changes nothing, the schema cookie included. Once it exists the migrator keeps it: setting views aside and the view step both re-create the triggers of a view they drop, with the original text (rules 19 and 44). That text is not adapted when the view's definition changes; the application drops and re-creates the trigger when the view's columns change. Open question 11.
## 7. Safety defaults

- `STRICT` on; every migration in an exclusive transaction; `foreign_key_check` on.
- `foreign_keys`, `legacy_alter_table` and the double-quoted-string flags restored to their previous values even when a migration fails or the task is cancelled.
- During `migrate`, a quoted name that matches no column is an error, never a text constant, and renaming a table rewrites the foreign keys that point at it.
- No view exists while a migration body runs, so a migration behaves the same on a device, whatever views the last release left there, as in a replay test.
- Fresh installs never replay history; shipped migrations are never edited (documented rule, enforced socially plus the position-by-position check of rule 16).
- A database Loom created is always recognisable by its baseline row; a database Loom did not create is refused before anything is written to it, not adopted silently.
- No automatic drops, renames or rebuilds of tables, columns or indexes; `eraseDatabaseOnSchemaChange` honoured in DEBUG only, only by `open`, and never in a run that migrated anything.
- In DEBUG builds the last pending migration is rolled back instead of committed when the tables differ from the models, and the error names the migrations the run had committed before it.
- A log that continues past the declared migrations refuses to open rather than guess; a log that disagrees with them has its own error.
- Two connections opening the same file never apply a migration twice. The one that came second finds the work done; it fails only when its wait for the other outlasts the busy timeout, with an error `LoomORMError.isBusy` recognises and with nothing written.
- `addColumn` refuses up front what SQLite would refuse only on a table with rows. `dropColumn` refuses a foreign-key column on every database, where SQLite would refuse it only on those a fresh install created.
- A migration body has no `Database`, so it cannot use model types that describe a later schema.
- A migration body cannot commit or roll back the migration's transaction: `execute`, `fetch` and `executeScript` refuse transaction control before it runs.
- The migration DSL runs on `DatabaseActor`: a step that awaits only the DSL is not interleaved with another task, and cannot be stalled by a second `Database` on the same file.
- With `foreignKeyCheck`, neither a migration nor `seed` commits a row that violates a foreign key, also on a connection that does not enforce them.
- A cancelled `migrate` reports `CancellationError`, never a failed migration.
- An `INSTEAD OF` trigger is kept whenever the migrator drops and re-creates its view, however its `ON` clause spells the view's name.
- Names from the database are compared as SQLite compares them, without regard to ASCII case.
- `execute(_:)` binds interpolated values; raw script text has its own name, `executeScript(_:)`, so an interpolation can never be spliced into SQL by overload resolution.
- An up-to-date database is opened without a write.

## 8. Errors

What `migrate` throws, by where it happens. "Wrapped" means `.migrationFailed(name:underlying:)` with the original error as `underlying` and the step's transaction rolled back (§6.14).

| Where | Condition | Error |
|---|---|---|
| before anything runs | called inside a transaction (rule 12) | `.unsupported("migrate must not run inside a transaction")` |
| | read-only database (rule 13) | `.unsupported("migrate on a read-only database")` |
| | settings or classification reads fail | `LoomError`, unchanged. In a rollback-journal mode that includes `.busy` while another connection holds the file exclusively (rule 47) |
| classification | objects present, no log rows (rule 10) | `.unmanagedDatabase` |
| | the log continues past the declared list (rule 16) | `.unknownMigrations([…])` |
| | log and list differ at a position (rule 16) | `.migrationHistoryMismatch(expected:found:)` |
| rendering the schema (rule 15) | a foreign-key target has no primary key (§6.1 rule 4); a view definition cannot be rendered (rule 19) | `.unsupported`, unchanged; nothing was started |
| fresh-install step | a DDL statement, `seed`, a log insert, `BEGIN`, `COMMIT` or the lock wait fails | wrapped, `name: Migrator.baselineName` |
| | the foreign-key check after `seed` finds rows (rule 38) | wrapped, `name: Migrator.baselineName`, `underlying: .foreignKeyViolation(message:)` |
| migration step | the body throws; the log insert, `BEGIN`, `COMMIT` or the lock wait (`.busy`) fails | wrapped, `name:` the migration's |
| | the foreign-key check finds rows | wrapped, `underlying: .foreignKeyViolation(message:)` |
| | DEBUG: the tables differ from `Schema` after the last pending migration (rule 21) | wrapped, `name:` the last pending migration's, `underlying: .schemaMismatch([…])`; the list starts with `.committedMigrations([…])` when the run had committed a migration before it |
| | a script contains `COMMIT`, `END`, `ROLLBACK` or `BEGIN` | wrapped, `underlying:` a `LoomError` (`invalidScript`, or SQLite's "cannot start a transaction within a transaction") |
| | `execute` or `fetch` with `BEGIN`, `COMMIT`, `END` or `ROLLBACK` (rule 57) | wrapped, `underlying: .unsupported` |
| | `addColumn` with a column SQLite accepts only on an empty table (§6.15); `dropColumn` of a foreign-key column (rule 58) | wrapped, `underlying: .unsupported` |
| view step | a view definition binds parameters or is not one statement (rule 19) | `.unsupported`, unchanged; nothing was started |
| | `DROP VIEW`, `CREATE VIEW`, `BEGIN`, `COMMIT` or the lock wait fails | wrapped, `name: Migrator.viewsName` |
| after the view step | DEBUG validation differences (rule 21) | `.schemaMismatch([SchemaDifference])` |
| | DEBUG: a relationship cannot be resolved (rule 29) | `.unresolvedRelationship`, `.ambiguousRelationship` |
| any step | the task is cancelled, or is found cancelled when the step's error is caught (rule 48) | `CancellationError`, never wrapped; the step's own error is dropped |
| restoring the settings | a restoring call fails and the run had no error (rule 42) | `LoomError`, unchanged: the first one thrown |

Lock contention is the one condition with two shapes: wrapped when a step's `BEGIN` or `COMMIT` waited, bare when a read or a setting outside a step did (rule 47). `LoomORMError.isBusy(_:)` (`11` §3) is `true` for both.

The `.unsupported` messages a body can receive from the DSL are fixed texts and hold no name or value from the database:

| Thrown by | Message |
|---|---|
| `addColumn` (rule 51) | `addColumn: a NOT NULL column needs a literal default; use rebuildTable` |
| | `addColumn: the default must be a literal; use rebuildTable` |
| | `addColumn: the default does not have the column's storage class` |
| `dropColumn` (rule 58) | `dropColumn: the column is part of a foreign key; use rebuildTable` |
| `execute`, `fetch` (rule 57) | `a migration body cannot run BEGIN, COMMIT, END or ROLLBACK; the migrator owns the transaction` |

`validateSchema` called directly throws `.schemaMismatch`, the relationship errors, or a `LoomError` from its reads. `hasCompletedMigrations` throws only a `LoomError` from its reads.

## 9. Interaction with other specs

- `01-models-and-macros.md`: `schema`, `@Table(strict:withoutRowID:formerly:checks:)`, `#Index`, `#Unique`, `@Column(default:unique:index:autoincrement:formerly:)`.
- `02-identifiers.md`: key rendering, FK targets, FK index rule, `autoincrement`.
- `03-query-dsl.md`: `SQLRenderable` for `.query` view definitions.
- `05-relationships.md`: relationship resolution during validation.
- `07-observation.md`: a virtual table such as an FTS5 index is created as §6.19 rule 60 says, in `seed` and in one migration.
- `10-database-and-configuration.md`: `open` refuses a write-protected file (§6.1 step 1), classifies the database before it sets the journal mode and refuses an unmanaged one there (step 2.2), applies the connection settings (step 2), runs `migrate`, implements `eraseDatabaseOnSchemaChange` (step 5), and only validates read-only databases; `read {}` for the classification reads; the isolation of the migration types (§6.7 rule 8); two `Database` instances on one file (§6.9).
- `11-errors.md`: `schemaMismatch`, `migrationFailed`, `unknownMigrations`, `migrationHistoryMismatch`, `unmanagedDatabase`, `foreignKeyViolation`, `unsupported` and its fixed messages (§8), `isBusy(_:)`.
- `12-loomcore-changes.md`: `getUserVersion`/`setUserVersion`, `foreignKeyCheck`, `getLegacyAlterTable`/`setLegacyAlterTable` and the optional `ForeignKeyInfo.to` (§3.4), `isInTransaction` (§3.8), `isReadOnly` (§3.9), `getDoubleQuotedStringLiterals`/`setDoubleQuotedStringLiterals` (§3.18), `quotedSQLIdentifier`, the drop exemption, the script guard (§6.6 rules 31 to 33), the cancellable busy wait (§3.16, which rule 48 does not depend on). The guards of §6.17 need nothing new from LoomCore: they use `tableList`, `foreignKeyList` and the statement's text.

## 10. Prior art and rationale

- **GRDB** `DatabaseMigrator`: named migrations, each in a transaction, deferred foreign-key check, `eraseDatabaseOnSchemaChange` for development, the rule never to edit shipped migrations. Adopted wholesale; Loom adds the fresh-install fast path and the schema validation GRDB leaves to the developer.
- **Room**: exported schema JSON checked into the repo, `MigrationTestHelper.runMigrationsAndValidate`, and auto-migrations that fail at compile time on ambiguous renames. Loom's snapshot file and `assertMigratedSchemaMatchesFresh` are the same idea; automatic migration generation is not attempted, `formerly:` records the intent so validation can explain, never act.
- **Drift**: `stepByStep` migrations receiving a frozen per-version schema, `SchemaVerifier`, debug-only `validateDatabaseSchema()`. Loom's name-based `MigrationContext` is the frozen view (names cannot drift when the model changes), and `validateInDebug` mirrors `validateDatabaseSchema`.
- **SQLDelight** `verifySqlDelightMigration` in CI: `assertMigratedSchemaMatchesFresh` is the equivalent test.
- **EF Core**: `HasPendingModelChanges()` and the explicit warning that renames scaffold as drop plus add. `assertNoPendingModelChanges` is the test; Loom never scaffolds. EF Core's `HasData` seeding has the same split as §6.9: model seed for new databases, a migration for existing ones.
- **Alembic** batch mode: the move-and-copy rebuild for SQLite is `rebuildTable`.
- **Blackbird**: automatic schema sync that drops columns and loses renamed data. Rejected.
- **SwiftData** `VersionedSchema`: duplicated model types per version and checksum crashes. Rejected; Loom migrations are name-based.
- **RelationalSwift** `ChangeSet`/`CreateTable` builders with static `Validation` lint: the builder shape is kept as `TableBuilder`; the id-keyed log table is kept with positions added; the file-copy dry run is dropped (an exclusive transaction per migration gives the same guarantee without file juggling).
- Rejected: recreating every view on every open. It writes to the file and bumps the schema cookie on each launch, which expires every prepared statement of every connection for no change.
- **Setting views aside** follows from where views come from. GRDB, Room and Drift create views in migrations, so a replay sees the views a device has. Loom creates them from the model, which keeps one definition per view and no view migrations, at the price that the file's view texts are unknown to a replay. Removing them for the length of a body makes the unknown irrelevant. Rejected: dropping only the views of `Schema` (a view that was removed from `Schema` would stay and break `ALTER TABLE`); dropping every view for good (views made by hand would vanish); a log table of the views Loom created (more state to keep consistent for no gain over reading `sqlite_schema`).
- **Explicit `legacy_alter_table` and double-quoted-string settings.** Both are compile-time defaults that differ between SQLite builds. Apple's build has `legacy_alter_table` on, which is not what the SQLite documentation describes; double-quoted string literals are on in SQLite's own default configuration and in Apple's. A migrator that inherits them behaves differently on a device and on a developer's own build. Loom fixes both for its connections and, in `migrate`, for any connection.
- Rejected: checking a rebuilt table's indexes with `pragma_index_xinfo` for columns that turned into expressions. With double-quoted string literals off the `CREATE INDEX` itself fails, which is the simpler and stricter check.
- Rejected: verifying the whole schema after a rebuild by renaming a column to its own name, which makes SQLite compile every trigger. It does not find a trigger declared `UPDATE OF` a dropped column, nor an assignment to a dropped column in another table's trigger, and it rewrites the stored text of child tables.
- **One transaction per migration with `user_version` inside** rather than one transaction for the whole run: a long history applies in bounded steps, each step is atomic with its log row, and a failure keeps the progress made.
- **The DSL on `DatabaseActor`.** `Migration.Body` is `@DatabaseActor`. With a context that is not, every DSL call of a body leaves the actor and comes back. Declared that way the worked migrations do not compile (`sending value of non-Sendable type '(inout TableBuilder) -> Void' risks causing data races`), and with `@Sendable` builder closures to make them compile, each call opens a moment in which a second `Database` on the same file can begin a write that cannot finish before the busy timeout (§6.13 rule 47). Isolating `MigrationContext` and `AlterTable` removes that moment and keeps the closures plain.
- **Transaction control is refused by reading the statement.** SQLite's grammar puts `BEGIN`, `COMMIT`, `END` and `ROLLBACK` first in their statements, so the first token decides, and the forms were run against 3.54.0 and 3.43.2. Rejected: the authorizer rule of the script guard for single statements. Without change tracking it would install and remove an authorizer around every statement of a body, and installing one expires the connection's prepared statements (`12` §6.2 rule 17).
- **`dropColumn` refuses what SQLite accepts on half the databases.** The other way to make the two populations agree would be for `addColumn(references:)` to store the table-constraint form a fresh install stores, and `ALTER TABLE ADD COLUMN` cannot add a table constraint.
- **The committed migrations travel as a `SchemaDifference`.** The step that failed already carries a `.schemaMismatch`, so `LoomORMError` needs no new case and `.migrationFailed` no new field. Rejected: checking every pending migration (no model describes the tables between two migrations); one transaction for all pending migrations in DEBUG (a debug build would then migrate differently from a release build).
- **A foreign-key check after `seed`**, not enforcement switched on for the fresh install: `foreign_keys` is the user's setting (`DatabaseConfiguration.foreignKeys`), and `foreignKeyCheck` is the migrator's own switch for this question.
- **`seed` for schema objects.** Rejected: declaring virtual tables and triggers in `Schema` (a second DDL vocabulary for objects whose text is module-specific); running a designated migration on fresh installs too (a body sees a schema of the past, a fresh install has the current one).

## 11. Test plan

Suites that need two connections or a lock use a temporary file database; the others run in memory. Unless a test says otherwise, tables hold rows when a migration runs: several SQLite checks apply only to populated tables. "A LoomCore connection" is one opened with `LoomCore.Database.open(url:)`, which on Apple's SQLite has `legacy_alter_table` and double-quoted string literals on.

A test that reads the statements of a run records them with `recordingExecutedSQL` (`12` §3.15). The recording holds the transaction statements LoomCore issues itself, under LoomCore's texts: `BEGIN EXCLUSIVE TRANSACTION`, `COMMIT TRANSACTION` and `ROLLBACK TRANSACTION`, and for a nested scope `SAVEPOINT <name>`, `RELEASE SAVEPOINT <name>` and `ROLLBACK TO SAVEPOINT <name>`, which a test matches by prefix because the name is LoomCore's. The restore of §6.11 rule 42 runs in an unstructured `Task` that the migrator creates inside the recorded call; such a task inherits the recording, so a test that asserts which settings statements a run issued finds them in the default recording (`12` §3.15). A case whose outcome depends on the SQLite library says so and decides by `sqlite3_libversion_number()` or by the behaviour itself; the two libraries measured are Apple's SQLite 3.54.0 and 3.43.2 (§12 Q10). A case that compares an error message of SQLite compares no more of it than the words quoted here.

- **`SchemaRenderingTests`**: exact DDL for every §5.1 table and view; STRICT mapping of each `Bindable`; `autoincrement`; composite keys; the rowid alias renders without `NOT NULL` and a table-level key with it; table option order; FK index suppression for a primary-key prefix, a unique-index prefix and `index: false`; `#Index`, `#Unique` and `@Table(checks:)`; table order (§6.1 rule 8): eight tables without foreign keys come out in the order of `Schema.tables`, a child listed before its parent comes after it, a self-referencing table keeps its place, and of two tables that reference each other the one listed first comes first; `renderDDL()` is exactly the statements of `createTableSQL()`, `createIndexSQL()` and the views in that order, each followed by a line feed, `;` and a line feed; executed through `execScript` on an empty database, that script creates every object also when a view definition ends in a `--` comment, each stored view text equals the rendered one, and the strict comparison with a fresh install of the same `Schema` reports no difference; `indexes` of a model holds its `@Column(index: true)`, `#Index` and `#Unique` entries in source order, `@Column(unique: true)` adds none, and `createIndexSQL()` renders the foreign-key indexes after the declared ones; a `strict: false` table renders an `.any` column without a type name, and `'00123'` written to it reads back as text.
- **`MigratorTests`**
  - Fresh install: baseline row, one row per migration, all tables, indexes and views; `user_version == migrations.count` for zero and for three migrations; no migration body ran.
  - Fresh install with `migrations: []`, then a run with one migration applies it (the release 1 → release 2 case).
  - `seed`: runs on fresh installs only and inside the creating transaction (a throwing seed leaves a file without any table, `_loom_migrations` included, and the error is `.migrationFailed(name: Migrator.baselineName, …)`); it can read a `ViewRecord`. A seed row without its parent row fails the fresh install with `underlying: .foreignKeyViolation` on a connection `open` returned and on a LoomCore connection, where `foreign_keys` is off and only the check after `seed` finds it; with `foreignKeyCheck = false` the same seed commits on the LoomCore connection (pins that the check is what refuses it).
  - Replay applies only unapplied migrations. The recording of a run with three pending migrations and no view to replace holds exactly three `BEGIN EXCLUSIVE TRANSACTION` statements; each is followed, before the next statement that starts with `BEGIN`, by one log insert, one `PRAGMA user_version` and one `COMMIT TRANSACTION`, in this order. No `ROLLBACK TRANSACTION` is recorded, and every other recorded statement that starts with `BEGIN` is the `BEGIN DEFERRED TRANSACTION` of a `read {}`.
  - Migration 2 of 3 throws: migration 1 stays applied (its log row, its schema change), nothing of migration 2 remains, migration 3 did not run, `user_version == 1`, the error is `.migrationFailed(name: <2>, underlying: <the body's error>)`.
  - Log against list: the list a proper prefix of the log → `.unknownMigrations` with the extra names; one migration renamed in the list → `.migrationHistoryMismatch(expected: <new name>, found: <old name>)`; two swapped → the same case with the first differing position; a name that differs from the log's in letter case only → `.migrationHistoryMismatch` (migration names are compared exactly). In each case `PRAGMA schema_version`, the log and `user_version` are as before.
  - Unmanaged database: a user table and no log → `.unmanagedDatabase`, and afterwards `sqlite_schema` has no `_loom_migrations` and `PRAGMA schema_version` is unchanged. The same for a database that holds only a view, and for an empty log table next to a user table.
  - Settings: `foreign_keys` restored to `ON` and, for a connection that had it off, to `OFF`. On a LoomCore connection `getLegacyAlterTable()` and both double-quoted-string flags are `true` before and after `migrate` and `false` inside a body (read there through the test's own reference to the database). On a connection `Database.open` returned, a run without pending migrations records no setting statement.
  - Cancellation: the task is cancelled inside a long body → `CancellationError`, not `.migrationFailed`; the migration is rolled back; `getForeignKeys()` on the same connection is `true` again.
  - Cancellation during a lock wait: a second connection holds the write lock of a WAL file; a task whose `migrate` has a pending migration and a 200 ms busy timeout is cancelled while its `BEGIN EXCLUSIVE` waits → `CancellationError`, not `.migrationFailed` with `.busy`, whether or not LoomCore's cancellable busy wait is present.
  - A failure in the second of two pending migrations leaves `foreign_keys` on and, on a LoomCore connection, `legacy_alter_table` and both double-quoted-string flags on, as they were.
  - Restore (test seams): with the database closed after the last step, `migrate` throws the restore's `LoomError`; when a step had failed before, the step's `.migrationFailed` is thrown. With a seam that makes `setLegacyAlterTable` throw, `foreign_keys` and the double-quoted-string flags are restored all the same.
  - Statement cache: a statement cached before a `migrate` that commits a step is prepared again afterwards (`statementStatistics.prepares` grows by one); after an up-to-date `migrate` it is served from the cache.
  - Non-destructive: a table, a column, an index and a view that `Schema` does not list, with rows where they hold any, are all there with their rows after a `migrate` with and without pending migrations; `validateSchema` returns them as warnings.
  - Errors outside a step: `migrate` on a closed database throws `LoomError.core(.databaseClosed)`, unwrapped; a `Schema` with a foreign key to a table record without a primary key → `.unsupported`, unwrapped, and an empty file stays empty.
  - Misspelt quoted column: a body running `UPDATE "attributes" SET "key" = lower("kee")` fails with `.migrationFailed` whose underlying message contains `no such column`, and the rows are unchanged; the same on a LoomCore connection.
  - Views on a device: a database of an earlier release holds the view `v_custom_data` over `attributes`. (a) A pending migration drops the column the view reads. (b) A pending migration drops `attributes` and a later statement renames a column of `user`. Both succeed, and afterwards the view has the definition of `Schema`. The same histories succeed in `MigrationTesting`. Each of them fails with `error in view` when the views are not set aside, which is what the test guards.
  - A view outside `Schema` that has an `INSTEAD OF` trigger: after a migration both are there with the same `sql`. Dropped with `dropView` in a body, both are gone. A raw `DROP VIEW` of it in a body fails the migration with `no such view`. Broken by a migration, the view stays, reading it fails, and validation reports `extraView`. The same view created as `"V_Extra"` with its trigger written `ON "v_extra"`: the trigger is there after the migration, which fails when `tbl_name` is compared byte for byte; `dropView("v_extra")` in a body drops it for good, and `createView("V_EXTRA", …, ifNotExists: true)` in a body leaves the original to be put back.
  - A failing migration leaves the views exactly as they were.
  - Pinned limit: with a trigger whose body reads a view, `renameColumn` in a body fails with `error in trigger`.
  - `rename(to:)` of a parent table on a LoomCore connection, once with rows in the child and once without: the child's `foreignKeyList` names the new table and an insert into the child succeeds.
  - FK check failure maps to `foreignKeyViolation`; neither the migration's changes nor a log row for it remain. The message (§6.3 rule 17, step 5): one orphan → `foreign key check failed: 1 row; (attributes, 7, user_file)`; eleven orphans in one table → `11 rows`, ten triples in the order of `pragma_foreign_key_check` and a final `, …`; an orphan in a `WITHOUT ROWID` table → `-` in place of the rowid. With orphans in two tables the test compares the count and the set of triples, not their order.
  - Transaction control: a script with `COMMIT` fails with nothing committed. In a body that first adds a column, each of `m.execute("COMMIT")`, `m.execute("  /* x */ end transaction")`, `m.execute(";ROLLBACK")`, `m.execute("BEGIN")` and `m.fetch("COMMIT", as: Int.self)` fails the migration with `underlying: .unsupported`; the column is not there afterwards, there is no log row, every recorded statement that starts with `COMMIT` or `ROLLBACK` is LoomCore's own `COMMIT TRANSACTION` or `ROLLBACK TRANSACTION`, and the transaction of the step ends with `ROLLBACK TRANSACTION`. `SAVEPOINT s`, `ROLLBACK TO s`, `RELEASE s` and `EXPLAIN COMMIT` run. Pinned LoomCore behaviour the guard stands for: `db.exec("COMMIT")` inside `transaction {}` leaves the earlier statement committed and throws `transactionScopeLost` at the next one.
  - View step: views created; replaced when the definition changed, with the view's `INSTEAD OF` trigger re-created, also one whose `ON` clause spells the view's name in another case; untouched when equal (`PRAGMA schema_version` unchanged across a second `migrate`), also for definitions written with a trailing `;`, a trailing newline and a trailing comment; a definition with a second statement → `.unsupported`; ordered.
  - View step under its lock (test seam between the first read and `BEGIN`): a connection of the same build replaces the view meanwhile → this run writes nothing more (`schema_version` changed once); a connection of a newer build applies a migration and its own view text meanwhile → this run leaves the view alone and throws `.unknownMigrations`.
  - Two builds, one list: build A and build B differ in one view definition only; each `migrate` replaces the view (`schema_version` changes at every alternation, the pinned cost of rule 19). After B adds a migration with an empty body, A's `migrate` throws `.unknownMigrations` and the view keeps B's text.
  - View step errors: a `.sql` definition with a syntax error → `.migrationFailed(name: Migrator.viewsName, …)`, and the views in the file are as before; a `.query` definition with a bound parameter → `.unsupported`, unwrapped, on an existing database and on an empty file, which stays empty.
  - `user_version`: after each of the cases above it equals the number of log rows without the baseline; a value changed by hand is left alone by a `migrate` that has nothing to apply (no statement of the recording starts with `PRAGMA user_version`) and equals the count again after the next migration that commits.
  - `hasCompletedMigrations`: `true` for an up-to-date database; `false` with a pending migration, with an unknown name, without a log table (and it creates none); works on a read-only database.
  - `migrate` inside a transaction → `.unsupported`, unwrapped; while another task holds a transaction it waits and succeeds; on a read-only database → `.unsupported`, also for a read-only LoomCore connection.
  - Names: a duplicate name, an empty name and a name starting with `_loom_` trap (exit tests).
  - Two connections, WAL file database, with a test seam that lets both classify before either writes. Fresh file: A creates the schema, then B proceeds; B's `migrate` succeeds and created nothing. Pending "002": A applies it, then B proceeds; B succeeds, the body ran once (it increments a row), the log has one row for it. B with a busy timeout shorter than A's body → `.migrationFailed` whose underlying error is `.busy`, and B wrote nothing.
  - The same on a file in `DELETE` mode: with waits shorter than the busy timeout B succeeds and the body ran once. With A inside its step for longer than B's busy timeout, B fails with a `LoomError` `.busy` that is not wrapped (its classification read waited), and B wrote nothing. `LoomORMError.isBusy` is `true` for this error and for the wrapped one of the WAL case.
  - Two `Database` instances on one file in one process, no seam: two child tasks call `migrate` with the same pending migration → both succeed and the body ran once. Pinned hazard: with a body that awaits `Task.sleep(for: .milliseconds(200))` and a 300 ms busy timeout on the second instance, the second `migrate` fails with an error for which `isBusy` is `true`, not before 300 ms, and the first commits after it.
  - An up-to-date `migrate` succeeds while another connection holds the write lock of a WAL file, and records no write.
  - A migration that drops a table and one that rebuilds a table succeed while change tracking is installed.
- **`SchemaValidationTests`**: one test per `SchemaDifference` case that `validateSchema` reports, `autoincrement` and `invalidView` included; warnings vs errors; `presentAs` for a pending column rename and for a pending table rename (a model `@Table("audit_log", formerly: ["audit"])` against a database that has `audit` → `.missingTable("audit_log", presentAs: "audit")`, no `.extraTable` for `audit` and no difference for its columns; with `formerly: ["log", "AUDIT"]` and both tables present → `presentAs: "log"` and an `.extraTable("audit")` warning; with `formerly: ["AUDIT"]` → `presentAs: "AUDIT"`, the entry as the model spells it; with `audit_log` and `audit` both present → no `.missingTable` and one `.extraTable("audit")` warning; without `formerly:` → `presentAs: nil`); a unique index satisfies a `unique` column and the reverse; a default written as `DEFAULT 0` matches `DEFAULT (0)`; an Int-keyed table validates whether its key was written `INTEGER PRIMARY KEY` or `INTEGER PRIMARY KEY NOT NULL`; a foreign key written `REFERENCES "user"` without a column list validates against the model and raises no decoding error; one two-column foreign key against two one-column ones → three `.foreignKey` differences for the table, and a model constraint with `ON DELETE CASCADE` against a stored one with `ON DELETE RESTRICT` → two; `detail` (§3.1): the cases match `.foreignKey` and `.indexDefinition` by case, table and name and never compare `detail`, the `detail` is not empty, and two validations of one unchanged database return equal lists; column order is ignored; `validateInDebug = false`. Two differences in two tables arrive in one `.schemaMismatch`; an up-to-date database whose table lacks a model column makes `migrate` throw `.schemaMismatch`, unwrapped. Names: a table created as `"User"` with the column `"ID"`, a child written `REFERENCES "USER" ("ID")` and an index named `IDX_User_File_User_ID` validate against the models of §5.1 without a difference; a table `"É"` for a model named `é` is `.missingTable("é", presentAs: nil)`. A virtual table with its shadow tables is one `extraTable` warning. The DEBUG check inside the transaction: a last pending migration that omits an index → `.migrationFailed(name:, underlying: .schemaMismatch(…))`, no log row for it, a list without `.committedMigrations`, and after the body is corrected the same file migrates. With two pending migrations of which the first omits the index: `.migrationFailed(name: <the second>, …)` whose list starts with `.committedMigrations([<the first>])`; the first has its log row and its changes, the second has neither; a second `migrate` on the file fails with the same differences and no `.committedMigrations` entry.
- **`RebuildTableTests`**: data copied with the mapping; an `.expression` copy changes a column's type in a `STRICT` table; the builder's foreign-key index and a remembered index of the same name do not collide; a remembered index with another name is re-created; a remembered index over a dropped column fails the migration with an underlying error whose message starts `no such column`; a trigger that reads a dropped column fails at the compile check, with nothing committed; a trigger on another table that writes to the rebuilt table neither blocks the rebuild nor stops working; child rows of a rebuilt parent with `ON DELETE CASCADE` survive, the child's `REFERENCES` text is unchanged and a child insert succeeds; a table created as `"User"` and rebuilt as `"user"` keeps its indexes; a table created as `"Ticket"` with the index `idx_Ticket_parent_id`, rebuilt as `"ticket"` with a foreign key on `parent_id`, ends with one index on that column and no error; `AUTOINCREMENT`: after the highest row was deleted and the table rebuilt, the next id is not the deleted one, also for a table that is empty when rebuilt; `getLegacyAlterTable()` is `false` after a rebuild whose rename failed; FK check passes.
- **`MigrationDSLTests`**: each `MigrationContext` and `AlterTable` operation renders the expected SQL and runs; `TableBuilder.foreignKey` creates the index and honours `index: false`; `execute("… \(value)")` binds the value. `rebuildTable` with `strict: false`, with `withoutRowID: true` and with both renders `)`, `) WITHOUT ROWID, STRICT` and `) WITHOUT ROWID` after the column list of `<name>_loom_new`, and `tableList` reports the options for the rebuilt table; a table that was not `STRICT`, rebuilt without the argument, comes out `STRICT`. `addColumn`: `nullable: false` without a default, `default: "CURRENT_TIMESTAMP"`, `default: "(1 + 1)"` each throw `.unsupported` on an empty table and record no `ALTER TABLE`. Storage class, on an empty `STRICT` table: `.integer` with `'abc'`, `1.5`, `9223372036854775808` and `x'00'`, `.real` with `'abc'`, `.text` with `0` and `x'00'`, `.blob` with `'x'` and `0` each throw `.unsupported` and record no `ALTER TABLE`; the same calls run on a table that is not `STRICT`. Pinned SQLite behaviour the check stands for: the raw `ALTER TABLE` of each of these pairs except `.text` with `0` succeeds on the empty `STRICT` table on every library, and an insert that takes the default then fails with the extended code 3091. On a populated `STRICT` table the outcome depends on the library (§6.15 rule 51), and the case asserts by `sqlite3_libversion_number()`. At 3054000 (Apple's 3.54.0) each of them fails with `type mismatch on DEFAULT`. At 3043002 (Apple's 3.43.2) each of them succeeds, the rows that existed read a value of the other class, and `PRAGMA quick_check` reports a `non-INTEGER`, `non-REAL`, `non-TEXT` or `non-BLOB` value for the column. At any other version the case asserts that all of them take the same one of these two branches and records which: the release between 3.43.2 and 3.54.0 that introduced SQLite's check was not determined. The matching literals run on a populated `STRICT` table: `.integer` with `0`, `-1`, `(0)`, `-9223372036854775808` and `TRUE`; `.real` with `1`, `-0.5` and `1e3`; `.text` with `'x'`; `.blob` with `x'00'`; `.any` with each of these; a nullable column of every class with `NULL`. A populated `STRICT` table that holds a row violating its `CHECK` (written under `ignore_check_constraints`): `addColumn` of a nullable column without a default fails with `CHECK constraint failed` at 3054000 and succeeds at 3043002 (§6.15, "Cost on 3.54.0"). `addColumn("ratio", .real, nullable: false, default: "1.5")` on a populated table: every row reads `1.5` and a following `addColumn` succeeds, on both libraries; what `PRAGMA quick_check` reports at that point is recorded and not asserted (§6.15, "`REAL NOT NULL` on 3.43.2"). Pinned raw statements, the same on both libraries: `ADD COLUMN` of a `NOT NULL` column without a default, of a `CURRENT_TIMESTAMP` default, of a `STORED` generated column and of `INTEGER DEFAULT 0 CHECK ("n" > 0)` each fail on a populated table and succeed on an empty one, and a `REFERENCES` column with `DEFAULT 1` fails on a populated table while foreign keys are enforced and succeeds on an empty one. `addColumn(references:)` renders the clause and the index, the result validates against the model of "005", and a default that names no parent row fails the migration at the foreign-key check. `dropColumn` of a foreign-key column throws `.unsupported` and records no `ALTER TABLE`, for a table created with the constraint and for a column added with `addColumn(references:)`, also when the name is given in another letter case; the raw `ALTER TABLE … DROP COLUMN` fails for the first table and succeeds for the second, which is the difference the check removes. Pinned SQLite refusals of `dropColumn`: an indexed column, a column named in a `CHECK`. Compile-fail: `m.database` in a migration body. Isolation, checked by a full build in Swift 6 language mode (`-typecheck` does not run the region checks): the declarations of §3.2 to §3.4 with every migration of §5.3 compile; a nonisolated `async` function awaits `migrator.migrate(db)` and the `MigrationTesting` functions; a helper that takes the `MigrationContext`, declared `@DatabaseActor` or `nonisolated(nonsending)`, is called from a body. Without `@DatabaseActor` on `MigrationContext` and `AlterTable` the same sources fail with `sending value of non-Sendable type '(inout TableBuilder) -> Void' risks causing data races`.
- **`MigrationTestingTests`**: `database(applying:)` returns the stated log rows and `user_version`, no view of `Schema`, and a connection with `open`'s settings; `applyNext` applies exactly the next migration to rows the test inserted; `assertMigratedSchemaMatchesFresh` passes on the worked example and fails, each with the matching difference, when "001" omits the index, when a migration uses `t.unique` where the model has `#Unique`, when a migration omits `autoincrement`, when a migration leaves a trigger behind, and when a migration rebuilds a table the model declares `@Table(strict: false)` or `@Table(withoutRowID: true)` without passing the option to `rebuildTable` (`.strict`, `.withoutRowID`), which passes once the option is given; a migration that builds every table of §5.1 with `TableBuilder` on an empty `initialSchema` matches the fresh install (`#Unique`, `#Index`, `@Table(checks:)`, a composite key, defaults, `autoincrement`, `index: false`); the "007" example of §5.3 passes, and fails with `.missingTable("note_fts", presentAs: nil)` when `seed` is removed, with `.trigger` when the migration omits a trigger (matched by table and name, not by `detail`), and with `.virtualTable` when the two texts differ; a history that removes `AUTOINCREMENT` by a rebuild passes although `sqlite_sequence` exists on the replayed side only; an index over an expression created with different expressions on the two sides fails; a `laterSchemas` entry is replayed from; `assertNoPendingModelChanges` fails on a model change and passes after the snapshot update.

Erase-on-schema-change is tested in `10` §11, where it is implemented.

## 12. Open questions

1. **`Migrator.adoptExisting`** for databases created outside Loom (validate, then write the baseline row). Proposed default: roadmap; 1.0 refuses such databases with `.unmanagedDatabase`.
2. **`destructiveOnDowngrade`**. Proposed default: roadmap; apps delete cache databases themselves on `.unknownMigrations`.
3. **Scope of the `CREATE TABLE` scanner** (rule 26). Proposed default: defaults, checks and `AUTOINCREMENT`; collations, generated columns and partial-index predicates are not compared by `validateSchema` in 1.0 and not declarable on the model.
4. **View dependency ordering.** Proposed default: order of `schema.views`; a topological sort over `sqlite_schema` references is roadmap.
5. **Automatic additive migrations in DEBUG** (`push`-style). Proposed default: not provided; `eraseDatabaseOnSchemaChange` covers development.
6. **Per-column `CHECK`** (`@Column(check:)`). Proposed default: not provided; `@Table(checks:)` covers it.
7. **Triggers that read a view.** They cannot fire or be compiled while views are set aside (§6.12 rule 45). Proposed default: a documented limit; setting triggers aside as well would stop audit triggers from seeing a data migration.
8. **Triggers of other tables after a rebuild.** `rebuildTable` compiles only the rebuilt table's own triggers (rule 30). Proposed default: not verified in 1.0; SQLite offers no statement that compiles a named trigger.
9. **`TableBuilder.unique` and composite `foreignKey`.** They build what no model declares. Proposed default: keep them for tables outside `Schema`; the strict comparison flags them on a `Schema` table. Alternative: remove them so the DSL cannot express more than the model.
10. **SQLite versions.** The SQLite behaviour this spec relies on was measured on two libraries with one probe program: Apple's SQLite 3.54.0 (the macOS 27 system library) and Apple's SQLite 3.43.2 (the library of the iOS 18.6 simulator runtime). The migrator sets `legacy_alter_table` and the double-quoted-string flags itself, so their defaults do not matter. The two libraries agree on the `ALTER TABLE` behaviours of §6.5, §6.11 and §6.12, on the two forms of `DROP COLUMN` in rule 58, on the statement forms of rule 57 and on the restrictions of `ADD COLUMN` that apply only to a table with rows. They differ in these places that this spec names: in `ADD COLUMN`, the storage-class check on a `STRICT` table, the whole-table pass after it, how the rows that existed read a `TEXT` column added with `DEFAULT TRUE` or `DEFAULT FALSE`, and what `quick_check` reports after a `REAL NOT NULL` default (all §6.15 rule 51); the text that follows `no such column` (§6.11 rule 41); and the order of the rows of `pragma_foreign_key_check` (§6.3 rule 17). SQLite 3.43.2 was released on 2023-10-10, after iOS 17.0 and macOS 14.0, so the system library of those first releases is older than 3.43.2. Its version was not determined (3.39.5 is expected, not confirmed) and nothing was run on it; every SQLite feature this spec uses is 3.38 or older. Chosen: keep the deployment targets; run `MigratorTests`, `RebuildTableTests` and `MigrationDSLTests` on an iOS 17.0 simulator runtime in Phase 2, together with a probe of the differences that `13-roadmap.md` §5.1 lists between the two measured libraries; raise the floor to iOS 17.2 and macOS 14.2 if that library differs in a way a rule depends on. Alternative: raise the floor now, which leaves 3.43.2 as the oldest library and drops the open measurement. Decided (project owner, 2026-12-24): keep the deployment targets and measure in Phase 2.
11. **`INSTEAD OF` triggers on views of `Schema`.** No migration body can create one, because the view is set aside (§6.19 rule 61), so `seed` plus a migration does not work for them. Decided (project owner, 2026-12-24): a documented limit; the application creates the trigger after `open` with `CREATE TRIGGER IF NOT EXISTS`. Alternative, not taken: a `Migrator` closure that runs after the view step on every database, fresh or migrated, inside a transaction of its own.
12. **Which migration a DEBUG mismatch belongs to.** Only the last pending migration is compared with `Schema` and rolled back; a defect in an earlier one of the same run is committed, and the database then has to be restored or deleted (§6.3 rule 21). Decided (project owner, 2026-12-24): keep one transaction per migration and name the committed migrations in the error. Alternative, not taken: let `eraseDatabaseOnSchemaChange` also erase on `.migrationFailed` whose `underlying` is `.schemaMismatch`, which deletes rows a migration has just touched.
