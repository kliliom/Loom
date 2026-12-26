# 00 — Loom overview

Loom is an ORM for Swift 6 built on [LoomCore](../../LoomCore), a type-safe, actor-isolated SQLite wrapper. LoomCore owns connections, statements, binding, expressions, transactions and services. Loom adds models declared with macros, a typed query builder, writes with drafts and patches, relationships, repositories, observation, live objects, and schema migrations.

This document is the entry point of the specification set. It states the goals, the vocabulary, the package layout, the decisions every other spec depends on, and the template each feature spec follows.

## Status of this spec set

| Version | Date | State |
|---|---|---|
| 0.1 | 2026-10-28 | First complete draft, pre-implementation |
| 0.2 | 2026-12-23 | Review pass over all specs: claims checked against the compiler and SQLite, contradictions between specs removed, several decisions revised (`13-roadmap.md` §4, "Decisions that changed during review") |
| 0.3 | 2026-12-23 | Second review pass, with every finding reproduced on Apple's SQLite build and Swift 6.4 before it was fixed: the `Query` type shape, the migrator's handling of views and of SQLite's connection defaults, the error catalogue, observation of virtual tables, live objects created inside transactions, and the roadmap's phase order |
| 0.4 | 2026-12-24 | Third review pass, again with every finding reproduced before it was fixed: isolation of the migration DSL, what `open` writes to a database it then refuses, the error-text promise extended to LoomCore's own messages, table-qualified key predicates in generated SQL, the type checker's limits and the named comparison methods, rowid precision for self-referencing types, names compared as SQLite resolves them, triggers and virtual tables |
| 0.5 | 2026-12-24 | The project owner confirmed the decisions the second and third review passes had left open. The open questions concerned are marked decided where they stand; no rule changed (`13-roadmap.md` §4, "Confirmed by the project owner") |
| 0.6 | 2026-12-24 | Final review before implementation, again with every finding reproduced before it was fixed: plain Swift `optional != nil` under LoomCore's `nil` operators, the names generated code hides (`Owner`, `Self`), what a write leaves behind when its returned row cannot be decoded, the two forms of `upsert`, the options of `rebuildTable`, the phase in which `Live` and `Schema` arrive, what the test-support recording sees, and the SQLite claims, run on 3.43.2 as well as on 3.54.0. What it decided is listed in `13-roadmap.md` §4, "Changed in the final review" |
| 0.7 | 2026-12-24 | The project owner confirmed the decisions of the final review and the five questions that earlier passes had left marked for decision. The open questions concerned are marked decided where they stand; no rule changed (`13-roadmap.md` §4, "Confirmed by the project owner") |
| 0.8 | 2026-12-26 | After the LoomBench rungs of Phase 7: the by-key deletes (`delete(_:id:)`, `delete(_:ids:)`) drop `RETURNING 1` and read the change count (`04` §6.8 rules 1 and 3, `01` §5 rule 7, `02` §6.7 rule 5). Decided by the project owner |

Specs are normative: implementation follows them, and a behaviour change requires a spec change first. Each spec ends with an *Open questions* section; `13-roadmap.md` collects them, and records which claims were verified by experiment (§5.1 there).

## Goals

1. **Safe by default.** Every generated statement binds values; identifiers are quoted; `foreign_keys` is on; WAL is on; tables are `STRICT`; a double-quoted name that matches no column is an error, not a string; no table, column or index is dropped automatically outside DEBUG builds; `col == nil` means `IS NULL` and never the constant `false`; typed IDs of different entities do not compare; a database that observes nothing pays for no hooks.
2. **Value types by default.** Fetched rows are `Sendable` structs. Reference-typed, observable *live objects* are opt-in.
3. **Static SQL for the hot path.** Macros render CRUD statements once per type as string constants with binder closures, executed through LoomCore's statement cache, so a by-key read or write costs a cache lookup, the binds and the step. The target is to stay close to hand-written LoomCore calls on cached statements. Earlier LoomBench runs put interpolated, uncached statements at roughly 2.5× raw SQLite per call and cached, pre-rendered SQL at roughly 1.1×; those figures come from different workloads and are indicative only. The LoomBench rungs for generated CRUD and DSL queries (`13-roadmap.md` Phase 7) are the measurement that counts.
4. **Decode by index, never by Codable.** Generated `read(from:startingAt:)` reads columns positionally with LoomCore `Bindable`. Codable row decoding was 3–7× slower in Point-Free's benchmark of GRDB.
5. **One query language.** Repositories, observation, live objects and views all sit on the same query types. There is no second, string-typed builder.
6. **Everything LoomCore supports is reachable.** Every `Bindable` is a valid column type; the JSON and FTS5 expression DSL works inside `where` and `select`; raw `SQLStatement`s can be executed and decoded into models.
7. **Explicit migrations.** Named, append-only migrations with a log table, a fresh-install fast path, foreign-key checks, and DEBUG-time schema validation against the macro-generated schema.

