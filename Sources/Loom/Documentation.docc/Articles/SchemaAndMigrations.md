# Schema and Migrations

Declare the current schema with `Schema`, let `Migrator` create it on fresh installs, and bring existing databases to it with named, append-only migrations.

## Overview

A ``Schema`` lists the table records and view records an application declares as current. A ``Migrator`` holds that schema together with the list of ``Migration`` values that lead to it. ``Database/open(url:configuration:)`` runs the migrator before it returns the database:

```swift
let url = URL.documentsDirectory.appending(path: "app.sqlite")

var configuration = DatabaseConfiguration()
configuration.migrator = Migrator(
  migrations: [],
  schema: Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self],
    views: [CustomerEvent.self]))
let db = try await Database.open(url: url, configuration: configuration)
```

What the migrator does depends on the file it finds:

- An **empty file** gets the current schema directly, from the models. No migration body runs.
- A **database Loom created** gets the migrations it has not seen yet, each in its own exclusive transaction, and then the current view definitions.
- A **database Loom did not create** is refused with ``LoomORMError/unmanagedDatabase`` before anything is written to it.

The rules behind the design are few. Shipped migrations are never edited. Renames are never guessed. No table, column, index or row is dropped, renamed or rebuilt unless a migration says so, or a developer asked for it in a DEBUG build. Views hold no data, so the migrator manages them itself: it sets them aside while a migration runs and brings them to their current definitions afterwards.

How to test migrations is the subject of <doc:TestingMigrations>. The connection settings `open` applies are in <doc:DatabaseAndConfiguration>, and the declarations that produce the schema are in <doc:ModelsAndMacros>.

## Declaring the schema

Every `@Table` type carries a generated `static let schema: TableSchema`, and every `@View` type its `static let definition: ViewDefinition`. ``Schema/init(tables:views:)`` collects them:

```swift
let schema = Schema(
  tables: [User.self, File.self, UserFile.self, Attributes.self],
  views: [CustomerEvent.self])

let ddl = try schema.renderDDL()
```

``Schema/renderDDL()`` returns every `CREATE` statement as one script, each statement followed by a line feed, `;` and a line feed. The same `Schema` renders the same text in every process, so the text can be kept in a file and compared (see <doc:TestingMigrations>). It throws ``LoomORMError/unsupported(_:)`` when a foreign key targets a table record that has no primary key, or when a view definition cannot be rendered.

### The generated DDL

For the running example the statements are, in the order a fresh install executes them:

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

The relationship properties of `UserFile` (`file`, `attributes`) and its computed property `total` are not columns and do not appear.

### Tables, columns and keys

- **`STRICT` by default.** Every table is created `STRICT` unless the model says `@Table(strict: false)`. Storage types are the five SQLite accepts in a `STRICT` table.
- **Column order** is declaration order. A column renders as `"name" TYPE [NOT NULL] [UNIQUE] [DEFAULT …]`; an optional property is a nullable column.
- **A single integer key** renders inline as `"id" INTEGER PRIMARY KEY`, which makes it an alias of the rowid, with `AUTOINCREMENT` only when the model asks for it. It carries no `NOT NULL`: SQLite never stores `NULL` there.
- **Every other key** (a `UUID`, a `String`, a composite key) renders as a table-level `PRIMARY KEY (…)`, and its columns are `NOT NULL` whatever their optionality. SQLite would otherwise allow `NULL` keys in a rowid table.
- **`WITHOUT ROWID`** is opt-in with `@Table(withoutRowID: true)`. Table options render in the fixed order `WITHOUT ROWID`, `STRICT`.

| Swift type of the property | Column type |
|---|---|
| `Int` and the other integer types, `Bool` | `INTEGER` |
| `Double`, `Float`, `Date` | `REAL` |
| `String`, a `Codable` value stored as JSON | `TEXT` |
| `UUID`, `Data` | `BLOB` |
| A `RawRepresentable` type | that of its raw value |
| A custom `Bindable` whose declared storage type is none of the above | `ANY` |

LoomCore spells the storage type of `Bool` as `BOOLEAN` and that of `Date` as `DOUBLE`; neither is valid in a `STRICT` table, so the schema maps them (``SQLStorageType/strict(_:)``). In a table declared `strict: false`, an `ANY` column renders without a type name, because outside `STRICT` tables `ANY` is an ordinary type name with NUMERIC affinity, under which the text `'00123'` would be stored as the integer `123`.

A model that uses these options:

```swift
@Table("setting", withoutRowID: true)
struct Setting {
  @Column(primaryKey: true) var key: String
  var value: String?
  @Column(default: .value(true)) var enabled: Bool
  var ratio: Double
}
```

```sql
CREATE TABLE "setting" (
  "key" TEXT NOT NULL,
  "value" TEXT,
  "enabled" INTEGER NOT NULL DEFAULT TRUE,
  "ratio" REAL NOT NULL,
  PRIMARY KEY ("key")
) WITHOUT ROWID, STRICT;
```

### Foreign keys and their indexes

A column typed with another record's `ID` is a foreign key to that record (see <doc:Identifiers>). It renders as a table constraint after the primary key, with `ON DELETE RESTRICT ON UPDATE CASCADE` unless `@Column(onDelete:onUpdate:)` says otherwise.

SQLite does not index the child side of a foreign key, and without an index every delete of a parent row scans the child table. Loom therefore creates `idx_<table>_<columns>` for the columns of each foreign key, unless

- the model says `@Column(index: false)`, or
- the columns are already a leading prefix of the primary key, of a unique column or constraint, or of a declared index. SQLite uses the leading columns of a wider index for the same scan.

### Indexes, uniqueness and checks

