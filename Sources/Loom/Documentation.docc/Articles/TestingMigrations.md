# Testing Migrations

Use the `LoomTesting` module to prove that replaying migrations gives the schema a fresh install creates, that no model changed without a migration, and that a data migration does to real rows what it should.

## Overview

A Loom database reaches the current schema by one of two paths. A fresh install creates it from the models; an existing database replays the migrations it has not seen (<doc:SchemaAndMigrations>). The two paths must end in the same schema, and nothing in the compiler checks that they do. A migration that forgets an index, or a model that gained a column without a migration, works on the developer's fresh database and fails in the field.

`LoomTesting` is a separate library product for test targets that closes this gap with three kinds of test:

| Question | Helper |
|---|---|
| Does replaying every migration give the schema a fresh install gives? | `MigrationTesting.assertMigratedSchemaMatchesFresh` |
| Did a model change without a migration? | `MigrationTesting.assertNoPendingModelChanges` |
| What does migration N do to the rows of release N-1? | `MigrationTesting.database(migrator:initialSchema:applying:)` and `MigrationTesting.applyNext` |

It also provides `normalizedSQL(_:)`, for comparing SQL text.

## Adding LoomTesting to a test target

`LoomTesting` is a product of the Loom package. Add it to the test target, never to the app:

<!-- doc-check: skip -->
```swift
.testTarget(
  name: "AppTests",
  dependencies: [
    "App",
    .product(name: "Loom", package: "Loom"),
    .product(name: "LoomTesting", package: "Loom"),
  ]
)
```

The module is built on Swift Testing: its assertions record a failure with `Issue.record` at the caller's source location. Call them from `@Test` functions.

Every function of `MigrationTesting` is isolated to ``DatabaseActor``, like the ``Migrator`` methods it calls. A test that is not isolated awaits them as it awaits any call on a ``Database``. `normalizedSQL(_:)` is a pure function and is not isolated.

## A complete test file

Three tests cover a project's migrations, and they stay unchanged as the schema evolves. The listing uses the history of the running example: release 1 shipped `User`, `File` and `UserFile` with no migration, release 2 added `Attributes` and the view, release 3 lower-cased the attribute keys.

```swift
import LoomTesting
import Testing

// In the app target: the migrator the app ships, where the tests can reach it.
enum AppSchema {
  static let migrator = Migrator(
    migrations: [
      Migration("001-create-attributes") { m in
        try await m.createTable("attributes") { t in
          t.column("id", .integer)
          t.column("user_file_id", .blob)
          t.column("key", .text)
          t.column("value", .text)
          t.primaryKey("id")
          t.foreignKey(["user_file_id"], references: "user_file", columns: ["id"])
        }
      },
      Migration("002-lowercase-attribute-keys") { m in
        try await m.execute(#"UPDATE "attributes" SET "key" = lower("key")"#)
      },
    ],
    schema: Schema(
      tables: [User.self, File.self, UserFile.self, Attributes.self],
      views: [CustomerEvent.self]))
}

// In the test target: the DDL of the first shipped version. It never changes.
enum SchemaHistory {
  static let release1 = #"""
    CREATE TABLE "user" (
      "id" INTEGER PRIMARY KEY,
      "name" TEXT NOT NULL
    ) STRICT
    ;
    CREATE TABLE "file" (
      "id" BLOB NOT NULL,
      "path" TEXT NOT NULL,
      PRIMARY KEY ("id")
    ) STRICT
    ;
    CREATE TABLE "user_file" (
      "id" BLOB NOT NULL,
      "user_id" INTEGER NOT NULL,
      "file_id" BLOB NOT NULL,
      "size" INTEGER NOT NULL,
      "count" INTEGER NOT NULL,
      PRIMARY KEY ("id"),
      FOREIGN KEY ("user_id") REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
      FOREIGN KEY ("file_id") REFERENCES "file" ("id") ON DELETE RESTRICT ON UPDATE CASCADE
    ) STRICT
    ;
    CREATE INDEX "idx_user_file_user_id" ON "user_file" ("user_id")
    ;
    CREATE INDEX "idx_user_file_file_id" ON "user_file" ("file_id")
    ;
    """#
}

@Suite struct MigrationTests {
  /// A model changed without a migration?
  @Test func modelsMatchTheSchemaSnapshot() async throws {
    let snapshot = URL(filePath: #filePath)
      .deletingLastPathComponent()
      .appending(path: "schema.sql")
    try await MigrationTesting.assertNoPendingModelChanges(AppSchema.migrator, snapshot: snapshot)
  }

  /// Replaying every migration gives the schema a fresh install gives?
  @Test func migrationsProduceTheCurrentSchema() async throws {
    try await MigrationTesting.assertMigratedSchemaMatchesFresh(
      AppSchema.migrator,
      initialSchema: SchemaHistory.release1)
  }

  /// What does "002" do to the rows of release 2?
  @Test func lowercasesAttributeKeys() async throws {
    // A release 2 database: "001" applied, "002" pending.
    let db = try await MigrationTesting.database(
      migrator: AppSchema.migrator,
      initialSchema: SchemaHistory.release1,
      applying: 1)

    try await db.execScript(#"""
      INSERT INTO "user" ("id", "name") VALUES (1, 'Ada');
      INSERT INTO "file" ("id", "path") VALUES (x'0A', '/a');
      INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (x'01', 1, x'0A', 42, 2);
      INSERT INTO "attributes" ("id", "user_file_id", "key", "value") VALUES (1, x'01', 'Colour', 'Red'), (2, x'01', 'SIZE', 'L');
      """#)

    try await MigrationTesting.applyNext(of: AppSchema.migrator, to: db)

    let keys = try await db.fetch(#"SELECT "key" FROM "attributes" ORDER BY "id""#, as: String.self)
    #expect(keys == ["colour", "size"])
    #expect(try await db.getUserVersion() == 2)
    await db.close()
  }
}
```

