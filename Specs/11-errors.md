# 11 — Errors

## 1. Purpose

Loom's own calls throw four error types. `LoomCore.LoomError` carries everything SQLite and LoomCore report — connection, binding, decoding, locking failures — and passes through the ORM unchanged. `LoomORMError` covers what only the ORM can name: a row that is missing or stale, a constraint violation identified by table and columns, an unresolvable relationship, an unbound query, a schema that disagrees with the models, a migration that failed, a database Loom does not manage. `CancellationError` reports a cancelled task. Swift's `EncodingError` and `DecodingError` come from JSON-valued columns, whose values LoomCore encodes and decodes with `JSONEncoder`/`JSONDecoder`. This spec declares `LoomORMError`, fixes the mapping from SQLite extended result codes and messages to its constraint cases, and states which operations wrap and which propagate.

## 2. Requirements

1. `LoomORMError` MUST be a `public enum` conforming to `Error`, `Sendable`, `LocalizedError`, `CustomStringConvertible`, and `Equatable`, with exactly the cases declared in §3.
2. Every write entry point (04 §3, 06 §3, bulk `Query.update`/`delete` in 03 §3) MUST map a `LoomError` whose `sqlite == .constraint` to the matching `LoomORMError` constraint case before rethrowing.
3. Fetch, decode, transaction, gate, cancellation, and connection errors MUST propagate as `LoomError` or `CancellationError` without wrapping. A JSON-valued column that cannot be encoded or decoded MUST propagate Swift's `EncodingError` or `DecodingError` unchanged (§6.3).
4. The mapping MUST select the case from `LoomError.sqliteExtended` (12 §3.3) and MUST parse table and column names from SQLite's message only to fill associated values; parse failure MUST NOT change the selected case. The one case that also depends on the message is `.constraintTrigger` with the exact text `FOREIGN KEY constraint failed`, which is how SQLite reports a `RESTRICT` action and which MUST map to `.foreignKeyViolation` (§6.1).
5. An update that carries a version check and returns no row MUST distinguish `.notFound` from `.staleEntity` with the `existsByIDSQL` probe; an update without a version check MUST throw `.notFound` without a probe (04 §6.4).
6. `migrate` MUST wrap every error thrown while one of its steps runs — a migration, the fresh-install creation, the view pass — in `.migrationFailed(name:underlying:)`, with one exception: `CancellationError` MUST propagate unwrapped, and an error caught from a step while the task is cancelled MUST be replaced by `CancellationError` (09 §6.14 rule 48). `.schemaMismatch` and the two relationship errors from the validation after the last step, `.unknownMigrations`, `.unmanagedDatabase`, `.migrationHistoryMismatch` and every `.unsupported` raised before a step starts MUST be thrown unwrapped by the migrator itself. A `.schemaMismatch` found in DEBUG inside the transaction of the last pending migration is part of that step and is the `underlying` of `.migrationFailed` (§6.7).
7. `errorDescription` MUST be non-nil for every case. No text that Loom composes — an `errorDescription`, a `description`, a log line — MUST include a value bound to or read from a column, with one documented exception: primary-key values, which identify the row an error is about (`id` in `.notFound` and `.staleEntity`, row ids in the failed foreign-key check of a migration or of the seed). The same holds for every text LoomCore composes (12 §6.10 rule 50). Three kinds of text are outside this rule because neither library writes them: the message of a `RAISE` in the application's own trigger, the description of an error the application's own code threw inside a migration body, and Foundation's `DecodingError` and `EncodingError`, whose `String(describing:)` can quote a JSON value. Where Loom embeds one of the two Foundation errors in a text of its own it renders the case and the number of components of the coding path, never the path itself: a path component can be a key of a stored dictionary, which is a column value (§3, §6.9). A message of SQLite's that Loom embeds is SQLite's text as it came. Its constraint messages name tables, columns, indexes and constraints and hold no value; a few of its other messages repeat text that the application bound as an FTS5 query or as a JSON path (§6.9).
8. In DEBUG builds, a schema that disagrees with the declared models MUST fail at `open` (09 §6.3 rule 21) so that LoomCore decoding errors do not surface at fetch time in development.
9. The `entity` of `.notFound` and `.staleEntity` MUST be the table or view name (`T.tableName`) and `id` MUST be `String(describing: id)` (`00-overview.md`, Conventions).
10. No Loom code path MUST decide what to do by comparing an error's message or a reserved name. Every condition a caller or `Database.open` reacts to differently has its own case. The `RESTRICT` rule of requirement 4 is the single place where a SQLite message selects a case, because SQLite offers no code for it.

## 3. Public API

```swift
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
  public var errorDescription: String? { get }
}

extension LoomORMError: CustomStringConvertible {
  /// The case name, a colon, and the text of ``errorDescription``:
  /// `uniqueViolation: Unique constraint violated on user(email).`
  ///
  /// Declared so that `String(describing:)` and string interpolation print a text Loom
  /// composed. Without it Swift prints a reflection of the associated values, and for
  /// `migrationFailed` that includes the underlying error's own debug text.
  public var description: String { get }
}

/// Manual conformance: `migrationFailed` compares `name` and `String(describing: underlying)`;
/// every other case compares its associated values. Good enough for tests and
/// `removeDuplicates`-style use; not an identity of the underlying error.
extension LoomORMError: Equatable {
  public static func == (lhs: LoomORMError, rhs: LoomORMError) -> Bool
}

extension LoomORMError {
  /// Maps a LoomCore error raised by a write against `table` to an ORM error.
  ///
  /// Returns `nil` when `error` is not a `LoomError` with `sqlite == .constraint`; callers
  /// rethrow such errors unchanged. `table` is the unquoted name of the table the statement
  /// wrote and fills `uniqueViolation`/`notNullViolation` when the message cannot be parsed;
  /// `columns` is then empty and `column` is `""` (§6.1 rule 5).
  public static func constraintError(from error: any Error, table: String) -> LoomORMError?

  /// Whether `error` reports lock contention: a `LoomError` whose `sqlite` code is `.busy`, or
  /// ``migrationFailed(name:underlying:)`` whose `underlying` is such a `LoomError`.
  ///
  /// A `Database.open` that meets another connection's lock fails in either shape, depending
  /// on which of its statements had to wait (§6.7). A caller that retries tests with this
  /// function and never with a message. `false` for every other error, including
  /// `CancellationError`.
  public static func isBusy(_ error: any Error) -> Bool
}
```

`SchemaDifference` is declared in 09 §3; it is `Equatable` and `Sendable`.

### `errorDescription` texts

`description` is the case name as written in §3 without its labels, `": "`, and the text below.

| Case | Text |
|---|---|
| `notFound` | `"\(entity) with id \(id) was not found."` |
| `staleEntity` | `"\(entity) with id \(id) was modified by another writer; reload and retry."` |
| `uniqueViolation` | `"Unique constraint violated on \(table)(\(columns.joined(", ")))."`; without columns: `"Unique constraint violated on \(table)."` |
| `foreignKeyViolation` | `"Foreign key constraint violated: \(message)."` |
| `notNullViolation` | `"\(table).\(column) must not be NULL."`; with an empty `column` (§6.1 rule 5): `"A NOT NULL constraint was violated on \(table)."` |
| `checkViolation` | `"Check constraint violated: \(message)."` |
| `constraintViolation` | `"Constraint violated: \(message)."` |
| `unresolvedRelationship` | `"\(parent).\(property): no foreign key to \(parent) found on the child type."` |
| `ambiguousRelationship` | `"\(parent).\(property): several foreign keys to \(parent) on the child type (\(candidates.joined(", "))); add @Relation(inverse:)."` |
| `unboundQuery` | `"Query has no database; use db.from(T.self) or fetch(on:)."` |
| `schemaMismatch` | `"Schema differs from the declared models (\(n) difference(s)):\n"` followed by one line per element of the list, in list order, joined with `"\n"`; nothing follows the last line. The line of each `SchemaDifference` case is in the table "`schemaMismatch` lines" below. `n` does not count `.committedMigrations`, which is a note and not a difference (09 §3.1); that entry prints as `"Migrations committed earlier in this run and not rolled back: \(names.joined(separator: ", "))"` |
| `migrationFailed` | `"Migration \"\(name)\" failed: \(text)"`; for `Migrator.baselineName`: `"Creating the database schema failed: \(text)"`; for `Migrator.viewsName`: `"Creating the views failed: \(text)"`. `text` is `(underlying as? any LocalizedError)?.errorDescription ?? String(describing: underlying)`, except for a `DecodingError` or `EncodingError`, where it is the case and the number of components of the coding path, never the path itself: `DecodingError.dataCorrupted (coding path: 2 components)`, `EncodingError.invalidValue (coding path: 1 component)`, `DecodingError.keyNotFound (coding path: 0 components)` for an empty path. A case of either error that this build of Loom does not know prints as the type name alone, `DecodingError` or `EncodingError` |
| `unknownMigrations` | `"Database was written by a newer build: it contains migrations this build does not know (\(names.joined(", ")))."` |
| `migrationHistoryMismatch` | `"Migration history differs from this build's list: expected \"\(expected)\" where the database has \"\(found)\". A migration that already shipped was renamed, removed or reordered, or a new one was inserted before it."` |
| `unmanagedDatabase` | `"Database has tables or other objects but no Loom migration log; Loom did not create it."` |
| `unsupported` | the message |