Further indexes are declared with ``Index(_:name:)`` and ``Unique(_:name:)`` in the body of the model, single-column ones also with `@Column(index: true)` and `@Column(unique: true)`, and `CHECK` constraints with `@Table(checks:)`:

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

There is no `idx_tag_owner_id`: the unique index starts with `owner_id`.

`#Unique` renders a unique *index*, not a table-level `UNIQUE (…)` constraint, because a migration can add and drop an index without rebuilding the table. `@Column(unique: true)` renders `UNIQUE` inline on the column. An index is named `idx_<table>_<columns>`, a unique one `uq_<table>_<columns>`, unless `name:` is given. Declared indexes are created in source order, the derived foreign-key indexes after them.

### Statement order

Tables are sorted by their foreign-key targets, and the sort is stable: the next table is always the first one in the order of `Schema.tables` that is not placed yet and whose targets are all placed. A self-reference imposes no order, and of tables that reference each other in a cycle the one listed first comes first. Each table is followed by its indexes. Views come last, in the order of `Schema.views`, so a view that reads another view is listed after it.

Any order would create the tables, since SQLite resolves `REFERENCES` by name when a statement runs. The order is fixed so that the rendered text is deterministic.

## What the migrator does

``Migrator/migrate(_:)`` is called by `open`. It first classifies the database from three reads in one read transaction, without writing:

| State | Condition | What happens |
|---|---|---|
| Fresh | no log rows and no other object | the schema is created from the models |
| Loom-managed | the log has at least one row | pending migrations are applied |
| Unmanaged | no log rows, but other objects exist | ``LoomORMError/unmanagedDatabase`` |

"Other objects" are tables, indexes, views and triggers whose names start with neither `sqlite_` nor `_loom_`.

### The migration log

The log is the table `_loom_migrations`:

```sql
CREATE TABLE IF NOT EXISTS "_loom_migrations" (
  "name" TEXT PRIMARY KEY NOT NULL,
  "position" INTEGER NOT NULL,
  "applied_at" REAL NOT NULL
) STRICT;
```

It holds one row per applied migration, with its index in ``Migrator/migrations`` as `position`, and a baseline row named `_loom_baseline` (``Migrator/baselineName``) at position `-1`. The baseline row is what lets the first release of an app ship with `migrations: []`: a database created then is recognised as Loom's when a later release adds the first migration.

`PRAGMA user_version` is written in the same transaction as each log row and equals the number of applied migrations at every commit. The migrator never reads it. The log decides, and the value is a mirror for tools that look at the file; application code must not set it.

### A fresh install

A fresh database is created in one exclusive transaction: the log table, every table with its indexes, the views, then ``Migrator/seed`` if there is one, then the baseline row and one log row per declared migration, then `user_version`. For the running example with two declared migrations and a seed that inserts one user:

```sql
BEGIN EXCLUSIVE TRANSACTION;
CREATE TABLE IF NOT EXISTS "_loom_migrations" (…) STRICT;
CREATE TABLE "user" (…) STRICT;
CREATE TABLE "file" (…) STRICT;
CREATE TABLE "user_file" (…) STRICT;
CREATE INDEX "idx_user_file_user_id" ON "user_file" ("user_id");
CREATE INDEX "idx_user_file_file_id" ON "user_file" ("file_id");
CREATE TABLE "attributes" (…) STRICT;
CREATE INDEX "idx_attributes_user_file_id" ON "attributes" ("user_file_id");
CREATE VIEW "v_custom_data" AS SELECT "key" AS "other_name" FROM "attributes";
INSERT INTO "user" ("id", "name") VALUES (?, ?) RETURNING "user"."id", "user"."name";   -- the seed
SELECT "table", rowid, parent, fkid FROM pragma_foreign_key_check;                       -- only with a seed
INSERT INTO "_loom_migrations" ("name", "position", "applied_at") VALUES ('_loom_baseline', -1, ?);
INSERT INTO "_loom_migrations" ("name", "position", "applied_at") VALUES (?, ?, ?);      -- one per migration
INSERT INTO "_loom_migrations" ("name", "position", "applied_at") VALUES (?, ?, ?);
PRAGMA user_version = 2;
COMMIT TRANSACTION;
```

Migrations are recorded as applied without being replayed. A fresh install therefore costs the same however long the history is, and it never depends on a migration written years ago still producing today's schema. The other side of that rule: whatever a migration body inserts or creates is absent on every installation made after it shipped (see <doc:SchemaAndMigrations#Seeding-and-what-Schema-cannot-describe>).

### An existing database

The log, without its baseline row, is compared with the names of ``Migrator/migrations`` position by position.

- The log is a prefix of the list: the rest of the list is pending.
- The list is a proper prefix of the log: a newer build wrote the database, and `migrate` throws ``LoomORMError/unknownMigrations(_:)`` with the extra names.
- The two differ at some position: `migrate` throws ``LoomORMError/migrationHistoryMismatch(expected:found:)`` with the list's name and the log's name at the first such position.

Migration names are compared exactly, letter case included.

Each pending migration then runs in its own exclusive transaction. Foreign-key enforcement is turned off once before the first, because a table rebuild must not cascade deletes to child rows. The statements of one step, here `001-create-attributes` of the worked example below:

```sql
PRAGMA foreign_keys = 0;                -- once, before the first pending migration
BEGIN EXCLUSIVE TRANSACTION;
SELECT "name", "position" FROM "_loom_migrations" ORDER BY "position";   -- the log, read again under the lock
SELECT "type", "name", "tbl_name", "sql" FROM "sqlite_schema" WHERE …;    -- views and their triggers
DROP VIEW "…";                          -- one per view in the file: set aside
CREATE TABLE "attributes" (…) STRICT;   -- the body
CREATE INDEX "idx_attributes_user_file_id" ON "attributes" ("user_file_id");
CREATE VIEW "…" AS …;                   -- each view that was set aside, with its original text
SELECT "table", rowid, parent, fkid FROM pragma_foreign_key_check;       -- must return no rows
INSERT INTO "_loom_migrations" ("name", "position", "applied_at") VALUES (?, ?, ?);
PRAGMA user_version = 1;
COMMIT TRANSACTION;
```