The first test tells you that a migration is owed, the second that the migrations build the right schema, and the third, one per data migration, that the data survives. The sections below take them in turn.

## The initial schema

There is no "001-initial" migration, because fresh installs create the schema from the models. A replay therefore needs a starting point: the DDL of the **first shipped version**, kept in the test target as a string or a resource. It is the output of ``Schema/renderDDL()`` at the time of that release, and it never changes afterwards. `SchemaHistory.release1` above is that text for the running example.

`renderDDL()` puts each `;` on a line of its own, so that a view definition ending in a `--` comment cannot swallow the terminator. The helpers execute the text as a script, so any script that creates the same objects serves.

A project that has not shipped yet has no history: its `initialSchema` is the current `renderDDL()` output, saved when the first release is cut.

## Replay equals fresh install

`MigrationTesting.assertMigratedSchemaMatchesFresh(_:initialSchema:laterSchemas:sourceLocation:)` builds two in-memory databases:

- **Replayed:** `initialSchema` executed as a script, a migration log with its baseline row, then every migration applied by the migrator's own step, then the view step.
- **Fresh:** a fresh install of `migrator.schema` through the migrator, ``Migrator/seed`` included.

It compares the two strictly. Each difference is a ``SchemaDifference``, with the fresh database as "expected". When there is any, the test fails with the list:

```
The schema replayed from initialSchema differs from a fresh install (3 difference(s), the fresh install is "expected"):
  missingIndex(table: "tag", columns: ["created_at"], unique: false)
  missingIndex(table: "tag", columns: ["owner_id", "label"], unique: true)
  extraIndex(table: "tag", name: "sqlite_autoindex_tag_1")
```

That output is from a migration that created the table of a model `Tag` without its `#Index`, and with `t.unique("owner_id", "label")` where the model declares `#Unique`: a table-level `UNIQUE` constraint in place of the unique index a fresh install creates.

### What the strict comparison covers

The validation that runs when a database is opened is lenient, because databases in the field must open whatever name an index has. This comparison is not. Nothing is a warning and nothing is interchangeable:

- **Tables:** the same names, and for each table its options (`STRICT`, `WITHOUT ROWID`), columns, types, nullability, defaults, primary key, `AUTOINCREMENT`, foreign keys and `CHECK` constraints. Column order is not compared, since a column added by `ALTER TABLE` is always last. SQLite's own tables (`sqlite_sequence`, `sqlite_stat1`) are left out.
- **Indexes:** the same names per table, and for each the same columns and uniqueness; for a partial index or one over an expression, the same normalised text. Uniqueness that comes from a `UNIQUE` constraint is compared separately from unique indexes, by its column list.
- **Virtual tables:** the same names and the same normalised `CREATE VIRTUAL TABLE` text (`virtualTable`). Their shadow tables are compared by name.
- **Triggers:** the same names per table and the same normalised text (`trigger`).
- **Views:** the same names and the same stored text.

Extra tables, columns, indexes, views, triggers and virtual tables on either side are failures. Names are matched as SQLite matches them, without regard to the case of the letters A to Z. Rows are not compared.

Because `seed` runs on the fresh side only, a schema object that `seed` creates must also come out of a migration, and the reverse. An FTS5 table or a trigger created in only one of the two places fails here, as `missingTable`, `extraTable` or `trigger`. That is the check behind the rule "what `seed` provides, one migration provides too".

The `detail` of a `foreignKey`, `indexDefinition` or `trigger` difference is text for a person, and its wording is not fixed.

### Starting from later releases