`text` never goes through `localizedDescription`: for an error that is not a `LocalizedError`, Foundation answers with "The operation couldn’t be completed. (Module.Type error 1.)" and the cause is lost. `LoomError` is a `LocalizedError` whose description is its message (12 §3.19), so a failed statement in a migration reads `Migration "004-split-user-name" failed: duplicate column name: first_name`. The two Foundation coding errors are rendered by Loom because both fallbacks are wrong for them: they are `LocalizedError`s whose `errorDescription` is `nil` (measured on Swift 6.4.2), and their `String(describing:)` includes Foundation's debug description, which quotes the offending JSON value (`Cannot initialize Status from invalid String value …`, `EncodingError.invalidValue: nan (Double)`). Loom prints the case and how many components the coding path has, and not the path. For a dictionary-typed JSON column (`[String: T]`) a path component is a dictionary key, which is stored data, and a `CodingKey` does not say whether it names a property or a dictionary key: the stored text `{"alice@example.com": "nope"}`, decoded as `[String: Status]`, fails with the coding path `alice@example.com` (measured on Swift 6.4.2). The count holds no value and still tells a failure of the whole document (`0`) from one inside it. Both errors are enums that may gain cases, so the rendering has a branch for a case it does not know, which prints the type name. The error itself is untouched in `underlying`, where code that wants them finds `codingPath` and `debugDescription`.

### `schemaMismatch` lines

One line per `SchemaDifference` case (09 §3.1). `t`, `c`, `v` and `name` stand for the case's table, column, view, and index or trigger name, printed as SQL names without quotes; the other names are the case's labels. A line says what the database has and then what the model declares. `list(x)` is `x.joined(separator: ", ")`, or `none` when `x` is empty.

| Case | Line |
|---|---|
| `missingTable(t, presentAs: nil)` | `table t is missing` |
| `missingTable(t, presentAs: old)` | `table t is missing; table old exists (rename pending)` |
| `extraTable(t)` | `table t is not declared` |
| `missingColumn(table: t, column: c, presentAs: nil)` | `column t.c is missing` |
| `missingColumn(table: t, column: c, presentAs: old)` | `column t.c is missing; column t.old exists (rename pending)` |
| `extraColumn` | `column t.c is not declared` |
| `columnType` | `column t.c: type \(actual), expected \(expected.rawValue)`; an empty `actual`, which is a column declared without a type, prints as `none` |
| `columnNullability(expectedNullable: false)` | `column t.c is nullable, expected NOT NULL` |
| `columnNullability(expectedNullable: true)` | `column t.c is NOT NULL, expected nullable` |
| `columnDefault` | `column t.c: default \(actual ?? "none"), expected \(expected ?? "none")` |
| `primaryKey` | `table t: primary key (\(list(actual))), expected (\(list(expected)))` |
| `autoincrement(expected: true)` | `table t: AUTOINCREMENT is missing` |
| `autoincrement(expected: false)` | `table t: AUTOINCREMENT is not declared` |
| `foreignKey` | `table t: foreign key: \(detail)` |
| `missingIndex(unique: false)` | `table t: index on (\(list(columns))) is missing` |
| `missingIndex(unique: true)` | `table t: unique index on (\(list(columns))) is missing` |
| `extraIndex` | `index name on t is not declared` |
| `indexDefinition` | `index name on t: \(detail)` |
| `checks` | `table t: checks \(checks(actual)), expected \(checks(expected))`, where `checks(x)` writes each entry as `CHECK (<text>)`, joins them with `", "`, and is `none` for an empty list |
| `strict(expected: true)` | `table t is not STRICT, expected STRICT` |
| `strict(expected: false)` | `table t is STRICT, expected not STRICT` |
| `withoutRowID(expected: true)` | `table t is a rowid table, expected WITHOUT ROWID` |
| `withoutRowID(expected: false)` | `table t is WITHOUT ROWID, expected a rowid table` |
| `missingView(v)` | `view v is missing` |
| `extraView(v)` | `view v is not declared` |
| `viewColumns` | `view v: columns (\(list(actual))), expected (\(list(expected)))` |
| `invalidView` | `view v does not compile: \(message)` |
| `trigger` | `trigger name on t: \(detail)` |
| `virtualTable` | `virtual table t: \(actual), expected \(expected)` |
| `committedMigrations(names)` | `Migrations committed earlier in this run and not rolled back: \(names.joined(separator: ", "))` |

A list with a pending column rename and a missing unique index reads:

```
Schema differs from the declared models (2 difference(s)):
column user.email is missing; column user.mail exists (rename pending)
table tag: unique index on (owner_id, label) is missing
```

The lines hold names and schema text: a declared type, a default, a check expression, the definition of a virtual table, SQLite's message for a view that does not compile, and the `detail` that 09 composes for `foreignKey`, `indexDefinition` and `trigger`. None holds a column value (requirement 7). The wording of `detail` is diagnostic text and not part of the stable text (09 §3.1): the part of those three lines before it is fixed, what follows is whatever 09 composed, and code does not parse it. The same line is what Loom logs for a difference that is a warning (§6.10).

## 4. Macro expansion

None.

## 5. Generated SQL

None. The probe statement used for `.notFound` vs `.staleEntity` is `existsByIDSQL` from 01 §5 (`SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?`).

## 6. Semantics and edge cases

### 6.1 Mapping algorithm

`LoomORMError.constraintError(from:table:)`:

1. `guard let loom = error as? LoomError, loom.sqlite == .constraint else { return nil }`.
2. Read `loom.sqliteExtended` (12 §3.3). Select the case:

   | `sqliteExtended` | Case |
   |---|---|
   | `.constraintUnique`, `.constraintPrimaryKey` | `.uniqueViolation` |
   | `.constraintForeignKey` | `.foreignKeyViolation(message:)` |
   | `.constraintTrigger` with `loom.message == "FOREIGN KEY constraint failed"` | `.foreignKeyViolation(message:)` |
   | `.constraintNotNull` | `.notNullViolation` |
   | `.constraintCheck` | `.checkViolation(message:)` |
   | anything else, or `nil` | `.constraintViolation(message:)` |

   `nil` happens only on a `LoomError` constructed without an extended code (user code calling `LoomError.sqlite(_:message:)` by hand); the primary-only path still classifies correctly as a constraint.

   **`RESTRICT`.** SQLite enforces `ON DELETE RESTRICT` and `ON UPDATE RESTRICT` through an internal trigger program that raises, so the failure carries `SQLITE_CONSTRAINT_TRIGGER` (1811), not `SQLITE_CONSTRAINT_FOREIGNKEY` (787). Only a child row without a parent and a parent change under `NO ACTION` report 787. `.restrict` is Loom's default `onDelete` (02 §6.9), so without the second row above the most common foreign-key failure would arrive as `.constraintViolation`. The message is identical in both cases. A user trigger that runs `RAISE(ABORT, 'FOREIGN KEY constraint failed')` is classified the same way; any other trigger message stays `.constraintViolation`.
3. Fill associated values from `loom.message` using the stable formats below. The `UNIQUE`, `NOT NULL` and `FOREIGN KEY` formats have been unchanged since SQLite 3.8.2 (2013) and are produced by `sqlite3VdbeAddOp4` in `insert.c`/`vdbe.c`; the datatype message came with `STRICT` tables, and the text of a `CHECK` failure is described in rule 7 as it was measured:

   | Extended code | Message | Parse |
   |---|---|---|
   | UNIQUE / PRIMARYKEY | `UNIQUE constraint failed: t.a, t.b` | the list after `": "` is a run of `table.column` items that share the table; parsed in the order of rule 4 |
   | UNIQUE on an index that has an expression among its columns | `UNIQUE constraint failed: index 'idx_name'` | the list starts with `index '` → `table` = the `table` argument, `columns = []` (rule 4) |
   | NOTNULL | `NOT NULL constraint failed: t.a` | one `table.column` item, split at its first `.` (rule 4) |
   | FOREIGNKEY, and TRIGGER for a `RESTRICT` action | `FOREIGN KEY constraint failed` | message as-is |
   | CHECK | `CHECK constraint failed: name` for a named check; for an unnamed one `CHECK constraint failed: <expression>`, or `CHECK constraint failed: <identifier>` when the expression starts with a quoted identifier (rule 7) | message after `": "` |
   | DATATYPE | `cannot store TEXT value in INTEGER column t.a` | message as-is → `.constraintViolation` |

   Every message of this table, and every message quoted in rule 4, was produced on Apple's SQLite 3.54.0, the macOS system library.

4. Parsing the list of a `UNIQUE` message, in this order:
   1. Take the text after `UNIQUE constraint failed: `. A message without that prefix does not fit (rule 5).
   2. If the text starts with `index '`, SQLite named an index and no columns: `table` is the `table` argument and `columns` is empty. This test comes before any splitting, because an index name can contain `.` and `, `: the index `"u5.mixed, idx"` is reported as `index 'u5.mixed, idx'`.
   3. Otherwise the table is the text before the first `.`.
   4. The text after that `.` is split on the separator `", <table>."`: a comma, a space, the table just read, and a dot. The pieces are the columns, in SQLite's order. Splitting on `", "` alone would cut a column name that contains a comma: the columns `last, first` and `x.y` of the table `u7` are reported as `u7.last, first, u7.x.y` and parse as `["last, first", "x.y"]`.
   5. A text without a `.`, an empty table, or an empty piece does not fit (rule 5).

   The item of a `NOT NULL` message is split the same way at its first `.`: the table before it, the column after it. Three consequences follow from SQLite's text and are accepted. A table name that itself contains `.` mis-parses, because the table ends at the first `.`: column `c` of table `a.b` is reported as `a.b.c` and parses as table `a`, column `b.c`. A column whose name contains `, <table>.` reads as two columns, since SQLite's text is the same for both. Names are reported by SQLite unquoted and unescaped — a table `"my table"` appears as `my table`, a column `"a""b"` as `a"b` — and no unquoting is attempted. When the parsed table differs from the `table` argument (a trigger wrote another table), the parsed table wins because it names the table that actually failed.