## Non-goals (1.0)

- Lazy loading or faulting. Relationships are eager, one level deep (`05-relationships.md`).
- Many-to-many and has-one-through relationships, relationships on views, composite foreign keys. Model the join table and query the far side.
- Unit-of-work / auto-flush. Writes are explicit calls.
- A `#sql` macro that validates SQL at compile time. A macro plugin cannot link SQLite; raw SQL is LoomCore interpolation plus `db.fetch(_:as:)`.
- Cross-process change notification beyond optional `PRAGMA data_version` polling.
- CloudKit or any sync.
- Multiple connections or a reader pool. LoomCore is one connection per `Database` on one global actor.
- Linux. LoomCore imports the system `SQLite3` module and `os`. The SQLite that Loom runs on is therefore Apple's build, whose connection defaults differ from a stock build; Loom sets the ones it depends on (below).

## Platform and toolchain

| | Loom | LoomCore |
|---|---|---|
| Swift tools | 6.0 (parameter packs, macros, `~Copyable`) | 6.0 |
| swift-syntax | 600+ | none |
| iOS / Mac Catalyst | 17 | 16 |
| macOS | 14 | 13 |
| tvOS | 17 | 16 |
| watchOS | 10 | 9 |
| visionOS | 1 | 1 |
| System SQLite features used | `RETURNING` (3.35), `STRICT` (3.37), row values (3.15), `->>` (3.38), `ALTER TABLE … DROP COLUMN` (3.35), the double-quoted-string switches of `sqlite3_db_config` (3.29), `json_group_array`, FTS5, update/commit/rollback hooks, authorizer | |

The floor is raised over LoomCore so that `Live` objects and the SwiftUI wrappers can use the Observation framework without availability gating.

**Connection defaults.** Apple's SQLite build opens every connection with double-quoted string literals enabled and with `legacy_alter_table` on (measured on 3.54.0 and on 3.43.2: `SQLITE_DBCONFIG_DQS_DML`, `SQLITE_DBCONFIG_DQS_DDL` and `SQLITE_DBCONFIG_LEGACY_ALTER_TABLE` all read 1). The first turns a misspelt `"column"` into a constant; the second stops `ALTER TABLE … RENAME` from rewriting references, which the SQLite documentation describes as the normal behaviour. Loom relies on neither default: `Database.open` turns both off, and the migrator sets the alter-table mode it needs for each step (`10` §6.1, `09` §6.11, §6.5 rule 30).

**SQLite versions.** The specs' statements about SQLite were run on two of Apple's builds: 3.54.0, the system library of macOS 27, and 3.43.2, the library of the iOS 18.6 simulator runtime. Where the two differ, the rule says so (`13-roadmap.md` §5.1 lists the differences). The system library of iOS 17.0 and macOS 14.0 is older than both: 3.43.2 was released on 2023-10-10, after those two releases shipped. Its version was not determined during review and it was not run; every SQLite feature in the table above is 3.38 or older. `13-roadmap.md` §5.2 lists what remains to be confirmed on it (`09` §12 Q10).

## Package layout

```
Loom/
  Package.swift
  Sources/
    Loom/                 library: protocols, Query, writes, relationships, repositories, observation, Live, schema, migrator, configuration, errors
    LoomMacros/           macro plugin: TableMacro, ViewMacro, IndexMacro (#Index, #Unique), ColumnMacro (marker), TransientMacro (marker), RelationMacro (marker), RepositoryMacro
    LoomTesting/          library for test targets: MigrationTesting, normalizedSQL(_:) (09 §3.4)
  Tests/
    LoomTests/            Swift Testing; behavioural tests on Database.openInMemory(configuration:)
    LoomMacrosTests/      swift-syntax assertMacroExpansion tests
    CompileFail/          fixtures that must not compile, built by a CI script that expects failure (03 §11)
  Specs/                  this spec set
```