A step either commits with its log row or leaves nothing behind. When a step fails, `migrate` throws ``LoomORMError/migrationFailed(name:underlying:)`` with the migration's name and the original error; the steps the run committed before it stay committed, and later ones are not attempted. The next `open` continues with the migration that failed.

With ``Migrator/foreignKeyCheck`` left `true`, a step does not commit while `PRAGMA foreign_key_check` returns a row. The underlying error is then ``LoomORMError/foreignKeyViolation(message:)`` with a message such as

```
foreign key check failed: 1 row; (attributes, 7, user_file)
```

which lists up to ten triples of child table, rowid and parent table (`-` in place of the rowid for a `WITHOUT ROWID` table), followed by `, …` when there are more.

### Views

Views are the only schema objects that come from the models and not from migrations. A database file holds the view texts of whichever release opened it last, and SQLite compiles every view during `ALTER TABLE`: dropping a column that a view reads fails, and so does a rename after an earlier statement left a view without its table. The migrator therefore removes **all** views for the time a migration body runs, and their `INSTEAD OF` triggers with them, and puts them back when the body has finished, unless the body dropped the view with `dropView` or created an object of that name. A device and a replay in a test then run a body against the same schema.

After the last migration comes the view step. For each view of `Schema` the migrator renders `CREATE VIEW "name" AS <definition>` and compares it with the stored text:

- Equal: nothing happens. No transaction is opened, nothing is written.
- Different or missing: `DROP VIEW IF EXISTS`, `CREATE VIEW`, then the `INSTEAD OF` triggers the dropped view had, with their original text. All replacements of one run share one exclusive transaction. A failure is thrown as ``LoomORMError/migrationFailed(name:underlying:)`` with the name ``Migrator/viewsName``.

A consequence: **changing a view definition needs no migration.** Change the `definition`, and the next `open` replaces the view. A ``ViewDefinition/sql(_:)`` definition is one `SELECT` statement; trailing whitespace and a terminating `;` are ignored, and a second statement after the `;` is refused with ``LoomORMError/unsupported(_:)``. A ``ViewDefinition/query(_:)`` definition must render without bound parameters.

Views in the file that `Schema` does not list are left alone and reported as warnings by validation. A view that was removed from `Schema` is such a view; a migration drops it with `dropView`.

`CREATE VIEW` does not compile the view's body, so a definition that names a missing column is stored and fails when it is read. DEBUG validation reads every view of `Schema` and reports that case.

> Important: The view texts in a file are those of the build that opened it last. Two builds with the same migration list and different definitions of one view, an app and its extension from two releases for example, each replace the view when they open the file. A release that changes a view definition and can meet an older build on the same file adds a migration; an empty body is enough. The older build then fails to open with ``LoomORMError/unknownMigrations(_:)`` instead of replacing the view.

### An up-to-date database

Opening a database that needs nothing reads the log, reads the views, and, in DEBUG builds, validates. It opens no write transaction and writes nothing, so it succeeds while another connection holds the write lock of a WAL file.

### Connection settings during a run

`migrate` needs three settings and restores the values it found when the run ends, whether it succeeded, a step failed or the task was cancelled:

- **`foreign_keys` off** from before the first pending migration. Dropping a table during a rebuild would otherwise run `ON DELETE` actions on child rows. A fresh install does not change the setting.
- **`legacy_alter_table` off**, so that `ALTER TABLE … RENAME TO` rewrites the `REFERENCES` clauses of child tables and the triggers that mention the table, as the SQLite documentation describes. Apple's SQLite build has this setting on by default.
- **Double-quoted string literals off**, so that a quoted name that matches no column is an error and not a text constant.

A connection that `open` returned already has the last two off (<doc:DatabaseAndConfiguration>). After a run that committed a step, the migrator clears the statement cache.

## Writing migrations

A ``Migration`` is a name and a body. The body receives a ``MigrationContext``, a name-based DSL:

```swift
let migration = Migration("001-create-attributes") { m in
  try await m.createTable("attributes") { t in
    t.column("id", .integer)
    t.column("user_file_id", .blob)
    t.column("key", .text)
    t.column("value", .text)
    t.primaryKey("id")
    t.foreignKey(["user_file_id"], references: "user_file", columns: ["id"])
  }
}
```

Names must be non-empty, unique within a migrator, and must not start with `_loom_`; a violation is a precondition failure. Any naming scheme works, since order comes from the array and not from the names. A numeric prefix keeps the list readable.

### Why a body cannot use the models

`MigrationContext` holds no `Database` and offers no way to reach one. A body therefore cannot call `db.insert`, `db.from(UserFile.self)` or any other API that takes a `@Table` type, and that is deliberate. A model describes the schema as it is *now*. A migration runs against the schema as it was when the migration shipped, and it has to keep doing so for every database that upgrades through it later. A body that used `UserFile` would change its meaning with every later edit of `UserFile`: the generated SQL would name columns the table does not have yet, or no longer has. Names written out in the body cannot drift.

### Creating tables

``MigrationContext/createTable(_:strict:withoutRowID:_:)`` takes a ``TableBuilder`` closure and renders through the same code as the models, so a table built to match a model comes out exactly as a fresh install creates it:

| Model | `TableBuilder` |
|---|---|
| a column | `t.column("name", .text)`; `nullable: true` for an optional property |
| `@Column(default: .value(0))` | `t.column("n", .integer, default: "0")`, the SQL text of the default |
| `@Column(unique: true)` | `t.column("email", .text, unique: true)` |
| the primary key | `t.primaryKey("id")`, `t.primaryKey("a", "b")`, `autoincrement: true` |
| a typed-ID column | `t.foreignKey(["owner_id"], references: "user", columns: ["id"])`; also creates the index |
| `@Column(index: false)` on a foreign key | `index: false` |
| `#Index<T>(\.createdAt)`, `@Column(index: true)` | `t.index("created_at")` |
| `#Unique<T>(\.ownerID, \.label)` | `t.index("owner_id", "label", unique: true)` |
| `@Table(checks: […])` | `t.check(#"length("label") > 0"#)` |
| `@Table(strict: false)`, `@Table(withoutRowID: true)` | the `strict:` and `withoutRowID:` arguments of `createTable` |

Defaults are compared as text, so a migration writes the text the model renders: `"TRUE"` for `.value(true)`, `"''"` for an empty string, `"1.0"` for `.value(1)` on a `Double`. When in doubt, print `renderDDL()` and copy.

`t.unique("a", "b")` adds a table-level `UNIQUE (…)` constraint, which no model declares. Use it for tables outside `Schema` only; for a model's `#Unique` write `t.index(…, unique: true)`.

``MigrationContext/dropTable(_:ifExists:)``, ``MigrationContext/createIndex(_:on:columns:unique:ifNotExists:)`` and ``MigrationContext/dropIndex(_:ifExists:)`` do what their names say.

### Altering tables

``MigrationContext/alterTable(_:)`` returns an ``AlterTable`` for one table:

```swift
let migration = Migration("003-file-details") { m in
  let file = m.alterTable("file")
  try await file.addColumn("note", .text)                              // nullable
  try await file.addColumn("pinned", .integer, nullable: false, default: "FALSE")
  try await file.addColumn("owner_id", .integer, references: "user", column: "id")
  try await file.renameColumn("path", to: "location")
  try await file.dropColumn("note")
}
```

**`addColumn`.** SQLite appends the column: it is the table's last, wherever the model declares it. ``AlterTable/addColumn(_:_:nullable:default:)`` refuses three shapes before the `ALTER TABLE` runs, with ``LoomORMError/unsupported(_:)``:

| Shape | Message |
|---|---|
| `nullable: false` without a default other than `NULL` | `addColumn: a NOT NULL column needs a literal default; use rebuildTable` |
| a default that is not a literal (`CURRENT_TIMESTAMP`, `(1 + 1)`) | `addColumn: the default must be a literal; use rebuildTable` |
| on a `STRICT` table, a literal of another storage class than the column's | `addColumn: the default does not have the column's storage class` |

SQLite itself accepts the first two on an empty table and rejects them on a table with rows. A migration that passes a test on an empty table would then fail on a device. The third SQLite 3.54.0 rejects only on a table with rows, and SQLite 3.43.2 does not reject at all, leaving values of the wrong class in a `STRICT` table. `addColumn` makes the outcome the same everywhere. A literal is a number with an optional sign, a string literal, a blob literal, `NULL`, `TRUE` or `FALSE`, optionally in parentheses.

Adding a `NOT NULL` column to an existing table therefore needs a literal default on the model as well (`@Column(default:)`, so that a fresh install renders the same `DEFAULT`), or a rebuild.

**`addColumn(references:)`.** ``AlterTable/addColumn(_:_:nullable:default:references:column:onDelete:onUpdate:index:)`` adds a foreign-key column and its index in two statements:

```sql
ALTER TABLE "file" ADD COLUMN "owner_id" INTEGER REFERENCES "user" ("id") ON DELETE RESTRICT ON UPDATE CASCADE;
CREATE INDEX "idx_file_owner_id" ON "file" ("owner_id");
```

Existing rows receive the default; when that value has no parent row, the foreign-key check fails the migration. The stored `CREATE TABLE` text carries the constraint inline on the column, where a fresh install writes a table constraint. SQLite's pragmas, validation and the comparison of <doc:TestingMigrations> report the two alike.

**`renameColumn`** (``AlterTable/renameColumn(_:to:)``) rewrites the name in the table's indexes and checks, in triggers, and in the `REFERENCES` clauses of child tables. No view text is rewritten, because no view exists while a body runs; the view step creates the views of `Schema` from their current definitions.

**`dropColumn`** (``AlterTable/dropColumn(_:)``) refuses a column that is the child side of a foreign key, with `dropColumn: the column is part of a foreign key; use rebuildTable`. SQLite decides that case by how the key was written: it refuses a column of a table-level constraint, which a fresh install writes, and drops one whose `REFERENCES` is inline, which `addColumn(references:)` writes. Without the check the same migration would succeed on upgraded databases and fail on fresh ones. SQLite also refuses to drop a column that is part of the primary key, `UNIQUE`, indexed, or named in a `CHECK` or a trigger. Use `rebuildTable` for all of these.

**`rename(to:)`** (``AlterTable/rename(to:)``) renames the table and rewrites the foreign keys and triggers that mention it.

### Rebuilding a table

``MigrationContext/rebuildTable(_:strict:withoutRowID:_:copying:)`` is SQLite's documented table rebuild, for changes `ALTER TABLE` cannot make: changing a column's type or nullability, changing the key, dropping a constrained column, splitting or merging columns. The builder describes the new table; `copying` says where each new column gets its values. A new column that no entry names gets its default, and an old column that no entry reads is dropped.

```swift
let migration = Migration("004-split-user-name") { m in
  try await m.rebuildTable("user", { t in
    t.column("id", .integer)
    t.column("first_name", .text, default: "''")
    t.column("last_name", .text, default: "''")
    t.primaryKey("id")
  }, copying: [.column("id", to: "id"), .column("name", to: "last_name")])
}
```

Inside the migration's transaction this runs:

```sql
SELECT "type", "name", "sql" FROM "sqlite_schema"                   -- remember the table's indexes and triggers
  WHERE "tbl_name" = ? COLLATE NOCASE AND "type" IN ('index', 'trigger') AND "sql" IS NOT NULL;