5. Parse failure never changes the case. A message that does not fit rule 4 yields `.uniqueViolation(table: table, columns: [])` with `.constraintUnique` or `.constraintPrimaryKey`, and `.notNullViolation(table: table, column: "")` with `.constraintNotNull`; `table` is the `table` argument in both.
6. One datatype failure is not a constraint error and is not mapped. Text that is not an integer, written into a rowid alias (`INTEGER PRIMARY KEY`), fails with the primary code `SQLITE_MISMATCH` (20) and the message `datatype mismatch`, on `STRICT` and ordinary tables, for `INSERT` and `UPDATE`. Step 1 returns `nil` for it and the `LoomError` propagates with `sqlite == .mismatch`. The same value in any other column of a `STRICT` table is `SQLITE_CONSTRAINT_DATATYPE` (3091) and maps to `.constraintViolation`. Typed writes cannot produce it; a raw statement or a `Patch` built from untyped SQL can.
7. **`CHECK` messages.** `.checkViolation(message:)` carries SQLite's text after `": "`. A check declared as `CONSTRAINT name CHECK (…)` reports its name. Loom renders the entries of `@Table(checks:)` as unnamed `CHECK (<text>)` constraints (09 §5.1), and for an unnamed check the text is the expression as written, with one exception SQLite makes: when the expression starts with a quoted identifier, SQLite reports that identifier alone, without its quotes. `CHECK ("size" >= 0)` fails with `CHECK constraint failed: size`, and two checks that start with the same column, such as `CHECK ("size" >= 0)` and `CHECK ("size" < 1000)`, give the same message; `CHECK (length("label") > 0)` reports the whole expression, `CHECK constraint failed: length("label") > 0`. An expression that starts with a string literal is cut the same way (`CHECK ('a' <> "label")` reports `a`). An `INSERT` and an `UPDATE` report the same text. Measured on Apple's SQLite 3.54.0; not run on 3.43.2 or on the oldest supported system library (iOS 17.0, macOS 14.0). Loom does not change the DDL to avoid this (open question 8). A caller therefore matches `.checkViolation` as a case and reads `message` as a hint: it identifies the check only when no two checks of the table start with the same quoted identifier.

### 6.2 Which operations wrap

| Entry point | Wraps `.constraint` → `LoomORMError` | Notes |
|---|---|---|
| `insert`, `insert(contentsOf:)`, `insertIfAbsent`, `update(row)`, `update(id, …)`, `upsert`, `save` (04 §3) | yes | `table = T.tableName` |
| `delete(id)`, `delete(row)`, `delete(ids:)`, `Query.delete` (04 §3, 03 §3.5) | yes | FK `RESTRICT` on children surfaces as `.foreignKeyViolation`, although SQLite reports it with the trigger code (§6.1) |
| `Query.update` (03 §3.5) | yes | a `@Table(checks:)` expression failing surfaces as `.checkViolation` |
| Repository write methods (06 §3) | yes, by delegation | |
| `write {}` / `read {}` bodies | no | the body's own calls wrap. A deferred foreign key that is still violated when the scope ends makes LoomCore's `COMMIT` fail; that `LoomError` (`sqliteExtended == .constraintForeignKey`) propagates unmapped and LoomCore rolls the transaction back. Outside a scope the same statement is its own transaction, fails itself, and is mapped by the write that issued it |
| Steps of `migrate` (a migration, fresh-install creation, the view pass) | wrapped whole in `.migrationFailed`, except `CancellationError` | the `underlying` may itself be a `LoomError` with a constraint code; it is not re-mapped (§6.7) |
| Fetches, `find`, `require`, `exists`, `fetchCount`, observation, live refresh | no | reads cannot violate constraints |
| `db.fetch(_:as:)` and raw LoomCore calls | no | raw path is LoomCore's |

### 6.3 What propagates unchanged

| Error | Source | When |
|---|---|---|
| `LoomError` `.busy` | SQLite | lock contention after `busyTimeout`: `write {}` at `BEGIN`, an autocommit write at the statement. In a rollback-journal mode (`journalMode` other than `.wal`) a writer can also fail at `COMMIT`, when readers still hold the file, and a reader can fail while a writer commits. A write inside `read {}` is not subject to the timeout: it fails at once with `.busySnapshot` after another connection committed, and with plain `.busy` while another connection holds the write lock (10 §6.3 rule 5). `sqliteExtended` after a timeout is the primary code itself (raw value 5): SQLite reports `.busyTimeout` (773) in no case measured on 3.54.0 or 3.43.2, `.busySnapshot` (517) only for the stale-snapshot upgrade, and `.busyRecovery` (261) while another connection recovers a WAL. Callers match `sqlite == .busy`, or use `LoomORMError.isBusy(_:)` |
| `LoomError` `.interrupt` | SQLite | `db.interrupt()` from another thread |
| `CancellationError` | LoomCore | task cancelled at the gate or mid-statement |
| `LoomError.core(.databaseClosed)` | LoomCore | any call after `close()`, with one exception: subscribing to an observation, which ends normally without a value (07 §6.5 rule 26) |
| `LoomError.core(.transactionScopeLost)` | LoomCore | SQLite rolled the physical transaction back (interrupted write, `ON CONFLICT ROLLBACK`) or the scope outlived its connection |
| `LoomError.core(.typeMappingFailed)`, `.nullValue` | LoomCore decoding | a column's storage class or nullability does not match the model's property type. Thrown wherever a row is decoded, the `RETURNING` row of a write included; from a write it is thrown after the statement has written ("A decoding failure after a write" below) |
| `LoomError.core(.parameterCountMismatch)`, `.trailingSQL`, `.invalidScript` | LoomCore | raw SQL misuse |
| `LoomError` `.readOnly` | SQLite | a statement that writes on a `readOnly` database (10 §6). `write {}` itself does not fail there: `BEGIN IMMEDIATE` succeeds on a read-only connection, and the error comes from the first statement that writes. Also a write to a writable file in a directory that is not writable, with `sqliteExtended == .readOnlyDirectory`; `open` does not detect that case (10 §8) |
| `LoomError` `.cantOpen`, `.notADatabase` | SQLite, from `Database.open` | a read-only `open` of a file SQLite cannot read: a database in WAL mode without the `-wal` file, which a read-only connection cannot create, or a file that is not a database. `open` reads the file once so that these surface there and not at the first fetch (10 §6.1 step 2.2) |
| `LoomError` `.mismatch` | SQLite | text that is not an integer written into a rowid alias (§6.1 rule 6) |
| `EncodingError` | Swift, through LoomCore's `JSONBindable` | a JSON-valued column (`JSON<T>`, arrays and dictionaries; 01 §3) holds a value `JSONEncoder` rejects, such as a non-finite `Double`. Thrown while the value is bound, before that statement executes |
| `DecodingError` | Swift, through LoomCore's `JSONBindable` | the stored JSON does not decode as the property's type. Thrown by `fetch`, `find`, `require`, a `RETURNING` write, an observation's fetch and a live refresh. From a write it is thrown after the statement has written ("A decoding failure after a write" below) |

**Extended codes.** `LoomError.sqliteExtended` is filled from `sqlite3_extended_errcode` when the call fails (12 §3.3, §6.4). Neither Loom nor LoomCore sets the connection's extended-result-codes flag, so `LoomError.sqlite` keeps reporting primary codes and existing comparisons such as `error.sqlite == .constraint` keep working.

**JSON drift.** A JSON-valued column stores text. Changing its Swift type — adding a non-optional property to the `Codable` struct, renaming a key, changing an enum's raw values — changes no schema, so no migration is forced and `validateSchema` sees nothing. Rows written before the change then throw `DecodingError` when they are read. Loom does not wrap it: the error's `codingPath` and `debugDescription` name the key, which is the information needed, and code that already handles `DecodingError` keeps working. The remedy is a migration that rewrites the stored JSON (`json_set`, `json_remove`), or a decoder that tolerates the old shape (`init(from:)` with defaults). A `catch let error as LoomError` clause does not see these errors.

**Observation and live objects.** A `ValueObservation` hands its consumer whatever its fetch threw, unchanged: a `LoomError`, including one from the table-list read that classifies virtual tables (07 §6.13) and a `.busy` or `.interrupt` error the fetch did not cause (07 §6.5 rule 23), or a `DecodingError` from a JSON-valued column. It logs nothing. `LoomError.core(.databaseClosed)` is the exception: it ends the sequence normally (07 §6.5 rule 26). A live refresh that fails is retried when `isBusy(_:)` is `true` or its statement was interrupted; otherwise the failing type keeps its last snapshots, the other types are refreshed, and a DEBUG warning `live refresh failed: …` is logged (08 §6.3 rule 16). A `live(…)` call that waits for an object's verification throws what that refresh threw (08 §6.10 rule 34).