Dependencies: `LoomCore` (path `../LoomCore` during development, tagged release later), `swift-syntax` for the macro target only. No other runtime dependency. `Loom` re-exports `LoomCore` (Conventions 8). Formatting follows LoomCore's `.swift-format` (2-space indent, 120 columns); tests use Swift Testing.

## Glossary

| Term | Meaning |
|---|---|
| **Record** | Any type Loom can decode from a result row and address by table or view name. Protocol `Record`. |
| **Table record** | A `Record` backed by a table: has a schema, a `Draft` and a `Patch`, and can be inserted. Protocol `TableRecord`. |
| **View record** | A `Record` backed by a view: read-only, carries its `ViewDefinition`. Protocol `ViewRecord`. |
| **Identified** | A `Record` with a primary key: a table with one, or a view that declares one. Protocol `Identified` (refines `Identifiable`). `IdentifiedTableRecord` adds update, upsert and delete by key, for tables only. |
| **Entity ID** | `EntityID<Entity, RawValue>`, a typed wrapper around the raw key so that `User.ID` and `File.ID` cannot be mixed. |
| **Composite ID** | A generated `struct ID: EntityIdentifier` grouping several key columns. |
| **Columns** | A generated namespace of `LoomCore.ColumnExpression<T>` values, one per column, used as `$0` in query closures and through key paths. |
| **Draft** | The generated insert type: the entity minus DB-generated columns, with defaults where the schema or the property's initial value supplies one. |
| **Patch** | The generated partial-update type: one `Field<T>` per updatable column. |
| **Field** | `enum Field<T> { case unset, set(T) }`: `.unset` leaves the column alone and `.set(value)` writes it. For an optional column that gives three states, because `.set(nil)` writes NULL. |
| **Query** | `Query<From, Row>` and, after joins, `Query2<From, J1, Row>` … `Query5`: order-independent values describing a SELECT (or, for `Query`, a bulk UPDATE/DELETE) over one record type and up to four joined ones. All conform to `QueryProtocol<From, Row>`. |
| **Bound / unbound query** | A query created from `db.from(T.self)` carries its database; `T.all()` does not and must be executed with `on:` or used as a view definition or subquery. |
| **Relationship** | A property holding another record (`File?`) or records (`[Attributes]`), filled eagerly by `fetch` and `find`. Not a column. |
| **Repository** | A `Sendable` object holding a `Database`, gaining CRUD and observation methods for one entity through constrained protocol extensions. |
| **Observation** | `ValueObservation<V>`, an `AsyncSequence` that re-runs a fetch after any committed change to the region it read. |
| **Region** | `DatabaseRegion`: the set of tables (and columns) a fetch read, recorded through SQLite's authorizer. |
| **Change tracking** | LoomCore's update, commit and rollback hooks plus the authorizer, installed on a connection when the first observation or live object is created. |
| **Live object** | `Live<Entity>`: a `@MainActor @Observable` class holding the latest snapshot of one row, refreshed after commits, with `isDeleted`. One instance per entity type and key per database. |
| **Schema** | `Schema(tables:views:)`: the macro-generated `TableSchema`s and view definitions the app declares as current. |
| **Migration** | A named, append-only step applied once per database, logged in `_loom_migrations`. |

## Decisions that bind every spec

These were settled during design and revised in the review pass; they are restated here so a reader of any single spec knows the ground rules. Where this summary and a feature spec differ, the feature spec wins.