Databases in the field were not all created by release 1. One created by release 2 got its schema from release 2's fresh-install path and has the migrations of that release recorded as applied. `laterSchemas` adds such starting points: the DDL of a later release, keyed by the number of migrations that release declared.

<!-- doc-check: skip -->
```swift
try await MigrationTesting.assertMigratedSchemaMatchesFresh(
  AppSchema.migrator,
  initialSchema: SchemaHistory.release1,
  laterSchemas: [1: SchemaHistory.release2])     // release 2 declared one migration
```

Each entry is replayed from as well: its script is executed, its first `k` migrations are recorded as applied, and the rest are run. A project that keeps the snapshot file of the next section once per release has its `laterSchemas` for free.

## No model change without a migration

`MigrationTesting.assertNoPendingModelChanges(_:snapshot:sourceLocation:)` compares the DDL the models render now with a snapshot file checked into the repository. In the listing the file is `schema.sql` next to the test source.

- When the file's text equals `migrator.schema.renderDDL()`, the test passes.
- When they differ, the test fails and prints a line diff, `-` for snapshot lines and `+` for the models' lines.
- When the file does not exist, the test fails and prints the current DDL.
- With the environment variable `LOOM_UPDATE_SNAPSHOTS=1`, the function writes the current DDL to the file and passes.

```
LOOM_UPDATE_SNAPSHOTS=1 swift test --filter modelsMatchTheSchemaSnapshot
```

The rendered text is deterministic: tables in a stable dependency order, indexes in declaration order, views last. A diff therefore shows a real change. A changed view definition shows up too, although it needs no migration; update the snapshot.

The workflow for a schema change:

1. Change the model.
2. Run the tests. `assertNoPendingModelChanges` fails and prints the DDL diff.
3. Write the migration from the diff, with the DSL or raw SQL.
4. Update the snapshot with `LOOM_UPDATE_SNAPSHOTS=1`.
5. Run `assertMigratedSchemaMatchesFresh`. It passes when the migration produces exactly what the diff showed.

## Testing a data migration

A schema comparison says nothing about rows. To test what a migration does to data, build a database in the state a device is in before that migration, insert rows in the old shape, apply the migration, and look. `lowercasesAttributeKeys` in the listing does that for "002".

`MigrationTesting.database(migrator:initialSchema:applying:)` returns a fresh in-memory database after migrations `0..<count`: the initial schema, the log with its baseline row, and each of those migrations applied by the migrator's own step. `MigrationTesting.applyNext(_:of:to:)` applies the next `count` migrations the log does not hold, one by default.

What these two functions do and do not do:

- They run **the step `migrate` runs**: the connection settings of a run, the exclusive transaction, views set aside and put back, the foreign-key check, the log row, `user_version`. A failing step throws what `migrate` throws for it, ``LoomORMError/migrationFailed(name:underlying:)``, and is rolled back, so a test can assert with `#expect(throws:)` that a migration refuses rows it must refuse.
- They run **no fresh-install path, no view step, no `seed` and no DEBUG validation**. The models describe the final schema, not the schema between two migrations. A consequence: the views of `Schema` do not exist in such a database, also when every migration has been applied.
- The connection is one ``Database/openInMemory(configuration:)`` returns with a default configuration and no migrator, so it has the settings `open` applies: foreign keys on, `legacy_alter_table` off, double-quoted string literals off.
- `count` must not exceed the number of migrations (a precondition). `applyNext` with nothing pending does nothing. The log must be a prefix of the migrator's list; otherwise `applyNext` throws ``LoomORMError/unknownMigrations(_:)`` or ``LoomORMError/migrationHistoryMismatch(expected:found:)``.

Insert the rows with raw SQL, as the listing does. The models describe the current schema, and the table at this point in history may not match them, which is the same reason a migration body cannot use them.

**Put rows in the tables a migration touches.** Several SQLite checks apply only to populated tables: adding a `NOT NULL` column without a default succeeds on an empty table and fails on one with rows. `AlterTable.addColumn` refuses the shapes Loom knows about up front, on any table; a raw `ALTER TABLE` in a migration is tested on a table that has rows.

## In-memory databases in tests

``Database/openInMemory(configuration:)`` is the database for ordinary ORM tests. Each call returns an independent, private database with the same connection settings as a file database, apart from the journal mode. With a migrator in the configuration, the schema is created by the fresh-install path, seed included:

```swift
import Testing

@Test func insertsAUser() async throws {
  var configuration = DatabaseConfiguration()
  configuration.migrator = Migrator(migrations: [], schema: Schema(tables: [User.self]))
  let db = try await Database.openInMemory(configuration: configuration)

  let ada = try await db.insert(User.Draft(name: "Ada"))
  #expect(try await db.find(User.self, id: ada.id)?.name == "Ada")
  await db.close()
}
```