**Model/schema drift.** If a `STRICT` table's column was changed to a different type, or a property was made non-optional while rows hold `NULL`, the generated `read(from:startingAt:)` throws `LoomError.core(.typeMappingFailed)` or `.nullValue` at fetch time. The message names the column *index*, the storage class and the Swift type, and never the stored value (12 §6.10 rule 50). Loom does not translate these: they are LoomCore's decoding contract. The defence is 09 §6.4 DEBUG validation — `open` compares `tableInfo`/`tableList` with the declared `Schema` and throws `.schemaMismatch` before any fetch runs, so drift is caught at launch in development builds rather than at the first affected row in production. Release builds skip validation by design (09 §6.3 rule 21); a shipped drift surfaces as the LoomCore error, which carries the index and storage class needed to diagnose it.

**A decoding failure after a write.** The write statement has executed when its `RETURNING` row is decoded. A decoding failure of that row — `LoomError.core(.typeMappingFailed)` or `.nullValue`, or a `DecodingError` from a JSON-valued column — does not undo the write (04 §6.1 rule 8). Outside a transaction scope the write is committed, because resetting the statement ends the autocommit transaction, and observers are notified; inside `write {}` or `transaction {}` it rolls back with the scope when the error leaves it. This is the one error of a row write that does not mean "nothing was written". It can come from every method that returns a row (`insert(draft)`, `insert(row)`, `insertIfAbsent`, `update(row)`, the patch forms, `upsert`, `save`), and it propagates unchanged like the same error from a fetch: it is not mapped, and not reported as `.notFound` or `.staleEntity`. The usual cause is an update of a row that holds, in a column the update does not assign, a value this build cannot read, since `RETURNING` reports every column: an enum raw value written by a newer build, JSON text of another shape, a `NULL` under a property that became non-optional. A caller that needs all or nothing wraps the write in `write {}`. Measured on LoomCore 1.0.1 over Apple's SQLite 3.54.0: an `UPDATE … RETURNING` whose row cannot be mapped throws `typeMappingFailed`, and a second connection then reads the updated value; at the C API the update hook fires in the step and the commit hook in the reset of the abandoned statement.

### 6.4 `.notFound` versus `.staleEntity`

The rule is 04 §6.4; restated here for the catalogue.

1. `update(row)` executes `updateSQL` (`UPDATE … WHERE pk [AND "t"."version" = ?] RETURNING …`); the patch forms execute their rendered `UPDATE … RETURNING …`, with `AND "t"."version" = ?` when `expectedVersion` is given. Key and version predicates name their table (01 §5 rule 1). For a type with nothing to update, `updateSQL` is the text of `selectByIDSQL` (04 §6.3 rule 7); an empty result there is `.notFound`, never `.staleEntity`.
2. One row returned → success. A returned row that cannot be decoded is neither of the two cases: the update has happened and the decoding error propagates (§6.3, "A decoding failure after a write").
3. No row returned and the statement carried no version check (the type has no version column, or `expectedVersion` was `nil`): the row does not exist → `.notFound`. No second statement runs.
4. No row returned and the statement carried a version check: execute `existsByIDSQL` with the key. A row → `.staleEntity`; none → `.notFound`.
5. The probe runs as a separate autocommit statement unless the caller is inside a transaction scope; between the two statements another task may delete or insert the row, so the classification is best-effort (10 §6.5). Inside `write {}` it is exact.
6. `require(id)` throws `.notFound` on an empty result; it has no version to compare. `delete` returns `false`/`0` instead of throwing.
7. Both cases carry `entity: T.tableName` and `id: String(describing: id)`. For an `EntityID` that is `"<Entity>#<rawValue>"` (`User#42`, `UserFile#3B2C1A00-…`, 02 §3); for a bare `Int` or `String` key it is the value; for a composite key it is the generated struct's description. The type name and the table name therefore both appear in the error.
8. An update that a `BEFORE UPDATE` trigger skips with `RAISE(IGNORE)` returns no row and is classified by rules 3 and 4: `.notFound` without a version check although the row exists, `.staleEntity` with one (04 §6.1 rule 7).

### 6.5 Relationship resolution

`RelationshipLoader.loadToMany` resolves the child's foreign key once per `(parent type, child type, inverse)` and caches the result (05 §6.3 rule 3). Zero matches → `.unresolvedRelationship`; more than one without `@Relation(inverse:)` → `.ambiguousRelationship` listing the candidate column names. `parent` is the parent's table name and `property` the Swift property name the macro passed (05 §6.3). The error is thrown by the fetch that first needs the relationship; DEBUG `validateSchema` resolves every relationship at `open` so it is thrown there first (09 §6.4 rule 29).

### 6.6 `.unboundQuery`

A `Query` whose `database` is `nil` throws `.unboundQuery` from `fetch`, `fetchOne`, `fetchCount`, `update`, `delete` when no `on:` argument is given. `observe()` on such a query does not throw; it returns an observation whose first `next()` throws `.unboundQuery` (07 §6.5 rule 24). It is a thrown error rather than a precondition because unbound queries are legitimate values (view definitions, subqueries) and the mistake is a call-site omission.

### 6.7 Schema and migrations

`migrate` (09 §6.3) throws by this table. Nothing in it is decided by a message or a reserved name (requirement 10).

| Condition | Thrown | Wrapped |
|---|---|---|
| called inside a transaction | `.unsupported("migrate must not run inside a transaction")` | no |
| the database is read-only | `.unsupported("migrate on a read-only database")` | no |
| reading the log, a pragma or the schema fails before or between steps | the `LoomError` | no |
| rendering the schema or a view definition fails before a step starts | `.unsupported` (§6.8) | no |
| objects other than `sqlite_*` and `_loom_*` exist and the log has no rows | `.unmanagedDatabase`; `Database.open` throws it from its own read of the same condition, before it sets the journal mode (10 §6.1) | no |
| the declared list is a proper prefix of the log | `.unknownMigrations(extra names)` | no |
| log and list differ at a position within the list | `.migrationHistoryMismatch(expected:found:)` | no |
| fresh-install creation fails: a `CREATE` statement, the seed, the foreign-key check after the seed, the log rows, `BEGIN` or `COMMIT` | `.migrationFailed(name: Migrator.baselineName, underlying:)` | yes |
| a migration fails: its body, the foreign-key check, the log row, `BEGIN` or `COMMIT` | `.migrationFailed(name: <migration name>, underlying:)` | yes |
| DEBUG: the tables differ from `Schema` after the last pending migration | `.migrationFailed(name: <the last pending migration>, underlying: .schemaMismatch(…))`; the list starts with `.committedMigrations([…])` when the same run had committed a migration before it (09 §6.3 rule 21) | yes |
| the view pass fails | `.migrationFailed(name: Migrator.viewsName, underlying:)` | yes |
| the task is cancelled, in any step, or is found cancelled when a step's error is caught (09 §6.14 rule 48) | `CancellationError`; the step's own error is dropped | no |
| DEBUG validation after the last step finds non-warning differences | `.schemaMismatch(differences)` | no |
| DEBUG validation after the last step cannot resolve a relationship (09 §6.4 rule 29, 05 §6.3) | `.unresolvedRelationship`, `.ambiguousRelationship` | no |
| restoring the connection settings fails and the run had no other error | the `LoomError` | no |

