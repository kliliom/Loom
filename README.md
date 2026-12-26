# Loom

An ORM for Swift 6 built on [LoomCore](https://github.com/kliliom/LoomCore), a type-safe, actor-isolated SQLite wrapper.

Models are `Sendable` structs declared with macros. The macros generate typed identifiers, a column namespace, insert and partial-update types and the static SQL of every by-key operation. Queries are values built with a typed DSL; relationships load eagerly; observation and live objects follow committed changes; a migrator keeps the database in step with the models.

## What Loom is

- **Models from macros**: `@Table` and `@View` on a struct generate `ID`, `Columns`, `Draft`, `Patch`, the row decoder and the CRUD statements. Rows are decoded by column index, never through `Codable`.
- **Typed identifiers**: `User.ID` and `File.ID` are different types and do not compare. A column typed `User.ID` is a foreign key to `User`.
- **A typed query builder**: `where`, `order`, `group`, `having`, `limit`, projections into values and tuples, up to four joins, subqueries, bulk `update` and `delete`. Every value is bound, every identifier quoted.
- **Writes that return the row**: `insert`, `update`, `upsert` and `delete` by key, drafts for inserts, patches with three-state fields for partial updates, optimistic locking with a version column.
- **Eager relationships**: to-one and to-many, one level deep, loaded in batches inside the fetch's transaction.
- **Repositories**: `@Repository(UserFile.self)` gives a class or struct the operations its entity supports.
- **Observation**: `ValueObservation`, an `AsyncSequence` that refetches after each commit that touched what the fetch read; `@Fetch` and `@FetchOne` for SwiftUI.
- **Live objects**: `Live<Entity>`, an `@Observable` main-actor object holding the latest snapshot of one row.
- **Migrations**: named, append-only migrations with a log table, a fresh-install path that creates the current schema directly, foreign-key checks, and schema validation in DEBUG builds.
- **Everything LoomCore has**: `Loom` re-exports `LoomCore`, so raw SQL with bound interpolation, transactions, the JSON and FTS5 expression DSL and the pragma helpers are available on the same `Database`.

## What Loom is not

- No lazy loading or faulting. Relationships are loaded eagerly, one level deep.
- No many-to-many or has-one-through relationships, no relationships on views, no composite foreign keys. Model the join table and query the far side.
- No unit of work and no auto-save. Every write is an explicit call.
- No compile-time validation of raw SQL.
- No connection pool: one connection per `Database`, serialised on the global `DatabaseActor`.
- No sync, and no change notification across processes beyond optional `PRAGMA data_version` polling.
- No Linux. LoomCore uses the system SQLite of Apple's platforms.

## Requirements

- Swift 6.0+ tools
- iOS 17+, Mac Catalyst 17+, macOS 14+, tvOS 17+, watchOS 10+, visionOS 1+
- Depends on [LoomCore](https://github.com/kliliom/LoomCore) 1.1.0 and, for the macro plugin, [swift-syntax](https://github.com/swiftlang/swift-syntax) 600+

## Installation

Add Loom to your Swift package dependencies:

<!-- doc-check: skip -->
```swift
dependencies: [
    .package(url: "https://github.com/kliliom/Loom.git", from: "1.0.0")
]
```

Then add the products to your targets. `LoomTesting` is for test targets only:

<!-- doc-check: skip -->
```swift
targets: [
    .target(name: "App", dependencies: [.product(name: "Loom", package: "Loom")]),
    .testTarget(name: "AppTests", dependencies: ["App", .product(name: "LoomTesting", package: "Loom")]),
]
```

## Quick Tour

The tour uses one small schema: users, files, a join table between them with two counters, and key-value attributes on the join rows.

### Models

```swift
import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID                      // EntityID<User, Int>; assigned by SQLite
  var name: String
}

@Table
struct File {
  typealias RawID = UUID
  var id: ID                      // EntityID<File, UUID>
  var path: String
}

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID     // foreign key to "user_file"."id"
  var key: String
  var value: String
}

@Table
struct UserFile {
  typealias RawID = UUID
  var id: ID
  var userID: User.ID             // foreign key to "user"."id"
  var fileID: File.ID             // foreign key to "file"."id"
  var size: Int
  var count: Int
  var total: Int { size * count } // computed: not a column
  var file: File?                 // to-one through fileID
  var attributes: [Attributes]    // to-many through Attributes.userFileID
}

@View("v_custom_data")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
}
```

Table and column names are the snake_case form of the Swift names (`UserFile` is `user_file`, `userID` is `user_id`); `@Table("name")` and `@Column("name")` override them. Tables are `STRICT`, a non-optional property is `NOT NULL`, and a foreign-key column is indexed. A file whose models use `UUID`, `Date` or `Data` imports Foundation itself.

### Open

```swift
var config = DatabaseConfiguration()
config.migrator = Migrator(
  migrations: [],
  schema: Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self],
    views: [CustomerEvent.self]
  )
)

let url = URL.documentsDirectory.appending(path: "app.sqlite")
let db = try await Database.open(url: url, configuration: config)

// For tests and scratch work
let scratch = try await Database.openInMemory(configuration: config)
```

The configuration is required. `Database.open(url:)` without one is LoomCore's `open`: a connection with SQLite's defaults and no schema. On an empty database the migrator creates the tables, indexes and views of `Schema`.

### Insert

```swift
let user = try await db.insert(User.Draft(name: "ada"))          // user.id assigned by SQLite
let file = try await db.insert(File.Draft(path: "/tmp/a.txt"))   // id defaults to a new UUID
let created = try await db.insert(
  UserFile.Draft(userID: user.id, fileID: file.id, size: 2048, count: 2)
)
_ = try await db.insert(Attributes.Draft(userFileID: created.id, key: "colour", value: "red"))
```

Every write returns the row as the database wrote it, and no result is discardable: write `_ =` when you do not need it.

### Find

```swift
let id = UserFile.ID()                                       // some key
let found = try await db.find(UserFile.self, id: id)         // UserFile?
let row = try await db.require(UserFile.self, id: id)        // throws LoomORMError.notFound
let isThere = try await db.exists(UserFile.self, id: id)
let several = try await db.find(UserFile.self, ids: [id])    // input order, missing ids skipped
```

### Query

```swift
let user = try await db.require(User.self, id: User.ID(rawValue: 1))

let files = try await db.from(UserFile.self)
  .where { $0.userID == user.id && $0.size > 1024 }
  .order(\.size, .desc)
  .limit(20)
  .fetch()                                                           // [UserFile]

let pairs = try await db.from(UserFile.self).select(\.size, \.count).fetch()   // [(Int, Int)]
let count = try await db.from(UserFile.self).where { $0.size > 1024 }.fetchCount()

let paths = try await db.from(UserFile.self)
  .join(File.self) { $0.fileID == $1.id }
  .where { $1.path.like("/tmp/%") }
  .select { ($0.id, $1.path) }
  .fetch()                                                           // [(UserFile.ID, String)]

let perUser = try await db.from(UserFile.self)
  .select { ($0.userID, $0.size.sum()) }
  .group { [$0.userID] }
  .fetch()                                                           // [(User.ID, Int?)]
```

A query is a value: building one touches no database, and `fetch()`, `fetchOne()` and `fetchCount()` execute it. `column == nil` renders `IS NULL`. Keep a closure to at most five comparisons written with operators; for longer predicates chain `where` calls or use the named forms `.eq`, `.neq`, `.lt`, `.gt`, `.lte`, `.gte`, `.and`, `.or`:

```swift
let wanted = try await db.from(UserFile.self)
  .where { $0.size.lt(10).or($0.count.lt(10)).or($0.size.eq(512)).or($0.count.eq(7)).or($0.size.gte(4096)).or($0.count.gt(100)) }
  .fetch()
```

### Relationships

```swift
let rows = try await db.from(UserFile.self).fetch()
for row in rows {
  print(row.file?.path ?? "", row.attributes.map(\.key))   // loaded with the fetch
}

let bare = try await db.from(UserFile.self).excludingRelationships().fetch()   // file == nil, attributes == []
```

`var file: File?` beside a `fileID: File.ID` column is a to-one relationship, and a bare `var attributes: [Attributes]` is a to-many one, resolved through the child's foreign key. Both are filled by `fetch` and `find`, one level deep. They are not columns: they cannot be filtered on or selected, and no write touches them. The row a write returns has them empty.

### Update and patch

```swift
let id = UserFile.ID()

// Partial update: only the fields that are set are written
let patched = try await db.update(id) { $0.size = .set(4096) }

// Full-row update
var row = patched
row.count = 3
let updated = try await db.update(row)

// Insert or update by primary key
let saved = try await db.upsert(updated)

// Delete; true when a row was deleted
let wasDeleted = try await db.delete(UserFile.self, id: saved.id)

// Bulk writes return the number of rows
let cleared = try await db.from(UserFile.self).where { $0.size == 0 }.update(\.count, to: 0)
let removed = try await db.from(Attributes.self).where { $0.key.like("tmp%") }.delete()
```

A patch field is a `Field<T>`: `.set(value)` writes, `.unset` leaves the column alone, and for an optional column `.set(nil)` writes `NULL`. Several writes become atomic inside `write {}`:

```swift
try await db.write { db in
  let user = try await db.insert(User.Draft(name: "grace"))
  let file = try await db.insert(File.Draft(path: "/tmp/b.txt"))
  _ = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 10, count: 1))
}
```

### Observe

```swift
let id = UserFile.ID()

// One row; emits nil while no row has the key
let rowTask = Task {
  for try await current in db.observe(UserFile.self, id: id) {
    print(current?.size ?? -1)
  }
}

// A query
let listTask = Task {
  for try await files in db.from(UserFile.self).where { $0.size > 1024 }.observe() {
    print(files.count)
  }
}

rowTask.cancel()
listTask.cancel()
```

The first element is the current result. A new one follows each commit that touched what the fetch read, unless the result is equal to the last one delivered. In SwiftUI, `@Fetch` does the same for a view:

```swift
import SwiftUI

struct FilesView: SwiftUI.View {
  @Fetch(UserFile.all().where { $0.size > 1024 }.order(\.size, .desc)) var files

  var body: some SwiftUI.View {
    List(files) { file in
      Text(file.file?.path ?? "")
    }
  }
}

struct RootView: SwiftUI.View {
  let database: Database?

  var body: some SwiftUI.View {
    FilesView().loomDatabase(database)
  }
}
```

### Live objects

```swift
let id = UserFile.ID()

if let live = try await db.live(UserFile.self, id: id) {     // Live<UserFile>, on the main actor
  print(live.size, live.isDeleted)
  _ = try await db.update(live.id) { $0.size = .set(5) }      // the commit refreshes the object
}
```

A `Live` object is `@Observable` and `@MainActor`, has no setters, and is unique per key and database while referenced. When its row is deleted, `isDeleted` becomes `true` and the last snapshot stays readable.

### Repositories

```swift
@Repository(UserFile.self)
final class UserFileRepository {
  func large(minSize: Int) async throws -> [UserFile] {
    try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
  }
}

let repository = UserFileRepository(database: db)
let large = try await repository.large(minSize: 1024)
let total = try await repository.count()
let first = try await repository.find(UserFile.ID())
```

The macro adds `database`, `init(database:)` and the `Repository` conformance. The methods follow from the entity: `find`, `update` and `delete` for a table with a primary key, no `insert` for a view.

### Migrations

```swift
let createAttributes = Migration("001-create-attributes") { m in
  try await m.createTable("attributes") { t in
    t.column("id", .integer)
    t.column("user_file_id", .blob)
    t.column("key", .text)
    t.column("value", .text)
    t.primaryKey("id")
    t.foreignKey(["user_file_id"], references: "user_file", columns: ["id"])
  }
}
let lowercaseKeys = Migration("002-lowercase-attribute-keys") { m in
  try await m.execute(#"UPDATE "attributes" SET "key" = lower("key")"#)
}

var config = DatabaseConfiguration()
config.migrator = Migrator(
  migrations: [createAttributes, lowercaseKeys],
  schema: Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self],
    views: [CustomerEvent.self]
  )
)
```

`Schema` lists the models as they are now. A fresh install creates that schema directly and records every migration as applied; an existing database gets the migrations its log lacks, each in its own transaction. Migrations are append-only: never edit, rename or reorder one that has shipped. A migration body works with SQL names through its `MigrationContext` and cannot use the `@Table` types, which describe a later schema than the one it runs against.

## Safety Defaults

- Every generated statement binds its values and quotes its identifiers.
- `open` sets WAL, `synchronous = NORMAL`, `foreign_keys = ON`, a 5 second busy timeout and a 256-statement cache, turns `legacy_alter_table` off, and turns double-quoted string literals off, so a misspelt `"column"` is an error instead of a text constant.
- Tables are `STRICT`. Foreign keys default to `ON DELETE RESTRICT ON UPDATE CASCADE`.
- `column == nil` is `IS NULL`, never a constant `false`.
- Identifiers of different entities do not compare.
- Nothing is replaced or ignored silently: `OR REPLACE` and `OR IGNORE` are never generated, and `insertIfAbsent` skips on a uniqueness conflict only.
- A bulk `update` or `delete` without a `where` throws unless `allRows: true` is passed.
- Constraint failures of row writes arrive as `LoomORMError` cases (`.uniqueViolation`, `.foreignKeyViolation`, …); a by-key update of a missing row throws `.notFound`.
- No table, column or index is dropped, renamed or rebuilt automatically. A database Loom did not create is refused before anything is written to it.
- In DEBUG builds the live schema is validated against the models at `open`.
- Error texts and log lines that Loom composes hold no column values.
- Change tracking is installed with the first observation or live object; a database that observes nothing pays for no hooks.

## Documentation

The DocC catalog in `Sources/Loom/Documentation.docc` has an article per topic and step-by-step tutorials:

- *Models and Macros*: `@Table`, `@View`, `@Column`, `@Transient`, `#Index`, `#Unique`, naming, column types and representations
- *Identifiers*: `EntityID`, rowid keys, composite keys, keys on views, foreign-key inference
- *Querying Data*: clauses, joins, projections, `NULL`, the type checker's budget, raw SQL
- *Writing Data*: drafts, patches, insert, update, upsert, delete, optimistic locking
- *Relationships*: inference, `@Relation`, eager loading
- *Repositories*: `@Repository` and the capability extensions
- *Observing Changes*: `ValueObservation`, regions, `@Fetch`, external writers
- *Live Objects*: `Live<Entity>`, identity, refresh
- *Schema and Migrations*: `Schema`, `Migrator`, the migration DSL, validation
- *Database and Configuration*: opening, `DatabaseConfiguration`, `read {}` and `write {}`, isolation
- *Error Handling*: `LoomORMError` and the mapping of SQLite constraint failures
- *Testing Migrations*: the `LoomTesting` library

`llms.txt` at the repository root is a single-file reference for language models. The specification the implementation follows is in `Specs/`.

## Testing

Loom uses Swift Testing:

```bash
swift test
```

`LoomTesting` helps an application test its own migrations: `MigrationTesting.assertMigratedSchemaMatchesFresh` replays every migration from the schema of the first release and compares the result with a fresh install, and `MigrationTesting.assertNoPendingModelChanges` fails when the models changed without a migration.

<!-- doc-check: skip -->
```swift
import Loom
import LoomTesting
import Testing

@Test func migratedSchemaMatchesFresh() async throws {
  try await MigrationTesting.assertMigratedSchemaMatchesFresh(
    AppDatabase.migrator,
    initialSchema: AppDatabase.release1DDL
  )
}
```

The repository's own checks: `.bin/compile-fail` builds the fixtures that must not compile, `.bin/type-check-budget` measures predicates against the type checker's budget, and `.bin/doc-check` type-checks every Swift snippet in the documentation.

## Acknowledgements

Portions of this project, including documentation and tests, were developed with the assistance of [Claude Code](https://claude.com/claude-code).

## License

This project is licensed under the MIT License. See [LICENSE.txt](LICENSE.txt).