1. **Macro names** are `@Table`, `@View`, `@Column`, `@Transient`, `@Relation`, `@Repository`, and the freestanding `#Index` and `#Unique`. **Protocol names** are `Record`, `TableRecord`, `ViewRecord`, `Identified`, `IdentifiedTableRecord`, `RowDecodable`, `ColumnNamespace`, `EntityIdentifier`, `DraftProtocol`, `PatchProtocol`, `JoinedRecord`, `QueryProtocol`, `Repository`. Protocols are not called `Table` or `View` because those names clash with SwiftUI for type lookup. A record is `Equatable`; the macros never add `Hashable`, which stays the author's choice, and never write `Identifiable`, which a keyed record has through `Identified` (`01` §3.5).
2. **Naming.** Table names are snake_case singular of the type name (`UserFile → user_file`). Column names are snake_case with acronym handling (`userID → user_id`, `htmlURL → html_url`). Both are overridable with `@Table("…")` and `@Column("…")`. A few names are refused by the macros because generated code or generated SQL gives them a meaning: the table name `excluded`, which an upsert reads as the proposed row, and the model names `ID`, `Live`, `Columns`, `Draft`, `Patch` and `OwningRecord` (`01` §6.6). A column may have any name; generated code reaches stored members through `self.`.
3. **Identifiers.** `typealias RawID = UUID` plus `var id: ID` generates `typealias ID = EntityID<Self, UUID>`. A key whose type is written `Int`, `Int32` or `Int64` is a rowid alias filled from `RETURNING`; an integer key the macro cannot see as one (typed with another record's `ID`, an alias or a user type) is bound explicitly like any other key (`02` §6.4 rule 6). Two or more `@Column(primaryKey: true)` properties generate a composite `ID` struct. A column typed `User.ID` is a foreign key to `User`, also when it is part of the key. The table's own `id` property is not one, however its `ID` type is spelled, and any other column typed with the model's own `ID` is a self-reference. A view may declare a key the same way; it is a declaration SQLite does not enforce.
4. **Queries.** Operators are LoomCore's typed `==`, `!=`, `<`, …; `== nil` / `!= nil` render `IS NULL` / `IS NOT NULL`, and `in` is typed (both in LoomCore, `12`); Loom adds the null-safe `.is(_:)`/`.isNot(_:)`, `between`, and `in` over a subquery. Each comparison operator and both connectives also have a named method (`.eq`, `.neq`, `.lt`, `.gt`, `.lte`, `.gte`, `.and`, `.or`), declared once each (`03` §3.6); the six comparisons are declared over `Bindable.NonNull` (`12` §3.21). A closure stays within the type checker's budget with at most five comparisons written with operators and with any number written with the named methods (`03` §6.5). Closures receive one `Columns` namespace per table of the query; `select` takes key paths or a closure returning one expression or a tuple of expressions, and a single selection yields the value itself, not a one-element tuple; tuple results are built with parameter packs. A join changes the query's type (`Query` → `Query2` → … → `Query5`, at most four joins), so the closures of every later clause are checked against exactly the tables joined so far; `QueryProtocol<From, Row>` names a query of any shape. Bulk `update` and `delete` exist on an unjoined, unprojected query only. Every query executes through `db.cached {}`; a raw `db.fetch(_:as:)` is cached only inside the caller's own `db.cached {}` (`10` §6.6 rule 3). `limit(_:)` and `offset(_:)` are bound parameters, and `fetchOne()` renders a literal `LIMIT 1` (`03` §6.2 rule 9).
5. **Writes** use static `INSERT`/`UPDATE`/`UPSERT … RETURNING` SQL, in which every column that is read carries its table name (`01` §5 rule 1). The row a write returns is the row as the statement wrote it, before any `AFTER` trigger (`04` §6.1 rule 6). An update that returns no row reports `.notFound`, or `.staleEntity` when it carried a version check. A write whose returned row cannot be decoded has nevertheless been executed: outside a transaction scope it is committed (`04` §6.1 rule 8). `@Column(version: true)` enables optimistic locking. The closure that builds a patch runs in the caller's isolation. Parent writes never touch relationship properties. `insertIfAbsent` skips on uniqueness conflicts only (`ON CONFLICT DO NOTHING`); `OR IGNORE` and `OR REPLACE` are never used.
6. **Relationships** are inferred syntactically (`File?` with a sibling `File.ID` column; bare `[X]` without `@Column`), disambiguated with `@Relation(via:)` / `@Relation(inverse:)` taking rooted key paths, resolved across types at runtime, and loaded eagerly one level deep with select-in batches inside the fetch's transaction. Tables only; views load none. A record cannot hold a to-one property of its own type (Swift rejects a struct that contains itself); a self-reference is the foreign-key column plus, where wanted, the to-many side.
7. **Repositories** are one protocol, `Repository<Entity>`, whose capabilities arrive through constrained extensions. `@Repository(T.self)` generates `Entity`, `database`, `init(database:)` and the conformance; the named interfaces `IdentifiedRepository<Entity>`, `WritableRepository<Entity>`, `WritableIdentifiedRepository<Entity>`, `ObservableRepository<Entity>` are requirement-free refinements the author may adopt explicitly.
8. **Observation** is built on new, opt-in LoomCore service hooks (`rowDidChange`, `connectionWillCommit`, `connectionDidRollback`, savepoint callbacks) and authorizer-recorded read regions. Change tracking is installed with the first observer or live object, not at `open`. One refetch per commit, coalesced; equal values are not re-emitted; an observation of one row filters by rowid where the key is the rowid and no relationship of the type reads the type's own table; an observation on a closed database ends without a value and without an error; a virtual table such as an FTS5 index is observed through its shadow tables; `notifyChanges(tables:)` and optional `data_version` polling cover writers Loom cannot see.
9. **Live objects** are `Live<Entity>` (`@MainActor @Observable @dynamicMemberLookup final class`), one instance per `(entity type, id)` per `Database` while referenced, refreshed in one batch per commit, silent when the row is unchanged, never auto-saved. An object created inside a transaction is read again once that transaction has ended, so it never keeps a rolled-back state, and a caller outside that transaction receives it only after that read (`08` §6.10 rule 34). A refresh that fails because the database is busy is retried; any other failure stops the failing type only.
10. **Schema and migrations.** `STRICT` tables by default (`DOUBLE → REAL`, `BOOLEAN → INTEGER`), `WITHOUT ROWID` opt-in, foreign-key columns indexed unless another index already covers them, further indexes declared with `#Index` / `#Unique`, checks with `@Table(checks:)`. `Migrator` keeps a `_loom_migrations` log, creates the current schema directly on fresh installs, replays unapplied migrations in exclusive transactions with `foreign_key_check`, sets views aside while a migration runs and replaces those whose definition changed, writes `user_version` with each log row, refuses a database it did not create without writing to it, and validates the live schema in DEBUG. Migration bodies have no access to `@Table` types and run on `DatabaseActor`. What `Schema` cannot describe, such as an FTS5 table or a trigger, is created twice: in `Migrator.seed` for fresh installs and in a migration for existing databases (`09` §6.9).
11. **Database facade.** Extensions on `LoomCore.Database`; `open(url:configuration:)` takes a required `DatabaseConfiguration` and applies a 5 s busy timeout, WAL, `synchronous = NORMAL`, `foreign_keys = ON`, `legacy_alter_table = OFF`, double-quoted string literals off and a 256-statement cache, then runs the migrator. A database Loom did not create is refused before any of these settings touches the file, and a write-protected file is refused unless `readOnly` is set. `read {}` / `write {}` wrap deferred / immediate transactions; nested, `write {}` is a savepoint and `read {}` is nothing.
12. **Errors.** `LoomORMError` for ORM-level failures, with constraint violations mapped from SQLite extended result codes, which LoomCore reads per failure without changing the connection's result-code mode. Every condition that needs its own handling is its own case. Nothing is decided by comparing messages, with one exception: SQLite's fixed text for a `RESTRICT` failure, which shares its result code with user triggers (`11` §6.1). LoomCore errors otherwise propagate unchanged, as do `CancellationError` and the `EncodingError`/`DecodingError` of JSON-valued columns. No text either library composes holds a column value (Conventions 3). Lock contention during `open` can arrive wrapped or bare; `LoomORMError.isBusy(_:)` is the one test for it.
13. **LoomCore changes** required by Loom are listed in `12-loomcore-changes.md`. They are additive except for six changes documented there: `close()` shuts services down, `== nil` renders `IS NULL`, the script guard rejects earlier, `LoomError` describes itself with its message, decode-failure messages no longer quote the stored value, and `ForeignKeyInfo.to` becomes optional. Two of them can stop code that was correct from compiling, and ordinary code meets one, the type of `ForeignKeyInfo.to`; the other is a comparison with `nil` of an optional nested three or more levels deep, outside a `Bool` context (`12` §6.9 rule 45). A plain Swift optional of one or two levels keeps Swift's own `== nil`, through eight overloads LoomCore declares next to the `nil` operators (`12` §3.12). Three more changes are visible only through `directAccess` or raw pragmas, and one more, a task that is already cancelled when it opens a transaction, applies if the cancellable busy wait ships (`12` §6.9 rule 43). LoomCore also gains a small C target, because `sqlite3_db_config` is variadic and cannot be called from Swift.

## Conventions

These apply to every spec.

1. **SQL text.** LoomCore's `SQLBuilder` joins fragments with single spaces, so a rendered statement reads `( "user_file"."size" > ? )`. Specs show rendered SQL in *normalised form*: runs of whitespace collapsed to one space, no space after `(` or before `)` and `,`, trimmed. `normalizedSQL(_:)` in `LoomTesting` (`09` §3.4) applies exactly this, leaving string literals and quoted identifiers alone, and behavioural tests compare through it. The static statements the macros generate (`insertSQL`, `selectByIDSQL`, …) are string literals already written in that form and are compared verbatim.
2. **`Expression`.** In every spec `Expression` means `LoomCore.Expression`. Foundation declares a struct of the same name (macOS 15, iOS 18), so a file that imports both must write `LoomCore.Expression` or the alias `SQLExpression` (`12` §3.17). Generated code always qualifies LoomCore's types.
3. **Names in errors and logs.** `entity` and `table` are SQL names (`T.tableName`, unquoted); `property` is a Swift property name; an id is `String(describing: id)`. Column values never appear in an error text or a log line that Loom or LoomCore composes. A primary key does, in `.notFound` and `.staleEntity`, because it is what identifies the row; with a natural key that is user data (`11` §6.9). So do the row ids listed by the failed foreign-key check of a migration or of the seed. Three kinds of text are written by neither library and are outside the rule: the message of a `RAISE` in the application's own trigger, the description of an error the application's own code throws, and Foundation's `DecodingError`/`EncodingError` for JSON-valued columns, whose debug text can quote a JSON value (`11` requirement 7, `12` §6.10 rule 50). Where Loom embeds one of those two errors in a text of its own, it prints the case and the number of coding-path components, not the path: a path component of a dictionary-typed column is a dictionary key, which is stored data (`11` §3).
4. **Transactions.** "Inside a transaction" always means "the calling task is inside a transaction scope of this database" (`isInTransaction`, `12` §3.8). A transaction held by another task is something to wait for at LoomCore's gate, never something to join.
5. **Executed statements in tests.** Test plans assert what ran through LoomCore's `recordingExecutedSQL` and `statementStatistics` (`12` §3.15), not through a tracing service of their own.
6. **Cross-references** name the file number, the section, and where needed the rule: `` `07` §6.3 rule 13 ``. Some specs number their rules continuously through §6 and others restart in each subsection; a reference always gives the subsection, so both read the same way.
7. **Isolation.** Unless a declaration says otherwise, members added to `Database` are isolated to `DatabaseActor`, and so are Loom's own types and functions that execute SQL: `MigrationContext`, `AlterTable`, the methods of `Migrator`, and `MigrationTesting`. `10-database-and-configuration.md` §6.7 lists every exception.
8. **Imports.** `Loom` re-exports `LoomCore` (`@_exported import LoomCore`). Generated code spells LoomCore's types with the module name (`LoomCore.ColumnExpression`), and that name must resolve in the file that applies the macro; with the re-export, `import Loom` is enough. `Loom` does not re-export Foundation: a file whose models use `UUID`, `Date` or `Data` imports it.

## The user-facing shape (reference example)

Every spec uses these declarations as its running example.

```swift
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
  var id: ID                      // primary key, UUID, generated typealias ID = EntityID<UserFile, UUID>
  var userID: User.ID             // foreign key to "user"."id", inferred from the typed ID
  var fileID: File.ID             // foreign key to "file"."id"
  var size: Int
  var count: Int
  var total: Int { size * count } // computed: ignored
  var file: File?                 // eager one-to-one via fileID
  var attributes: [Attributes]    // eager one-to-many via Attributes.userFileID
}

@View("v_custom_data")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}

@Repository(UserFile.self)
final class UserFileRepository {
  func large(minSize: Int) async throws -> [UserFile] {
    try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
  }
}

let config = {
  var c = DatabaseConfiguration()
  c.migrator = Migrator(
    migrations: [],
    schema: Schema(tables: [User.self, File.self, UserFile.self, Attributes.self], views: [CustomerEvent.self]))
  return c
}()
let db = try await Database.open(url: url, configuration: config)

let rows = try await db.from(UserFile.self).select(\.size, \.count).where { $0.size > 1024 }.fetch()   // [(Int, Int)]
let files = try await db.from(UserFile.self).where { $0.userID == someUser.id }.fetch()               // [UserFile], file and attributes loaded
let created = try await db.insert(UserFile.Draft(userID: someUser.id, fileID: someFile.id, size: 1, count: 2))
let patched = try await db.update(created.id) { $0.size = .set(4096) }
for try await current in db.observe({ db in try await db.find(UserFile.self, id: created.id) }) { … }
let live = try await db.live(UserFile.self, id: created.id)   // @MainActor, live?.size tracks commits
```

### Deviations from the original request

| Requested | Specified | Why |
|---|---|---|
| `db.from(UserFile.self).select(\.name, \.date).where { … }` | Same chain, terminated by `try await ….fetch()` | A query is a value; execution is explicit and `async`. |
| `@Repository(UserFile.self)` conforms the class to `IdentifiedRepository`, `WritableIdentifiedRepository`, … | The macro adds `Repository` only; the methods arrive through constrained extensions; the named protocols exist for the author to adopt | A macro sees only the token `UserFile`, not its conformances, so it cannot pick protocols without guessing. |
| `@View` | `@View("name")` with a required `static let definition` | Views must be creatable by the migrator; the name is the only argument the macro needs. The attribute does not collide with SwiftUI's `View` protocol (`01` §12). |
| Eager relationships | Eager, one level deep | Deeper eager loading on value types needs cycle rules and an include API; deferred to the roadmap. |

## Spec template

Every feature spec (`01` to `12`) has these sections in this order. Empty sections say "None."

1. **Purpose** — one paragraph.
2. **Requirements** — numbered MUST / SHOULD / MAY statements. These are the acceptance criteria.
3. **Public API** — Swift declarations with doc comments, exactly as they should land in `Sources/Loom`.
4. **Macro expansion** — input source and the generated output, suitable for `assertMacroExpansion`. Only for specs that own a macro.
5. **Generated SQL** — the statements rendered, with placeholders, for the running example.
6. **Semantics and edge cases** — ordered rules, including concurrency and transaction behaviour.
7. **Safety defaults** — what is on, off, or refused without the user asking.
8. **Errors** — which `LoomORMError` / `LoomError` cases, when.
9. **Interaction with other specs** — cross-references, by file name and section.
10. **Prior art and rationale** — which library the idea comes from and what was rejected.
11. **Test plan** — named test suites and the cases they must cover.
12. **Open questions** — anything unresolved, each with a proposed default.

## Feature index

| Spec | Title |
|---|---|
| `01-models-and-macros.md` | Models and macros: `@Table`, `@View`, `@Column`, `@Transient`, `#Index`, `#Unique`, protocols, naming, representations |
| `02-identifiers.md` | Identifiers: `EntityID`, rowid keys, composite keys, keys on views, foreign-key inference |
| `03-query-dsl.md` | Query DSL: `Query`, clauses, joins, projections, rendering, caching, raw SQL |
| `04-writes.md` | Writes: `Draft`, `Patch`, insert, update, upsert, delete, optimistic locking |
| `05-relationships.md` | Relationships: inference, resolution, eager loading |
| `06-repositories.md` | Repositories: `Repository`, capability extensions, `@Repository` |
| `07-observation.md` | Observation: change tracking, regions, `ValueObservation`, SwiftUI wrappers |
| `08-live-objects.md` | Live objects: `Live<Entity>`, identity map, refresh |
| `09-schema-and-migrations.md` | Schema metadata, DDL, `Migrator`, migration DSL, validation |
| `10-database-and-configuration.md` | Opening, configuration, `read`/`write`, actor model |
| `11-errors.md` | `LoomORMError` and SQLite error mapping |
| `12-loomcore-changes.md` | Changes required in LoomCore |
| `13-roadmap.md` | Implementation phases, collected open questions, revised decisions, verification record |