- **Wrapped steps.** `underlying` is what the step threw: the body's own error, a `LoomError` (a statement, or `.busy` from `BEGIN EXCLUSIVE` when another connection migrates at the same moment and the busy timeout ran out), or `LoomORMError.foreignKeyViolation(message:)` from the check after a body or after `seed` (09 §6.3 rule 17 step 5). Its message is `"foreign key check failed: <total> rows; (<table>, <rowid>, <parent>), (<table>, <rowid>, <parent>), …"`: the number of rows the check returned, written `1 row` for one, then at most ten triples in the order SQLite reported them, joined by `", "`, and `", …"` after the tenth when there are more. `<table>` and `<parent>` are SQL names without quotes. `<rowid>` is the decimal rowid, or `-` for a row of a `WITHOUT ROWID` table, for which SQLite reports `NULL`. One dangling row reads `foreign key check failed: 1 row; (user_file, 7, user)`. The rowid is the one row datum in the text (requirement 7). The step's exclusive transaction is rolled back, and `foreign_keys`, `legacy_alter_table` and the double-quoted-string flags are restored before the error leaves `migrate` (09 §6.11 rule 42).
- **A busy open has two shapes.** Lock contention reaches the caller of `Database.open` or `migrate` either wrapped, as `.migrationFailed` with a `.busy` `LoomError` underneath (the wait was at a step's `BEGIN EXCLUSIVE`, which is where a second opener waits in WAL mode), or bare, as the `LoomError` itself (the wait was at a statement outside a step: the journal-mode statement of `open`, or, in a rollback-journal mode, the read that classifies the database, which an exclusive lock blocks there and not in WAL). Which one occurs depends on the journal mode and on timing, so a caller that retries tests `LoomORMError.isBusy(error)` (§3) and nothing narrower.
- **Cancellation** is not a failure of the migration. Wrapping it would make a cancelled launch look like a broken migration, and callers that treat `CancellationError` specially would miss it. A wait that cancellation does not interrupt, such as the wait for another connection's lock at `BEGIN EXCLUSIVE`, ends with its own error (`.busy`) after the task was cancelled; `migrate` checks `Task.isCancelled` when it catches a step's error and throws `CancellationError` in that case, so the outcome does not depend on whether LoomCore's cancellable busy wait (12 §3.16) is present.
- **`.schemaMismatch([SchemaDifference])`** comes from `Migrator.validateSchema` and from `migrate` in DEBUG when `validateInDebug` is on (09 §6.3 rule 21). When a migration ran in this `migrate`, the tables are compared inside the transaction of the last pending migration, before it commits. A mismatch rolls that migration back and is reported as `.migrationFailed` with the mismatch as `underlying`. `name` says which migration did not commit, not which one is wrong: migrations the same run committed before it stay committed, the defect can be in any of them, and the list then starts with `.committedMigrations(names)` (09 §6.3 rule 21, which also says what the developer does next). `migrate` never erases anything. With `eraseDatabaseOnSchemaChange`, DEBUG builds of `Database.open` erase the file and retry once when the failure is an unwrapped `.unknownMigrations`, `.migrationHistoryMismatch`, or `.schemaMismatch` with at least one table difference, and this `open` neither created the schema nor applied a migration (10 §6.1 step 5); the error of the second attempt propagates. `open` matches the case, never a message.
- **`.unknownMigrations`** is a downgrade and nothing else: the log matches the whole declared list and goes on. A renamed, removed, inserted or reordered migration is `.migrationHistoryMismatch` (09 §6.3 rule 16). The two call for different reactions: update the app, or correct this build's list.
- **`.unmanagedDatabase`** is thrown before anything is written: the migrator does not create its log table in a database it then refuses (09 §6.2), and `Database.open` reads the condition before it sets the journal mode (10 §6.1 step 2.2). What SQLite does on its own when any connection reads a file is not Loom's write: rolling back a hot journal, creating the `-wal` and `-shm` files beside a database that is already in WAL mode, and a checkpoint at close.

### 6.8 `.unsupported`

Every use, with the message's subject:

| Thrown by | When |
|---|---|
| `Database.open` (10 §6.1) | the requested journal mode was not applied (`"journal_mode \(requested.rawValue) unavailable; SQLite applied \(applied.rawValue)"`, which reads `journal_mode WAL unavailable; SQLite applied DELETE`; the raw values of `Database.JournalMode` are SQLite's upper-case names, and interpolating the enum itself would print the Swift case names); the file is write-protected and `readOnly` is `false` (`"database file is write-protected; open it with readOnly: true"`) |
| `Migrator.migrate` (09 §6.3 rules 12 and 13) | called inside a transaction; the database is read-only |
| view rendering (09 §6.3 rule 19) | a `.query` view definition binds parameters; a `.sql` definition holds more than one statement |
| `AlterTable.addColumn` (09 §6.15 rule 51) | a `NOT NULL` column without a literal default; a default that is not a literal; on a `STRICT` table, a literal default of another storage class than the column's (`"addColumn: the default does not have the column's storage class"`). SQLite refuses all three only on a table that has rows, so Loom refuses them on every table. Thrown inside a migration body, so `migrate` reports it as the `underlying` of `.migrationFailed` |
| `AlterTable.dropColumn` (09 §6.17 rule 58) | the column is the child column of a foreign key (`"dropColumn: the column is part of a foreign key; use rebuildTable"`). SQLite refuses it only when the key is a table constraint, which is how a fresh install writes it. Thrown inside a migration body |
| `MigrationContext.execute`, `fetch` (09 §6.17 rule 57) | the statement's first token is `BEGIN`, `COMMIT`, `END` or `ROLLBACK`, other than `ROLLBACK TO` (`"a migration body cannot run BEGIN, COMMIT, END or ROLLBACK; the migrator owns the transaction"`). Thrown before the statement is prepared, inside a migration body |
| DDL rendering (`createTableSQL()`, `renderDDL()`) and `ForeignKeyDescriptor.resolvedTargetColumns()` (02 §6.9 rule 3, 09 §6.1 rule 4) | a foreign-key target has no primary key |
| bulk `Query.update` / `Query.delete` (03 §6.4 rule 21) | checked in this order, before any statement, with `<verb>` being `update` or `delete`: the query has `GROUP BY`, `HAVING`, `DISTINCT`, `ORDER BY`, `LIMIT` or `OFFSET` (`"bulk <verb> on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET"`; on a joined or projected query the call does not compile, 03 §3.5); no predicate without `allRows: true` (`"bulk <verb> without a predicate; pass allRows: true"`); no assignment (`"bulk update without an assignment"`); an assignment to a primary-key column (`"bulk update assigns the primary-key column <column>"`, with the SQL column name, unquoted; of several such assignments the first in assignment order is named) |
| patch updates (04 §6.5) | `expectedVersion` on a type without a version column |
| `insert(draft)`, `insert(row)`, `insert(contentsOf:)`; `upsert` and `save` with `DO UPDATE`, which is a type whose `upsertUpdatesOnConflict` is `true` (01 §5 rule 6, 04 §6.1 rule 7) | the statement returned no row because a `BEFORE` trigger skipped it with `RAISE(IGNORE)` (`"insert into <table> returned no row; a trigger skipped it with RAISE(IGNORE)"`, and the same with `upsert`). The message names the table and nothing of the row. `insertIfAbsent` returns `nil` instead, and a skipped update or delete is no `.unsupported` (§6.4 rule 8) |
| `ValueObservation.AsyncIterator.next()` (07 §6.6 rule 29) | awaited inside a transaction scope of the same database |

Conditions that are deliberately *not* errors: observing a `WITHOUT ROWID` table (works at `notifyChanges` granularity, DEBUG warning, 07 §6.9 rule 37) or making one live (same granularity, no warning, 08 §6.8 rule 31); `observe(_:id:)` on a key that is not the rowid, or on a type whose relationships read its own table (table-level, 07 §6.9 rules 34 and 35). Any API that must exist for type-checking but is not implemented in 1.0 throws `.unsupported` rather than trapping.

### 6.9 Error ergonomics

```swift
do {
  // Tag declares #Unique<Tag>(\.ownerID, \.label) (09 §5.1).
  _ = try await db.insert(Tag.Draft(ownerID: user.id, label: "work", createdAt: .now))
} catch LoomORMError.uniqueViolation(_, let columns) where columns == ["owner_id", "label"] {
  // this owner already has the label
} catch let error as LoomError where error.sqlite == .busy {
  // retry
}
```

- Constraint cases carry unquoted SQL column names, not key paths. A helper that maps `columns` back to `KeyPath<Entity, …>` through `Entity.columnNames` is roadmap (§12).
- `LoomORMError` cases are matchable with `catch` patterns; `Equatable` makes `#expect(throws:)` with a specific value work in tests.
- `errorDescription` texts are stable, with one exception: the `detail` at the end of the `foreignKey`, `indexDefinition` and `trigger` lines of `schemaMismatch` (§3), whose wording 09 §3.1 leaves open. They contain table, column and migration names, SQLite's message, and for `.notFound` and `.staleEntity` the primary key; they never contain another column's value. A table with a natural key (an email address as primary key) therefore puts user data into these two descriptions. An app that logs errors and uses natural keys logs the case and the `entity`, not the text.
- `description`, which is what `String(describing:)` and `"\(error)"` print, is the case name and the same text. It is declared for one reason: the default reflection of `.migrationFailed` prints `underlying` with that error's own debug text.
- The errors Loom passes through keep their own texts. A `LoomError` whose message LoomCore composed never quotes a stored or bound value (12 §6.10 rule 50), and neither does one that carries a constraint message of SQLite's, which is what the mapped cases hold. Other messages of SQLite's can repeat text the application bound where SQLite reads the text as a small language of its own. A string bound as an FTS5 query comes back in the error for a query that does not parse: `MATCH ?` bound to `S3NTINELcol: x` fails with `no such column: S3NTINELcol`. A string bound as a JSON path comes back whole: `json_extract(doc, ?)` bound to `S3NTINEL.path` fails with `bad JSON path: 'S3NTINEL.path'` (both measured on Apple's SQLite 3.54.0). These arrive as the `message` of the `LoomError` the statement threw. An app that binds user input as an FTS5 query or as a JSON path treats that message as user data.
- A `DecodingError` or `EncodingError` from a JSON-valued column quotes the value when it is printed with `String(describing:)` or `debugDescription`: Foundation writes `Cannot initialize Status from invalid String value …` into it, and for a dictionary-typed column the coding path it prints holds the dictionary key. Its `localizedDescription` is a fixed sentence without the value. An app that logs these errors logs `localizedDescription`, or the case and the number of `codingPath` components, which is what Loom does where it embeds one (§3).
- SQLite's built-in constraint messages name tables, columns, indexes and constraints and contain no values. A trigger whose `RAISE` message is built from row data (`RAISE(ABORT, 'bad ' || NEW.secret)`) is the application's own text; it arrives in `.constraintViolation(message:)` unchanged, and keeping row data out of it is the trigger author's job.

### 6.10 Debugging aids

- `LoomCore.breakOnWarning()` is public; Loom routes every warning through it, so one symbolic breakpoint stops on both libraries' warnings. Loom's warnings, all DEBUG-only: observing a `WITHOUT ROWID` table (07 §6.9), a live refresh that failed (08 §6.3 rule 16, `live refresh failed: <text>`), a view key that matched several rows (02 §6.13 rule 2; the line names the view and its key columns, never the key value), a database used without `DatabaseConfiguration` (10 §6.1), a database erased by `eraseDatabaseOnSchemaChange` (10 §6.1), extra tables, columns, indexes and views found by `validateSchema` (09 §6.4), a connection setting that could not be restored after a `migrate` that failed for another reason (09 §6.11 rule 42). LoomCore adds its own, such as a task that outlived its transaction scope.
- DEBUG logging policy: Loom logs warnings and `validateSchema` differences through `os.Logger(subsystem: "Loom")`; a logged difference is its line of §3 ("`schemaMismatch` lines"). It never logs statements, bound values, or row contents, in any build. A warning about an error (a live refresh that failed) logs that error's `description` when it is a `LoomError` or a `LoomORMError`; for one of the two Foundation coding errors, the case and the number of coding-path components as in §3 (`live refresh failed: DecodingError.dataCorrupted (coding path: 1 component)`), never the path; and for any other error its type name and nothing else. It never interpolates a foreign error whole. A public statement trace is roadmap (10 §12); tests use LoomCore's `recordingExecutedSQL` (12 §3.15).
- `LoomError.message` for constraint errors is SQLite's text and names tables and columns, never values; it is safe to include in `errorDescription`. Messages LoomCore composes itself, such as decode failures, hold no value either (12 §3.20).

## 7. Safety defaults

- Constraint failures are never swallowed. `insertIfAbsent` uses `ON CONFLICT DO NOTHING`, which skips the row on a `UNIQUE` or `PRIMARY KEY` conflict and on nothing else; `NOT NULL`, `CHECK` and foreign-key failures throw (04 §6.2 rule 7). `OR IGNORE` and `OR REPLACE` are never generated.
- `OR REPLACE` is never generated (04 §7), so a unique violation never silently deletes rows.
- An error of a call the application made is thrown to that call. Loom does not downgrade it to a warning and does not run the call again; a caller that wants to retry on lock contention tests `isBusy(_:)` and retries itself. Work that Loom does on its own behalf has three exceptions, each stated where it is specified:
  - A live refresh that fails because the connection is busy or its statement was interrupted is run again after 100 ms, up to three times. A refresh that fails for good leaves the affected objects at their last value and is logged as a DEBUG warning, because no call is waiting for it; a `live(…)` call that does wait is thrown the error (08 §6.3 rule 16, §6.10 rule 34).
  - Inside `Database.open`, the journal-mode statement is issued again while it fails with `.busy`, until `busyTimeout` has passed since the first attempt. The last `.busy` then propagates to the caller of `open` (10 §6.1 step 2.2).
  - A polling read of `pollExternalChanges` that fails for a reason other than a closed database is skipped, and the next tick reads again (07 §6.8 rule 32).
- Error texts and log lines composed by Loom or LoomCore exclude column values; the only row data in them is a primary key (requirement 7). `String(describing:)` of a `LoomORMError` is such a composed text, not a reflection of its payloads.
- No decision, in Loom or expected of callers, rests on an error's message; conditions that need different handling are different cases.
- A row write that throws has written nothing, with one exception: an error thrown while the returned row is decoded leaves the write in place, committed when the call was outside a transaction scope (§6.3, "A decoding failure after a write"; 04 §6.1 rule 8). A caller that needs all or nothing wraps the write in `write {}`.

## 8. Errors

This spec is the error catalogue. Cases by origin:

| Origin spec | Cases |
|---|---|
| 02 | `notFound` (`require` on tables and keyed views), `unsupported` (foreign-key target without a primary key) |
| 03 | `unboundQuery`, `unsupported` (bulk writes, §6.8) |
| 04 | `notFound`, `staleEntity`, `uniqueViolation`, `foreignKeyViolation`, `notNullViolation`, `checkViolation`, `constraintViolation`, `unsupported` (`expectedVersion` without a version column; an insert or upsert that a trigger skipped with `RAISE(IGNORE)`) |
| 05 | `unresolvedRelationship`, `ambiguousRelationship` |
| 07 | `unboundQuery` (first `next()`), `unsupported` (observation awaited inside a transaction) |
| 09 | `schemaMismatch`, `migrationFailed`, `unknownMigrations`, `migrationHistoryMismatch`, `unmanagedDatabase`, `foreignKeyViolation` (the check after a migration and after `seed`, as `underlying`), `unsupported` (migrate inside a transaction or on a read-only database, view binders, a foreign-key target without a key, the `addColumn` forms SQLite cannot apply to existing rows, `dropColumn` of a foreign-key column, transaction control in `MigrationContext.execute`/`fetch`) |
| 10 | `unsupported` (journal mode, a write-protected file opened without `readOnly`), `unmanagedDatabase` (thrown by `open` before the first write) |

Not `LoomORMError`, and not wrapped: `EncodingError` and `DecodingError` from JSON-valued columns (01 §3; §6.3 here), `CancellationError`, and every `LoomError` listed in §6.3.

## 9. Interaction with other specs

- `04-writes.md` §6.4, §8 — where constraint mapping and the stale/not-found probe are invoked. §6.1 rule 8 — the write that stays when its returned row cannot be decoded (§6.3 here).
- `05-relationships.md` §6.3 — resolution errors and the DEBUG startup check.
- `07-observation.md` §6.5, §6.6 — `unboundQuery` on first `next()`, the transaction check, the normal end of an observation on a closed database.
- `08-live-objects.md` §6.3 rule 16 — the refresh pass calls `isBusy(_:)` to decide whether to retry, and logs a failure by the rule of §6.10.
- `01-models-and-macros.md` §3 — JSON-valued columns, the source of `EncodingError` and `DecodingError`.
- `02-identifiers.md` §6.9 — `.restrict` as the default `onDelete`, which is why the `RESTRICT` mapping of §6.1 matters.
- `09-schema-and-migrations.md` §6.2, §6.3, §6.4, §8 — `SchemaDifference`, the steps that are wrapped, `foreign_key_check`, the unmanaged, downgrade and history-mismatch conditions, `Migrator.baselineName` and `Migrator.viewsName`.
- `10-database-and-configuration.md` §6.1, §8 — errors from open, erase on schema change, read-only, busy, cancellation.
- `12-loomcore-changes.md` §3.3, §6.4 — `SQLiteExtendedResultCode`, `LoomError.sqliteExtended`, read from `sqlite3_extended_errcode` without the connection flag. §3.19 — `LoomError` as `LocalizedError`, which the `migrationFailed` text relies on. §3.20, §6.10 rule 50 — LoomCore's messages hold no stored value, which requirement 7 relies on. §3.15 — `recordingExecutedSQL`, which the test plan uses and which records LoomCore's own transaction statements with their exact texts.
- `03-query-dsl.md` §6.4 rule 21 — the checks of a bulk write, whose order and messages §6.8 lists.
- `07-observation.md` §6.8 rule 32 and `10-database-and-configuration.md` §6.1 step 2.2 — the polling read that is skipped and the journal-mode statement that `open` issues again, two of the three internal exceptions of §7.

## 10. Prior art and rationale

- **Ecto changesets.** `unique_constraint(:email, name: :users_email_index)` maps a named database constraint to a field error, which requires every constraint to be named and declared twice. Loom instead parses SQLite's stable message and reports columns by name; a key-path mapping helper can be layered on later.
- **GRDB `DatabaseError`.** Exposes `resultCode`, `extendedResultCode`, `message`, and `sql`. Loom relies on the same extended codes (surfaced through LoomCore's `LoomError.sqliteExtended`) and adds the parsed, typed cases GRDB leaves to the caller. GRDB's inclusion of the failing SQL in the error is not reproduced: generated SQL is static and the message already names the table.
- **SQLite extended result codes** (`https://sqlite.org/rescode.html`): `SQLITE_CONSTRAINT_*` are the only reliable discriminator; messages are stable but informational.
- **RelationalSwift.** One flat error enum mixing driver, binding, and ORM failures. Rejected: it hid the SQLite code, duplicated LoomCore's errors, and gave callers nothing to match on. Loom keeps LoomCore's errors as they are and adds a second enum only for ORM semantics.
- **`RESTRICT` by message.** SQLite gives a `RESTRICT` failure the trigger code and the foreign-key message (measured on 3.54.0 and 3.43.2: `DELETE` of a parent under `ON DELETE RESTRICT` → 1811, under `NO ACTION` → 787, a child insert without a parent → 787; all three with the text `FOREIGN KEY constraint failed`). The alternatives were to document that Loom's default action reports `.constraintViolation`, or to render `NO ACTION` instead of `RESTRICT`; the first makes the typed case useless for the common failure, the second changes when the check runs inside a statement.
- **Typed migrator cases instead of reserved names.** A history mismatch, an unmanaged database and a downgrade call for different reactions (correct this build's list, refuse the file, update the app), and `Database.open` itself must decide whether a DEBUG erase is allowed. Encoding them as `.unsupported` messages inside `.migrationFailed` would make that decision a string comparison.
- **No values in texts, in both libraries.** The promise used to cover `LoomORMError` only, while six LoomCore decode messages quoted the value they could not convert (`could not be mapped to Status from raw value …`). An enum column that holds a raw value written by a newer build of the app is an ordinary production failure, and `LoomError`'s message is its `localizedDescription` from LoomCore 1.1.0 on, so the value would have reached every log that prints errors. The alternative, scoping the promise to texts Loom composes and listing LoomCore's messages as exceptions, keeps LoomCore untouched and leaves the leak in place. The messages changed instead (12 §3.20).
- **`description` declared, not reflected.** Reflection is what `String(describing:)` gives an enum without `CustomStringConvertible`, and it prints `underlying` of `.migrationFailed` with that error's own debug text. Declaring the text costs the structured look of `uniqueViolation(table: "user", columns: ["email"])` in a debugger; the associated values are still there to match on.
- **One predicate for busy.** A busy open is wrapped or bare depending on the statement that waited. Unwrapping `.busy` at a step's `BEGIN` would make the wrapping rule depend on the failing statement (open question 5); wrapping the reads outside a step would give them a step name they do not have. `isBusy(_:)` leaves both rules as they are and gives the caller one test.
- **JSON coding errors stay Swift's.** Wrapping `DecodingError` in a `LoomORMError` case would drop the typed `codingPath` or duplicate it; mapping it to `LoomError.core(.typeMappingFailed)` belongs in LoomCore and would change behaviour for its existing users (12, open question 9).
- **Rejected:** a `datatypeViolation` case (`STRICT` type mismatch is a programming error caught by DEBUG validation; `.constraintViolation` with the message suffices); attaching the `SQLStatement` to errors (would leak bound values into logs); subclassing `LoomError` (it is a struct).

## 11. Test plan

- **`ErrorMappingTests`** (in-memory database, real constraints, each test asserts the thrown `LoomORMError` and its associated values)
  - `UNIQUE` on one column → `.uniqueViolation(table: "user", columns: ["email"])`.
  - Composite `UNIQUE (a, b)` → `columns == ["a", "b"]` in declaration order.
  - `INTEGER PRIMARY KEY` duplicate → `.constraintPrimaryKey` → `.uniqueViolation(table:columns: ["id"])`.
  - `BLOB PRIMARY KEY` duplicate (UUID key) → `.uniqueViolation(…, ["id"])`.
  - `WITHOUT ROWID` composite PK duplicate → both key columns.
  - Unique expression index (`CREATE UNIQUE INDEX … ON t (lower(name))`) → `.uniqueViolation(table: "t", columns: [])`.
  - Quoted table name `"my table"` and column `"a""b"` → parsed as `my table` / `a"b`.
  - Table name containing a dot → documented mis-parse; test pins the behaviour (`table == "a"`, `columns == ["b.c"]`).
  - Parse order of §6.1 rule 4, on tables created with raw DDL. A unique index over the columns `"last, first"` and `"x.y"` of the table `u7`: SQLite's text is `UNIQUE constraint failed: u7.last, first, u7.x.y` and the result is `.uniqueViolation(table: "u7", columns: ["last, first", "x.y"])`, so a column name with a comma and one with a dot both survive. A unique index named `"u5.mixed, idx"` over `(lower("name"), "kind")`, a name that holds both a dot and a comma: SQLite's text is `UNIQUE constraint failed: index 'u5.mixed, idx'` and the result is `.uniqueViolation(table: "u5", columns: [])`, with the table taken from the argument. `NOT NULL` on a column named `"we.ird"` → `.notNullViolation(table: "n1", column: "we.ird")`.
  - Texts that do not fit (§6.1 rule 5). No public path builds a `LoomError` with an extended code, so the parse step is called directly (`@testable import`): `UNIQUE constraint failed: nodot`, `UNIQUE constraint failed: t., t.b` and a text without the prefix → the `table` argument and `columns == []`; `NOT NULL constraint failed: nodot` → the `table` argument and `column == ""`, and `errorDescription` of that value is `A NOT NULL constraint was violated on <table>.`.
  - `NOT NULL` → `.notNullViolation(table:column:)`.
  - Immediate FK violation on insert → `.foreignKeyViolation`.
  - `ON DELETE RESTRICT` on parent delete, and `ON UPDATE RESTRICT` on a parent key update → `.foreignKeyViolation`; the same statements through the raw LoomCore path show `sqliteExtended == .constraintTrigger`, so the test fails if the message rule of §6.1 is dropped.
  - `ON DELETE NO ACTION` on parent delete → `.foreignKeyViolation` with `sqliteExtended == .constraintForeignKey` on the raw path.
  - Deferred FK violation at `COMMIT` inside `write {}` → propagates as `LoomError` (not wrapped) with `sqliteExtended == .constraintForeignKey`, and the transaction is rolled back. The same `insert` outside a scope → `.foreignKeyViolation`, because the autocommit statement fails itself.
  - `CHECK`, with SQLite's texts pinned (§6.1 rule 7; measured on 3.54.0). A named check written in raw DDL, `CONSTRAINT "size_max" CHECK ("size" < 1000)` → `.checkViolation(message: "size_max")`. A `@Table(checks:)` entry that starts with a function, `length("label") > 0` → `.checkViolation(message: "length(\"label\") > 0")`, the expression as written. An entry that starts with a quoted column, `"size" >= 0` → `.checkViolation(message: "size")`, the identifier alone. A table with the two entries `"size" >= 0` and `"size" < 1000` → `message == "size"` whichever of the two fails. Each is violated once by `insert` and once by bulk `Query.update`, with the same case and message.
  - `STRICT` datatype mismatch → `.constraintViolation` with SQLite's message.
  - Raw `INSERT` of the text `'abc'` into an `INTEGER PRIMARY KEY`, on a `STRICT` and on an ordinary table → `LoomError` with `sqlite == .mismatch`, and `constraintError(from:table:)` returns `nil` for it (§6.1 rule 6).
  - `RAISE(ABORT, 'msg')` in a trigger → `.constraintViolation(message: "msg")`; `RAISE(ABORT, 'FOREIGN KEY constraint failed')` → `.foreignKeyViolation` (documented consequence of the message rule).
  - Trigger writing another table fails → parsed table is the trigger's target, not the `table` argument.
  - `constraintError(from:table:)` returns `nil` for `.busy` and for a non-`LoomError`.
  - `isBusy(_:)` is `true` for a `LoomError` with `sqlite == .busy` (with and without an extended code) and for `.migrationFailed` wrapping one; `false` for `.migrationFailed` wrapping a constraint error, for `.migrationFailed` wrapping `.migrationFailed` wrapping a busy error (one level only), for a `.constraint` `LoomError`, for `CancellationError` and for a non-Loom error.
  - A `LoomError` built without an extended code → `.constraintViolation`.
- **`ErrorPropagationTests`**
  - `fetch` on a column with the wrong storage class → `LoomError.core(.typeMappingFailed)`, unwrapped.
  - `NULL` into a non-optional property → `LoomError.core(.nullValue)`, unwrapped.
  - DEBUG: the same drift makes `open` throw `.schemaMismatch` before any fetch.
  - `update(row)` on a missing row → `.notFound`; with a version column and a concurrent bump → `.staleEntity`.
  - Probe rule, with the calls made outside a transaction scope so that the recording holds none of LoomCore's transaction statements (`recordingExecutedSQL`, 12 §3.15): on a type without a version column, and for a patch without `expectedVersion`, an empty result records one statement, the `UPDATE` (no `existsByIDSQL`); with a version check it records two, the `UPDATE` and `existsByIDSQL`. The same versioned update inside `write {}`, whose error leaves the scope, records `BEGIN IMMEDIATE TRANSACTION`, the `UPDATE`, `existsByIDSQL` and `ROLLBACK TRANSACTION`, in that order.
  - A decoding failure after a write (§6.3). A row whose `status` column holds a raw value the enum does not have, written with raw SQL, is patched in another column outside a transaction scope: the call throws `LoomError.core(.typeMappingFailed)`, not `.notFound` and not a `LoomORMError`; a second connection reads the patched value, and an observation of the table emits. The same patch inside `write {}`: the error leaves the scope and the second connection reads the old value. The same with a JSON-valued column whose stored text does not decode → `DecodingError`, with the same two outcomes.
  - No retry of an application's call (§7): while a second connection holds the write lock and the busy timeout is 1 ms, `insert` outside a transaction scope throws `LoomError` with `sqlite == .busy`, and the recording holds the `INSERT` no more than once. The three internal exceptions are tested where they are specified (08 §11, 10 §11, 07 §11).
  - `require` → `.notFound` with `entity == T.tableName` and `id == String(describing: key)`, for an `Int` key, a `UUID` key, a composite key and a keyed view.
  - `T.all().fetch()` → `.unboundQuery`; `T.all().fetch(on: db)` succeeds.
  - Cancelled fetch → `CancellationError`.
  - Call after `close()` → `.databaseClosed`; subscribing to an observation after `close()` ends normally and throws nothing.
  - Migration body throwing `MyError` → `.migrationFailed(name:, underlying: MyError)`; log row absent; `foreign_keys` back on.
  - Migration body running `ALTER TABLE "user" ADD COLUMN "name" TEXT` on a table that has the column → `.migrationFailed` whose `errorDescription` contains `duplicate column name: name`.
  - Migration leaving a dangling child row → `.migrationFailed` whose `underlying` is `.foreignKeyViolation` with the message of §6.7. One dangling row with rowid 7 in `user_file`, whose parent is `user` → `foreign key check failed: 1 row; (user_file, 7, user)`. Twelve dangling rows in one table → the message starts `foreign key check failed: 12 rows; `, holds ten triples in rowid order and ends with `, …`. A dangling row in a `WITHOUT ROWID` table → its triple has `-` for the rowid. With dangling rows in two tables the test asserts the count and the set of triples, not their order across tables.
  - Fresh install whose seed throws → `.migrationFailed(name: Migrator.baselineName, …)`, and the same name when a `Schema` view does not parse there, because a fresh install creates the views in its own step; on an existing database, a `Schema` view whose definition does not parse → `.migrationFailed(name: Migrator.viewsName, …)`.
  - A second connection holds the write lock while `migrate` has a pending migration and a 1 ms busy timeout → `.migrationFailed` whose `underlying` is a `LoomError` with `sqlite == .busy`. The same on a file in `journalMode = .delete`, where the second connection holds `BEGIN EXCLUSIVE` → the bare `LoomError` from the classifying read. `isBusy` is `true` for both, and `sqliteExtended?.rawValue == 5` on the timeout.
  - A task cancelled inside a migration body → `CancellationError`, not `.migrationFailed`; log row absent; `foreign_keys` back on.
  - Log longer than the list → `.unknownMigrations` with the extra names; a migration renamed in the list → `.migrationHistoryMismatch(expected: <new name>, found: <old name>)`; two swapped, one removed, one inserted before a shipped one → `.migrationHistoryMismatch` naming the first differing position; a database with a user table and no log → `.unmanagedDatabase`, and `_loom_migrations` does not exist afterwards; through `Database.open` on a rollback-journal file the file's bytes are unchanged (10 §11).
  - DEBUG: a pending migration that leaves a declared column missing, and one that leaves a column with another type than the model declares → `.migrationFailed` whose `underlying` is `.schemaMismatch` holding `.missingColumn` and `.columnType` respectively; the log row is absent and the table is as before the migration. A pending migration that leaves a column the model does not declare does not fail, because an extra column is a warning (09 §6.4 rule 27): the migration commits and its log row exists. With two pending migrations of which the first is the faulty one: `name` is the second's, the list starts with `.committedMigrations([first])`, the first's log row exists, and the description's count leaves that entry out.
  - A task cancelled while `migrate` waits at `BEGIN EXCLUSIVE` for a second connection's lock, without LoomCore PR 11 → `CancellationError`, not `.migrationFailed` with `.busy` underneath.
  - A seed that inserts a child row without its parent on a connection with `foreign_keys` off → `.migrationFailed(name: Migrator.baselineName, …)` whose `underlying` is `.foreignKeyViolation` with the message `foreign key check failed: 1 row; (<child table>, <rowid>, <parent table>)` (§6.7); no table exists afterwards.
  - `migrate` on a read-only database → `.unsupported`; `open` of the same database does not throw. `migrate` inside `write {}` → `.unsupported`, unwrapped.
  - One test per row of the §6.8 table asserts `.unsupported`, with the exact message where §6.8 gives one, and that the refused call ran no statement that writes: the statements recorded while it ran (`recordingExecutedSQL`, 12 §3.15) hold no `INSERT`, `UPDATE`, `DELETE`, `CREATE`, `ALTER` or `DROP`. Statements that read are allowed, since `addColumn` and `dropColumn` read the table before they refuse. For the rows thrown inside a migration body the test records the whole `migrate`, on a schema without views (the migrator sets views aside with `DROP VIEW` before a body, 09 §6.12 rule 43) and with a pending migration whose body is the refused call alone; the recording then also holds LoomCore's `BEGIN EXCLUSIVE TRANSACTION` and `ROLLBACK TRANSACTION`, and `migrate` throws `.migrationFailed` with the `.unsupported` as `underlying`. Two rows are tested otherwise. `Database.open` has no connection to record on; its two refusals are tested in 10 §11, the journal-mode comparison through its internal seam (requested `.wal`, applied `.delete` → `journal_mode WAL unavailable; SQLite applied DELETE`) and the write-protected file with its bytes unchanged. The insert row is exempt, because there the statement ran and the trigger skipped it: the test asserts the message and that the table holds no new row.
  - Bulk-write messages (§6.8): for `update` and for `delete`, a query with each of `GROUP BY`, `HAVING`, `DISTINCT`, `ORDER BY`, `LIMIT` and `OFFSET` → `bulk <verb> on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET`; no predicate → `bulk <verb> without a predicate; pass allRows: true`; an update without an assignment → `bulk update without an assignment`; an update that assigns `id` → `bulk update assigns the primary-key column id`. A query that has both an `ORDER BY` and no predicate reports the first of the two, which pins the order of the checks.
  - Extended code without the connection flag: `sqlite == .constraint` and `sqliteExtended == .constraintUnique` on the same error.
  - `errorDescription` is non-nil for every case (exhaustive switch in the test), and `String(describing:)` of every case equals the case name, `": "` and that text.
  - `schemaMismatch` lines (§3): for every `SchemaDifference` case, an exhaustive switch in the test builds the value and compares `errorDescription` of `.schemaMismatch([value])` with the header and the line of the table, in both forms where the table has two (`presentAs` `nil` and set for `missingTable` and `missingColumn`; `expectedNullable`, `expected` and `unique` `true` and `false`) and with the `none` forms (an empty `actual` type, a `nil` default on either side, an empty primary key, an empty list of checks). A list of two differences preceded by `.committedMigrations(["a", "b"])` prints three lines in list order under a header that says `2 difference(s)`, and the text does not end with a newline.
  - **No column values in texts.** A sentinel string (`"S3NTINEL-7f3a"`) is bound as a non-key column value into a failing `insert` (unique, check and not-null violations), a failing bulk `Query.update` and a failing patch update, and is stored in a column that is then read as the wrong type: as a `UUID`, as a `TextDate`, and as a `String`-backed enum without that case (the three decode sites of 12 §3.20 that take text). For each thrown error, `errorDescription`, `String(describing:)` and `localizedDescription` do not contain the sentinel. A live object whose refresh fails on the enum column, and an observation that ends on it, leave nothing containing the sentinel in what Loom wrote to `os.Logger` during the test (captured with `OSLogStore`). The same sentinel used as a text primary key does appear in `.notFound`, which pins the documented exception.
  - **The JSON exception, pinned.** The sentinel as the raw value of an enum inside a JSON-valued column: the fetch throws `DecodingError`; its `localizedDescription` does not contain the sentinel and its `String(describing:)` does (Foundation's text; if a later Foundation stops quoting it, the exception in requirement 7 is dropped). Thrown from a migration body, the resulting `.migrationFailed` has `errorDescription == "Migration \"m\" failed: DecodingError.dataCorrupted (coding path: 1 component)"`, and neither that nor its `String(describing:)` contains the sentinel; `underlying` is the `DecodingError` itself. A live refresh failing the same way logs `live refresh failed: DecodingError.dataCorrupted (coding path: 1 component)` and no sentinel.
  - **A dictionary key is stored data.** A dictionary-typed JSON column (`[String: Status]`) whose stored text is `{"alice@S3NTINEL.example": "nope"}`: the fetch throws `DecodingError` whose `codingPath` has one component, the key, and whose `String(describing:)` contains the sentinel. Thrown from a migration body, `errorDescription` of the `.migrationFailed` is `Migration "m" failed: DecodingError.dataCorrupted (coding path: 1 component)`, and neither it nor `String(describing:)` of the `LoomORMError` contains the sentinel; a live refresh failing on that row logs no sentinel. The same with the dictionary inside a struct (`{"users": {"S3NTINEL-user-key": {"status": "nope"}}}`) → `(coding path: 3 components)`. Text that is not JSON at all → `DecodingError.dataCorrupted (coding path: 0 components)`. A draft whose JSON-valued struct holds `Double.nan`, inserted in a migration body → `Migration "m" failed: EncodingError.invalidValue (coding path: 1 component)`.
  - **JSON.** A row whose JSON column holds text that does not decode as the property's type: `fetch`, `find`, `require`, the first `next()` of an observation and a live refresh throw `DecodingError`, not `LoomError`; `insert` of a draft whose JSON-valued property contains `Double.nan` throws `EncodingError` and writes no row.
  - `Equatable`: equal associated values compare equal; `migrationFailed` compares by name and description; `migrationHistoryMismatch` by both names.

## 12. Open questions

1. **Key-path mapping for `uniqueViolation.columns`.** Proposed roadmap API: `extension LoomORMError { func violatedKeyPaths<T: Record>(in: T.Type) -> [PartialKeyPath<T>] }` built from `T.columnNames` and a macro-generated column→key-path table. Not in 1.0.
2. **`datatypeViolation` as its own case.** Proposed default: no; `STRICT` type errors are programming errors.
3. **Should `migrationFailed` re-map a constraint `underlying` to the ORM case?** Proposed default: no; migrations are raw SQL by design and the LoomCore error is more faithful.
4. **Localization of `errorDescription`.** Proposed default: English only; apps present their own messages.
5. **Should `.busy` at a migration's `BEGIN EXCLUSIVE` propagate unwrapped?** Chosen: wrapped, like every other failure of the step, so one rule covers the step and `name` says which migration could not start. A caller that retries on a busy database calls `LoomORMError.isBusy(_:)`, which also covers the bare `.busy` of a statement outside a step. The alternative makes "which errors are wrapped" depend on the statement that failed.
6. **A dedicated case for JSON decoding failures.** Proposed default: no (§10). Revisit if LoomCore wraps them (12, open question 9).
7. **Should Loom wrap `DecodingError` to keep the JSON value out of every text?** Proposed default: no. The error stays Foundation's (§10); Loom keeps the value out of the texts it composes by rendering the case and the number of coding-path components (§3), and documents that `String(describing:)` of the raw error quotes it (§6.9). Revisit with open question 6.
8. **Should Loom render `CHECK` constraints so that every violation reports its whole expression?** Proposed default: no; keep the DDL and document the message (§6.1 rule 7). SQLite reports an unnamed check that starts with a quoted identifier by that identifier alone, so `CHECK ("size" >= 0)` and `CHECK ("size" < 1000)` both fail with `CHECK constraint failed: size`. The alternative is to render every check as `CHECK ((<text>))`, which makes the message `(<text>)` in every case (measured on 3.54.0: `CHECK (("size" >= 0))` fails with `CHECK constraint failed: ("size" >= 0)`). It changes the DDL of 09 §5.1 and the texts that the strict comparison of `MigrationTesting` reads (09 §6.16), for a message that callers are told not to match on (§7).