CREATE TABLE "user_loom_new" ("id" INTEGER PRIMARY KEY, "first_name" TEXT NOT NULL DEFAULT '', "last_name" TEXT NOT NULL DEFAULT '') STRICT;
INSERT INTO "user_loom_new" ("id", "last_name") SELECT "id", "name" FROM "user";
DROP TABLE "user";
PRAGMA legacy_alter_table = 1;                                       -- for this one statement
ALTER TABLE "user_loom_new" RENAME TO "user";
PRAGMA legacy_alter_table = 0;
-- the builder's indexes, then each remembered index whose name is still free, then each remembered trigger
EXPLAIN INSERT INTO "user" DEFAULT VALUES;                           -- compile every trigger on the table
EXPLAIN UPDATE "user" SET "id" = "id", "first_name" = "first_name", "last_name" = "last_name";
EXPLAIN DELETE FROM "user";
```

What to know:

- **Table options come from the call**, not from the old table. A table the model declares `@Table(strict: false)` or `@Table(withoutRowID: true)` is rebuilt with the same arguments; rebuilt without them it becomes a `STRICT` rowid table.
- **Child tables are untouched.** Enforcement is off during the run, so dropping the old table cascades nothing, and the `REFERENCES "user"` text of child tables is correct again after the rename. The foreign-key check after the body verifies the rows.
- **Indexes.** The builder's indexes are created under the names the model gives them. Other indexes the table had are re-created with their original SQL. One over a column that no longer exists fails there with `no such column`; drop it in the body before the rebuild.
- **Triggers** on the table are re-created and then compiled with `EXPLAIN`, which executes nothing. One that reads a dropped column fails the migration at that point. Two cases the check does not reach: a trigger declared `UPDATE OF` a dropped column is re-created and never fires, and a trigger on *another* table whose body names a dropped column fails when it next fires. Rewrite such triggers in the body.
- **`AUTOINCREMENT`.** When the builder's key is `autoincrement`, the table's high-water mark in `sqlite_sequence` is carried over, so ids of deleted rows are not handed out again.
- **Type changes** use ``ColumnCopy/expression(_:to:)``: `.expression(#"CAST("size" AS INTEGER)"#, to: "size")`.

### Raw SQL and data

``MigrationContext/execute(_:)`` runs one statement. Interpolated values are bound, as in any `SQLStatement`. ``MigrationContext/fetch(_:as:)`` reads rows for a data migration, and ``MigrationContext/executeScript(_:)`` runs a multi-statement script whose text is executed as is.

```swift
let migration = Migration("002-lowercase-attribute-keys") { m in
  try await m.execute(#"UPDATE "attributes" SET "key" = lower("key")"#)

  let long = try await m.fetch(#"SELECT "id", "value" FROM "attributes" WHERE length("value") > \#(255)"#, as: (Int, String).self)
  for (id, value) in long {
    try await m.execute(#"UPDATE "attributes" SET "value" = \#(String(value.prefix(255))) WHERE "id" = \#(id)"#)
  }
}
```

The migrator owns the transaction of a step. `execute` and `fetch` refuse `BEGIN`, `COMMIT`, `END` and `ROLLBACK` before the statement is prepared, with ``LoomORMError/unsupported(_:)``; `SAVEPOINT`, `RELEASE` and `ROLLBACK TO` pass. A script that contains `COMMIT`, `END` or `ROLLBACK` is refused before it runs. Either way the migration rolls back with nothing committed.

Because double-quoted string literals are off, a misspelt name fails. `lower("kee")` in the statement above stops the migration with an error whose message starts `no such column`. On a connection with SQLite's defaults the statement would succeed and set every key to the text `kee`.

Raw SQL that moves data names its columns. `ALTER TABLE ADD COLUMN` appends, so a column the model declares in the middle is in the middle on a fresh install and last on a database that received it through `addColumn`. `SELECT *` and an `INSERT` without a column list mean different things on the two.

### Views in a body

No view exists while a body runs. That has four consequences:

- The views of `Schema` are never created in a migration. The view step does that.
- ``MigrationContext/dropView(_:ifExists:)`` drops a view for good, also one that was set aside when the body started. A raw `DROP VIEW` cannot do that; it fails with `no such view`.
- ``MigrationContext/createView(_:sql:ifNotExists:)`` creates a view that `Schema` does not list. It exists for the rest of the body and blocks `ALTER TABLE` on what it reads from then on, so create views last.
- A trigger whose body reads a view cannot be compiled while the views are set aside. `renameColumn`, `dropColumn` and `rename(to:)` on any table then fail with `error in trigger …`, since SQLite compiles every trigger for those. A migration that needs them drops the trigger first and re-creates it at its end, in raw SQL.

## A worked example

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
      // definitions after the last migration.
    },
    Migration("002-lowercase-attribute-keys") { m in
      try await m.execute(#"UPDATE "attributes" SET "key" = lower("key")"#)
    },
  ],
  schema: Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self],
    views: [CustomerEvent.self]))