An in-memory database cannot be shared between connections. A test that needs two connections, or a lock held by another connection, uses a file in a temporary directory with ``Database/open(url:configuration:)`` and removes the directory afterwards; a WAL-mode database is three files: the database, its `-wal` and its `-shm`.

In DEBUG builds, which is how tests are normally built, every open with a migrator also validates the schema against the models (<doc:SchemaAndMigrations>).

## Comparing SQL with normalizedSQL

LoomCore's builder joins SQL fragments with single spaces, so a rendered statement reads `WHERE ( "user_file"."size" > ? )`. `normalizedSQL(_:)` brings such text to one canonical form, so that tests can compare it with a string written by hand:

```swift
import LoomTesting
import Testing

@Test func rendersTheLargeFilesQuery() {
  let query = UserFile.all().where { $0.size > 1024 }.order(\.size, .desc).limit(10)

  #expect(
    normalizedSQL(query.statement().sql) == """
      SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" \
      FROM "user_file" WHERE ("user_file"."size" > ?) ORDER BY "user_file"."size" DESC LIMIT ?
      """)
}
```

The function does exactly this:

- It collapses every run of whitespace (space, tab, line feed, carriage return, form feed) to one space.
- It removes that space after `(`, before `)` and before `,`.
- It trims leading and trailing whitespace.
- It copies the text inside string literals (`'…'`) and quoted identifiers (in double quotes, backticks or square brackets) unchanged, a doubled quote included.

```swift
import LoomTesting

let text = normalizedSQL("SELECT  \"a\" ,\n  count( * )  FROM \"t\"\n WHERE ( \"a\" > ? )   AND \"b\" = 'x  ( y )'  ")
// SELECT "a", count(*) FROM "t" WHERE ("a" > ?) AND "b" = 'x  ( y )'
```

And nothing else. It does not change letter case, does not insert a space where none was (`a,b` stays `a,b`), does not remove a space before `(` (`count (*)` stays), and does not know comments: the line feed that ends a `--` comment becomes a space like any other, and a quote character inside a comment starts a quoted run. Use it on rendered statements, not on scripts with comments.

Only the SQL text is compared. Bound values are in `statement().binders`, not in the text; a limit of 10 above renders as `LIMIT ?`.

## Recording executed SQL

To assert what actually ran, LoomCore records the statements stepped on a database inside a scope. The API is test support, published as SPI:

```swift
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@Test func batchInsertIsOneTransaction() async throws {
  var configuration = DatabaseConfiguration()
  configuration.migrator = Migrator(migrations: [], schema: Schema(tables: [User.self]))
  let db = try await Database.openInMemory(configuration: configuration)

  let (_, statements) = try await db.recordingExecutedSQL {
    try await db.write { db in
      _ = try await db.insert(User.Draft(name: "Ada"))
      _ = try await db.insert(User.Draft(name: "Grace"))
    }
  }

  #expect(statements.map(normalizedSQL) == [
    "BEGIN IMMEDIATE TRANSACTION",
    #"INSERT INTO "user" ("id", "name") VALUES (?, ?) RETURNING "user"."id", "user"."name""#,
    #"INSERT INTO "user" ("id", "name") VALUES (?, ?) RETURNING "user"."id", "user"."name""#,
    "COMMIT TRANSACTION",
  ])
  await db.close()
}
```

`recordingExecutedSQL(allTasks:_:)` returns the value of its body and the SQL text of every statement stepped inside it, in execution order:

- The list holds the statements passed to `exec`, `query` and `execScript`, which includes everything the ORM runs, and the transaction statements LoomCore issues itself, under these texts: `BEGIN DEFERRED TRANSACTION`, `BEGIN IMMEDIATE TRANSACTION`, `BEGIN EXCLUSIVE TRANSACTION`, `COMMIT TRANSACTION`, `ROLLBACK TRANSACTION`, `SAVEPOINT <name>`, `RELEASE SAVEPOINT <name>` and `ROLLBACK TO SAVEPOINT <name>`. Match a savepoint statement by its prefix; the name is LoomCore's.
- A statement is recorded when it is stepped. One whose step fails is in the list; one that fails to prepare is not.
- Only text is recorded, never a bound value.
- By default the scope sees the calling task and the tasks that inherit its task-locals. Loom's own background work (observation refetches, live-object refreshes) runs in detached tasks and is seen only with `allTasks: true`, of which one scope can be open per database at a time.

Around `MigrationTesting.applyNext`, a recording shows the step itself: one `BEGIN EXCLUSIVE TRANSACTION`, the statements of the body, the read of `pragma_foreign_key_check`, the log insert, `PRAGMA user_version = N` and `COMMIT TRANSACTION`.

The cache counters of ``Database/statementStatistics`` (prepares, cache hits, evictions) complement the recording when a test is about statement caching (<doc:DatabaseAndConfiguration>).