```

There is no "001-initial". Fresh installs create the schema directly, and the first shipped version of the app has an empty `migrations` array. A database created by release 1 holds only the baseline row; opening it with release 3 applies both migrations, creates the view, and leaves this log, with `user_version` at 2:

| name | position |
|---|---|
| `_loom_baseline` | -1 |
| `001-create-attributes` | 0 |
| `002-lowercase-attribute-keys` | 1 |

A fourth release renames `key` to `label`, splits the user's name and gives a file an owner. Each migration goes with a model change; without it, DEBUG validation and the test of <doc:TestingMigrations> fail.

```swift
// The models of release 4.
@Table
struct User {
  typealias RawID = Int
  var id: ID
  @Column(default: .value("")) var firstName: String
  @Column(default: .value("")) var lastName: String
}

@Table
struct File {
  typealias RawID = UUID
  var id: ID
  var path: String
  var ownerID: User.ID?          // declared last: ADD COLUMN appends
}

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  @Column("label", formerly: ["key"]) var label: String
  var value: String
}

@View("v_custom_data")
struct CustomerEvent {
  @Column("other_name") var name: String?
  static let definition: ViewDefinition = .sql(#"SELECT "label" AS "other_name" FROM "attributes""#)
}

// Appended to the list of release 3.
let release4: [Migration] = [
  Migration("003-rename-attributes-key-to-label") { m in
    // The view of release 3 still says "key". It is set aside while this body runs and
    // replaced by the new definition in the view step.
    try await m.alterTable("attributes").renameColumn("key", to: "label")
  },
  Migration("004-split-user-name") { m in
    try await m.rebuildTable("user", { t in
      t.column("id", .integer)
      t.column("first_name", .text, default: "''")
      t.column("last_name", .text, default: "''")
      t.primaryKey("id")
    }, copying: [.column("id", to: "id"), .column("name", to: "last_name")])
    try await m.execute(#"""
      UPDATE "user" SET
        "first_name" = substr("last_name", 1, instr("last_name", ' ') - 1),
        "last_name" = substr("last_name", instr("last_name", ' ') + 1)
      WHERE instr("last_name", ' ') > 0
      """#)
  },
  Migration("005-file-owner") { m in
    try await m.alterTable("file").addColumn("owner_id", .integer, references: "user", column: "id")
  },
]
```

Applied to a release 3 database that holds the users `Ada Lovelace` and `Plato`, the three steps leave `(Ada, Lovelace)` and `('', Plato)`, the column `attributes.label`, the column `file.owner_id` with `idx_file_owner_id`, and a view that selects `"label"`.

## Renames and `formerly:`

Loom never renames anything on its own. A rename is a migration (`renameColumn`, `rename(to:)`) plus the new name on the model. The `formerly:` arguments of ``Table(_:formerly:strict:withoutRowID:checks:)`` and of `@Column` record the earlier names so that validation can explain what it finds:

```swift
@Table("audit_log", formerly: ["audit"])
struct AuditEntry {
  typealias RawID = Int
  var id: ID
  @Column("payload", formerly: ["body"]) var payload: String
}
```

When the table `audit_log` is missing and a table `audit` exists, validation reports `SchemaDifference.missingTable("audit_log", presentAs: "audit")`, which prints as

```
table audit_log is missing; table audit exists (rename pending)
```

and likewise `missingColumn(table:column:presentAs:)` for a column. That is all `formerly:` does. Nothing renames a table or a column because of it, and `rebuildTable` does not read it. A former name is only looked for when the current name is missing.

## Seeding and what Schema cannot describe

``Migrator/seed`` runs once, on a fresh install, inside the transaction that creates the schema and after every table, index and view of `Schema` exists. Unlike a migration body it receives the ``Database`` and sees the current schema, so it uses the models like any other code:

```swift
var migrator = Migrator(migrations: [], schema: Schema(tables: [User.self]))
migrator.seed = { db in
  _ = try await db.insert(User.Draft(name: "admin"))
}
```

Migration bodies do not run on fresh installs. What every installation needs beyond the tables, indexes and views of `Schema` therefore goes in **two places**: in `seed`, for fresh installs, and in one migration, for the databases that already exist. That covers

- rows every installation needs (reference data, a default account), and
- schema objects `Schema` cannot describe: a virtual table such as an FTS5 index or an R-tree, a trigger, an index over an expression, a partial index.

`seed` describes the current state. When a later release changes it, `seed` is edited and a new migration brings existing databases along. Data *transformations*, such as `002` above, belong in migrations only: a fresh database has no old-format rows.

A full-text index over a model `Note`, with the triggers that keep it current, created twice from one text:

```swift
@Table
struct Note {
  typealias RawID = Int
  var id: ID
  var title: String
  var body: String
}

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

var migrator = Migrator(
  migrations: [
    // Databases that exist: create the objects, then index the rows that are already there.
    Migration("001-note-search") { m in
      try await m.executeScript(noteSearch)
      try await m.execute(#"INSERT INTO "note_fts" ("note_fts") VALUES ('rebuild')"#)
    }
  ],
  schema: Schema(tables: [Note.self]))
// Fresh installs: the same text. There are no rows yet; the triggers index what comes later.
migrator.seed = { db in
  try await db.execScript(noteSearch)
}
```

One shared string keeps the two paths equal, and `MigrationTesting.assertMigratedSchemaMatchesFresh` checks that they are (<doc:TestingMigrations>). Validation reports a virtual table as one "extra table" warning and does not look at triggers. Querying the index is LoomCore's full-text search API (`FTS5Query`, `match(_:)`).

Rules for `seed`:

- With ``Migrator/foreignKeyCheck`` set, `PRAGMA foreign_key_check` runs after the seed and before the log rows are written. A seed row without its parent fails the fresh install, also on a connection that does not enforce foreign keys, as ``LoomORMError/migrationFailed(name:underlying:)`` with the name ``Migrator/baselineName``.
- A throwing seed rolls the whole creation back. The file stays empty and the next `open` starts again.
- A `seed` never issues `COMMIT` or `ROLLBACK`. It holds the database, so nothing stops it, and either ends the creating transaction; after a `COMMIT` the file keeps a schema without log rows, which every later `open` refuses as unmanaged.

> Note: An `INSTEAD OF` trigger on a view of `Schema` cannot be created by a migration body, because the view does not exist while the body runs. Create such a trigger after `open`, at every launch, with `CREATE TRIGGER IF NOT EXISTS`. Once it exists the migrator keeps it whenever it drops and re-creates the view, with the trigger's original text.

## Validation in DEBUG builds

With ``Migrator/validateInDebug`` left `true`, a DEBUG build compares the live schema with `Schema` at every `open`. Release builds run no check. Every difference of one run arrives in one ``LoomORMError/schemaMismatch(_:)``, as a list of ``SchemaDifference`` values; its description prints one line per difference:

```
Schema differs from the declared models (3 difference(s)):
column user.name is missing
table file: foreign key: FOREIGN KEY (owner_id) REFERENCES user (id) ON DELETE RESTRICT ON UPDATE CASCADE is missing in the model
column attributes.key is missing
```

Validation runs in two places.

**After the view step**, the whole comparison. This is what catches a model that was changed without a migration: the database is up to date according to its log, and its tables differ from the models. The error is thrown unwrapped.

**Inside the transaction of the last pending migration**, the tables only. When they differ from the models, that migration does not commit, and the error is ``LoomORMError/migrationFailed(name:underlying:)`` wrapping the `schemaMismatch`. Correct the body and launch again; it runs on the same data. Only the last pending migration is checked, because `Schema` describes the tables after all migrations. Migrations the same run committed before it stay committed, and the list of differences then starts with ``SchemaDifference/committedMigrations(_:)`` naming them: the defect can be in any of them. A committed migration never runs again on that database, so correcting its body changes nothing there; restore the database from a copy, delete it, or repair it with a further migration.

### What is compared

| Compared | Difference | Notes |
|---|---|---|
| the table exists | ``SchemaDifference/missingTable(_:presentAs:)`` | nothing else is compared for a missing table |
| table options | ``SchemaDifference/strict(table:expected:)``, ``SchemaDifference/withoutRowID(table:expected:)`` | |
| columns, by name | ``SchemaDifference/missingColumn(table:column:presentAs:)`` | column order is not compared |
| column type, nullability | ``SchemaDifference/columnType(table:column:expected:actual:)``, ``SchemaDifference/columnNullability(table:column:expectedNullable:)`` | |
| column default, as text | ``SchemaDifference/columnDefault(table:column:expected:actual:)`` | `0` and `(0)` are equal; `1` and `TRUE` are not |
| primary key, `AUTOINCREMENT` | ``SchemaDifference/primaryKey(table:expected:actual:)``, ``SchemaDifference/autoincrement(table:expected:)`` | |
| foreign keys, both ways | ``SchemaDifference/foreignKey(table:detail:)`` | columns, parent, both actions |
| indexes and uniqueness | ``SchemaDifference/missingIndex(table:columns:unique:)``, ``SchemaDifference/indexDefinition(table:name:detail:)`` | any index with the same columns and uniqueness satisfies an expectation, whatever its name; a unique index and a `UNIQUE` constraint are interchangeable |
| `CHECK` constraints | ``SchemaDifference/checks(table:expected:actual:)`` | compared as text, whitespace collapsed |
| views | ``SchemaDifference/missingView(_:)``, ``SchemaDifference/viewColumns(view:expected:actual:)``, ``SchemaDifference/invalidView(view:message:)`` | the view is compiled; its columns must match the model's in order |

Names are matched as SQLite matches them, without regard to the case of the letters A to Z. The `detail` of a difference is text for a person; do not parse it.

**Warnings.** Tables, columns, indexes and views that the database has and the models do not are warnings (``SchemaDifference/isWarning``): ``SchemaDifference/extraTable(_:)``, ``SchemaDifference/extraColumn(table:column:)``, ``SchemaDifference/extraIndex(table:name:)``, ``SchemaDifference/extraView(_:)``. They never fail an `open`, so a database to which something was only added still opens. DEBUG builds log them, one line each, to `os.Logger(subsystem: "Loom", category: "database")`.

Validation also resolves the relationships of the models, so an unresolved or ambiguous inverse surfaces at startup (<doc:Relationships>).

The comparison is lenient where databases in the field need it to be. The stricter comparison for tests, in which nothing is a warning and nothing is interchangeable, is in <doc:TestingMigrations>.

### Validating by hand

``Migrator/validateSchema(_:)`` runs the comparison in any build. It reads only, throws `schemaMismatch` with the non-warning differences, and returns the warnings. ``Migrator/hasCompletedMigrations(_:)`` tells whether the log lists exactly the declared migrations; it works on a read-only database and never creates the log table.

```swift
let migrator = Migrator(migrations: [], schema: Schema(tables: [User.self, File.self]))

if try await migrator.hasCompletedMigrations(db) {
  let warnings = try await migrator.validateSchema(db)
  for case .extraTable(let name) in warnings {
    print("not declared:", name)
  }
}
```

## Erasing the database on schema change

During development the models change faster than migrations are written. ``Migrator/eraseDatabaseOnSchemaChange`` lets `open` delete the database and create it again from the models:

```swift
var migrator = Migrator(migrations: [], schema: Schema(tables: [User.self, File.self]))
#if DEBUG
migrator.eraseDatabaseOnSchemaChange = true
#endif
```

The flag is honoured in DEBUG builds only, and only by `open`; release builds ignore it whatever its value, and so does `migrate(_:)` called directly. `open` erases when both of the following hold:

- The migrator threw, unwrapped, ``LoomORMError/unknownMigrations(_:)``, ``LoomORMError/migrationHistoryMismatch(expected:found:)``, or a ``LoomORMError/schemaMismatch(_:)`` with at least one non-warning difference that concerns a table.
- This `open` had neither created the schema nor applied a migration.

Erasing closes the connection, deletes the database file with its `-wal`, `-shm` and `-journal` siblings, logs a warning that names the reason, and runs the open sequence once more. An error from the second attempt propagates.

Never erased:

- **A failed migration**, whatever it wraps, the DEBUG mismatch of a new migration included. The migration was rolled back and the rows are as they were; a bug in a new migration must not destroy the developer's data.
- **A database Loom did not create.**
- A mismatch made of view differences only. A new file would fail the same way.
- A mismatch found after this `open` created the schema or migrated. The code does not validate against its own output, and a new file would not either.

## Databases the migrator refuses

**Unmanaged databases.** A file that holds objects and no log row was not created by Loom. `open` throws ``LoomORMError/unmanagedDatabase`` before it changes the journal mode, so the file is byte for byte what it was. A database created with LoomCore alone, or by another library, is such a file. Adopting one is not supported in this version: create a new database with Loom and copy the rows.

**Downgrades.** A log that continues past the declared list was written by a newer build. `open` throws ``LoomORMError/unknownMigrations(_:)`` with the names this build does not know and writes nothing. The application decides what follows: ask the user to update, or delete the file when it is a cache.

**History mismatch.** A log that disagrees with the list before its end means a shipped migration was renamed, removed or reordered, a new one was inserted before it, or the database comes from another branch of the code. `open` throws ``LoomORMError/migrationHistoryMismatch(expected:found:)``. This is a defect in the build, not a state of the user's data, which is why it has its own error.

```swift
let url = URL.documentsDirectory.appending(path: "cache.sqlite")
var configuration = DatabaseConfiguration()
configuration.migrator = Migrator(migrations: [], schema: Schema(tables: [User.self]))

do {
  let db = try await Database.open(url: url, configuration: configuration)
  _ = db
} catch LoomORMError.unknownMigrations(let names) {
  print("written by a newer version:", names)
} catch LoomORMError.migrationFailed(let name, let underlying) {
  print("migration \(name) rolled back:", underlying)
} catch let error where LoomORMError.isBusy(error) {
  // Another connection was migrating the same file for longer than the busy timeout.
}
```

After any of these errors `open` has closed the connection. The full list of cases and their texts is in <doc:ErrorHandling>.

### Which errors are wrapped

`migrate` has three kinds of step, each one exclusive transaction: creating a fresh database, applying one migration, and replacing views. An error thrown inside a step leaves as ``LoomORMError/migrationFailed(name:underlying:)``, with ``Migrator/baselineName``, the migration's name or ``Migrator/viewsName`` as `name`, and the step has rolled back. Everything outside a step propagates unchanged: `unmanagedDatabase`, `unknownMigrations`, `migrationHistoryMismatch`, the `schemaMismatch` of the validation after the view step, an `unsupported` from rendering the schema, and any LoomCore error from the reads.

Cancellation is never reported as a failed migration. A cancelled task gets `CancellationError` from `migrate`, the step it interrupted is rolled back, and the connection settings are restored.

## Two connections opening one file

An app and its extension can open the same file at the same moment. Classification and the list of pending migrations are computed before any lock is held, and every transaction of a run that writes begins by reading again what its plan rests on. A connection that finds the work done by another starts over and treats the database as up to date. No migration is applied twice.

The connection that came second fails only when its wait for the other outlasts the busy timeout. In WAL mode that is a step's `BEGIN EXCLUSIVE`, and the error arrives wrapped in `migrationFailed`; in a rollback-journal mode a read outside a step can wait too, and its error arrives bare. ``LoomORMError/isBusy(_:)`` is `true` for both shapes. Whichever it is, the connection that failed wrote nothing, and a later `open` succeeds.

## Rules for writing migrations

- **Append only.** Never edit, rename, reorder or remove a migration that has shipped. The log is compared with the list position by position, and a database in the field has already run the old body.
- **Names, not models.** A body has no `Database` and cannot use `@Table` types. Write table and column names out; they describe the schema at that point in history.
- **Every model change goes with a migration**, except a change to a view definition. `MigrationTesting.assertNoPendingModelChanges` catches the change that was forgotten (<doc:TestingMigrations>).
- **Produce what the model renders.** Index names, the origin of each uniqueness rule, defaults as text, `AUTOINCREMENT` and the table options must come out as a fresh install creates them. `MigrationTesting.assertMigratedSchemaMatchesFresh` compares the two.
- **Add columns with `addColumn`**, and give a `NOT NULL` column a literal default on the model and in the migration. Everything else is a rebuild.
- **Test on tables that hold rows.** Several SQLite checks apply only to populated tables.
- **What `seed` provides, one migration provides too**, with the same text.
- **Name columns in raw SQL.** Column order differs between fresh and upgraded databases.
- **Quote identifiers with double quotes and strings with single quotes.** During a run a double-quoted name that matches no column is an error.
- **Await nothing but the DSL in a body.** `MigrationContext` and the body are isolated to ``DatabaseActor``, so a step that awaits only the DSL runs from `BEGIN` to `COMMIT` without another task in between. A body that awaits a network call or `Task.sleep` gives the actor up while it holds an exclusive lock; a second `Database` on the same file can then stall the process for the whole busy timeout. A helper function that takes the `MigrationContext` is declared `@DatabaseActor`.
- **Never issue transaction control.** The migrator owns the transaction of every step.
- **Do not call `migrate` on a database that is in use.** Between migrations foreign keys are off. `open` runs it before the database is shared; that is the supported way.
