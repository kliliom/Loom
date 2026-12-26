# Relationships

Declare properties that hold other records, and know exactly which statements load them.

## Overview

A relationship is a property of a model that holds another record (`var file: File?`) or a list of records (`var attributes: [Attributes]`). It is not a column. Loom infers relationships from the shape of the declaration, loads them eagerly and one level deep when a record is fetched, and never writes through them.

```swift
@Table
struct UserFile {
  typealias RawID = UUID
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
  var file: File?                  // to-one: the File whose id is fileID
  var attributes: [Attributes]     // to-many: the Attributes rows whose userFileID is this id
}

@Table
struct Attributes {
  typealias RawID = Int
  var id: ID
  var userFileID: UserFile.ID
  var key: String
  var value: String
}

let userFiles = try await db.from(UserFile.self).where { $0.size > 1024 }.fetch()
for userFile in userFiles {
  print(userFile.file?.path ?? "-", userFile.attributes.count)
}
```

The fetch runs three statements, whatever the number of rows: one for the `user_file` rows, one for all the files they reference, one for all their attributes. There is no lazy loading, no faulting and no proxy object. A fetched row is a complete, `Sendable` value that keeps no connection to the database.

### To-one relationships

A stored `var` typed `X?` is a to-one relationship when exactly one sibling column is typed `X.ID` or `X.ID?`. The sibling is the foreign key; the relationship property is filled with the row that key identifies.

- The property must be optional and a `var`. With a non-nullable key the property is `nil` only when the referenced row does not exist; with a nullable key (`X.ID?`) it is also `nil` whenever the key is.
- The match is on the written types, token for token. `var file: File?` matches a sibling typed `File.ID`; `var file: Models.File?` matches `Models.File.ID` and not `File.ID`.
- With no sibling typed `X.ID`, a property typed `X?` is an ordinary nullable column, and `X` must be a column type.
- The foreign-key column is the source of truth. Assigning `row.file = otherFile` without changing `row.fileID` has no effect on any write.
- The target can be any model with a key: a table, or a view that declares one.

The foreign key does not need a constraint. A sibling marked `@Column(references: .none)` still makes the property a relationship, because loading needs the key value and nothing else. That is how a soft reference is loaded; a key that matches no row simply yields `nil`.

### To-many relationships

A stored `var` typed `[X]`, without `@Column`, is a to-many relationship: the rows of `X` whose foreign key points at this record.

- The declaring model needs a primary key, and `X` must be a table with a foreign-key column typed with the declaring model's id. In the example, `Attributes.userFileID` is typed `UserFile.ID`.
- Which column of `X` that is gets resolved when the relationship is first used, from the foreign keys `X` declares (<doc:Identifiers>). A column marked `references: .none` or `references: .table(…)` is not a candidate.
- Children arrive ordered by the child table's primary key, or by `rowid` when the child has none. For an integer key assigned by SQLite that is insertion order. For a UUID key it is byte order, which is stable and otherwise meaningless; sort in Swift when you need another order.
- A record without children gets `[]`.
- With `@Column`, `[X]` is not a relationship but a column holding a JSON array (<doc:ModelsAndMacros>). `[X]?` without `@Column` is an error.

### Choosing the foreign key with @Relation

``Relation(via:inverse:)`` is needed only where the declaration alone is ambiguous or the spellings do not line up.

`via:` names the sibling column of a to-one relationship. It is required when two siblings are typed with the same id:

```swift
@Table
struct Revision {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID
  var previousFileID: File.ID?
  @Relation(via: \Revision.fileID) var file: File?
  @Relation(via: \Revision.previousFileID) var previous: File?
}
```

`inverse:` names the foreign-key column on the child of a to-many relationship. It is required when the child has several foreign keys to the parent:

```swift
@Table
struct Document {
  typealias RawID = Int
  var id: ID
  var authorID: Author.ID
  var editorID: Author.ID?
  var title: String
}

@Table
struct Author {
  typealias RawID = Int
  var id: ID
  var name: String
  @Relation(inverse: \Document.authorID) var authored: [Document]
  @Relation(inverse: \Document.editorID) var edited: [Document]
}
```

Rules for both arguments:

- Each is a key-path literal with a root and exactly one property: `\Revision.fileID`, `\Document.authorID`. A root-less key path (`\.fileID`) does not compile, because the parameter's type gives the compiler no root to infer.
- `via:` is rooted at the enclosing type, by name or as `Self` (`\Self.fileID`), and names a column of it. `inverse:` is rooted at the element type of the array.
- `via:` belongs on an `X?` property and `inverse:` on an `[X]` property. The attribute does not turn a property of another shape into a relationship, and cannot be combined with `@Column` or `@Transient`.

`via:` also covers the case where the key is typed through another model's id. A view with a key that reuses a table's id type can be a to-one target:

```swift
@View("v_file_usage")
struct FileUsage {
  var id: File.ID
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#)
}

@Table
struct Download {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID
  var file: File?                                      // inferred from fileID
  @Relation(via: \Self.fileID) var usage: FileUsage?   // FileUsage.ID is File.ID
}
```

The macro takes the named sibling on trust, and the compiler checks at the generated call that its type is the target's `ID`.

### What a relationship property is not

Relationship properties exist only on the Swift struct. They are absent from everything else the macro generates:

- **Not in `Columns`.** `select(\.file)`, `where { $0.file … }` and `order(\.attributes)` do not compile: `value of type 'UserFile.Columns' has no member 'file'`. Filter on the foreign-key column, or join (<doc:QueryingData>).
- **Not in `Draft` or `Patch`**, not in the schema, and not in any generated statement.
- **In the memberwise initializer with a default**, `nil` or `[]`, so a value built in Swift needs no relationships. An initial value other than `= nil` or `= []` on the property is an error.
- **In `==`.** The synthesised `Equatable` compares every stored property, relationships included. Two fetches of the same row are equal only if their loaded children are equal, and a row fetched with relationships differs from the same row fetched without.

### Which calls load relationships

| Call | Loads |
| --- | --- |
| `fetch()` and `fetchOne()` of whole records | yes |
| ``Database/find(_:id:)``, ``Database/require(_:id:)``, ``Database/find(_:ids:)`` | yes |
| The same calls through a repository (<doc:Repositories>) | yes |
| An observation's refetch; a live object's refresh | yes |
| `fetch()` after `excludingRelationships()` | no |
| A projection: `select(…)`, and `selectAll()` on a joined query | no |
| `fetchCount()`, bulk `update` and `delete` | no; no row is decoded |
| The row returned by `insert`, `insertIfAbsent`, `update`, `upsert`, `save` | no |
| Raw SQL through ``Database/fetch(_:as:)->[R]`` | no |

Loading is always one level deep and only for the record type that was fetched. In a joined query that returns tuples such as `(UserFile, User)`, neither side is loaded.

### The statements a fetch executes

Every relationship is loaded with one *select-in batch*: the keys of all parents are collected, duplicates removed, and bound to a single `IN` list. For three `UserFile` rows that reference two distinct files:

```swift
let user: User.ID = 1
let userFiles = try await db.from(UserFile.self).where { $0.userID == user }.fetch()
```

```sql
BEGIN DEFERRED TRANSACTION
SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count"
  FROM "user_file" WHERE ("user_file"."user_id" = ?)
SELECT "file"."id", "file"."path"
  FROM "file" WHERE "file"."id" IN (?, ?)
SELECT "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value"
  FROM "attributes" WHERE "attributes"."user_file_id" IN (?, ?, ?, ?) ORDER BY "attributes"."id"
COMMIT TRANSACTION
```

The to-one batch selects the target by its primary key. The to-many batch selects the children by their foreign key, ordered by the child's key, and Loom groups them by parent in memory. Three parent keys are bound to a list of four: lists are padded to fixed sizes, as described below.

``Database/find(_:id:)`` does the same for one row, with lists of one:

```sql
BEGIN DEFERRED TRANSACTION
SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count"
  FROM "user_file" WHERE "user_file"."id" = ?
SELECT "file"."id", "file"."path" FROM "file" WHERE "file"."id" IN (?)
SELECT "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value"
  FROM "attributes" WHERE "attributes"."user_file_id" IN (?) ORDER BY "attributes"."id"
COMMIT TRANSACTION
```

Details that hold for every loading fetch:

- **Parent order is preserved.** Loading assigns into the rows in place; the order your query asked for is the order you get.
- **No statement without keys.** When the parent statement returns no row, no child statement runs. For a nullable to-one key, parents whose key is `nil` are skipped, and when every key is `nil` the batch is not issued at all.
- **One batch per relationship.** Two relationships to the same target, such as `Revision.file` and `Revision.previous`, are two statements.
- **Values are bound.** The key lists are parameters, and the statements go through the statement cache.
- **A to-one batch is the statement of `find(_:ids:)`.** Loading two files and calling `db.find(File.self, ids:)` with two ids execute the same text and share one cache entry.
- **The foreign-key index serves the to-many batch.** Loom creates `idx_attributes_user_file_id` for the inferred foreign key, so the batch is an index search per parent key, not a table scan. `@Column(index: false)` on the foreign key removes that index and with it the fast path.

#### How many statements

A key list holds at most 500 keys (``RelationshipLoader/chunkSize``); more distinct keys run as further statements of the same shape. For a fetch that returns `n` parents, the number of `SELECT` statements is

- 1 for the parents, plus
- for each relationship, the number of distinct non-`nil` keys divided by 500, rounded up.

So 3 `UserFile` rows cost 3 statements, 500 rows cost 3, and 1 200 rows with 1 200 distinct files cost 1 + 3 + 3 = 7. The count never depends on how many children a parent has, and each parent's children come from exactly one statement.

The last list of a batch is padded to the next of the sizes 1, 2, 4, 8, 16, 32, 64, 128, 256 and 500 (``RelationshipLoader/buckets``) by repeating its last key. Repeated keys in an `IN` list change nothing, and the padding keeps the number of distinct statement texts per relationship at ten, which a statement cache of the default size holds comfortably.

#### One snapshot

A fetch that loads relationships runs its parent statement and all its batches inside one deferred transaction, the `BEGIN DEFERRED TRANSACTION` and `COMMIT TRANSACTION` above. SQLite serves every statement of that transaction from one snapshot, so a commit by another task or process cannot slip in between and produce children that disagree with their parents.

- When the calling task is already inside a transaction (`db.read {}`, `db.write {}` or `transaction {}`), the fetch uses it as it is. It opens no transaction of its own and no savepoint.
- A model without relationships, and any fetch after `excludingRelationships()`, is a single statement and opens nothing.
- While the fetch's transaction is open, other tasks' statements on the same ``Database`` wait for it. A fetch of many parents with large sets of children holds them up for its whole duration; use `limit`, `excludingRelationships()` or a projection where that matters.

### One level deep

Children are returned with their own relationship properties empty. If `File` declared relationships of its own, `userFile.file?.<relationship>` would be `nil` or `[]` after a `UserFile` fetch; nothing follows a chain.

To go a level further, or to reach rows that no relationship covers, fetch them yourself with ``Database/find(_:ids:)``. That is one more select-in batch, and it loads the relationships of what it fetches:

```swift
let userFiles = try await db.from(UserFile.self).fetch()
let users = try await db.find(User.self, ids: Set(userFiles.map(\.userID)))
let userByID = Dictionary(uniqueKeysWithValues: users.map { ($0.id, $0) })
```

Wrap both calls in `db.read { }` when they must see one snapshot (<doc:DatabaseAndConfiguration>).

Because loading stops after one level, declarations may form cycles as long as one edge is to-many: `UserFile.file: File?` together with `File.userFiles: [UserFile]` is fine, and so is a to-many self-reference. A cycle of to-one properties cannot be declared at all, since each to-one property stores its target inline and a struct cannot contain itself:

- **Directly** (`var parent: Node?` in `Node`): the macro reports it. Keep the foreign-key column and declare the other direction.
- **Across types** (`User.profile: Profile?` with `Profile.user: User?`): the compiler reports `value type 'User' cannot have a stored property that recursively contains it` on each type. Declare the to-one side on the type that holds the foreign key and the other side as to-many, which then holds zero or one element.

A tree is a foreign key to the same table plus the to-many side:

```swift
@Table
struct Node {
  typealias RawID = Int
  var id: ID
  var parentID: ID?
  var name: String
  var children: [Node]
}

let nodes = try await db.from(Node.self).fetch()              // every node, with its direct children
let roots = nodes.filter { $0.parentID == nil }
let parents = try await db.find(Node.self, ids: Set(nodes.compactMap(\.parentID)))
```

```sql
SELECT "node"."id", "node"."parent_id", "node"."name" FROM "node"
SELECT "node"."id", "node"."parent_id", "node"."name" FROM "node" WHERE "node"."parent_id" IN (?, ?) ORDER BY "node"."id"
```

Each node's `children` holds its direct children in key order; each child's own `children` is `[]`. The key property `id` is not a foreign key, so `children` resolves through `parentID` without `@Relation`. Two self-reference columns (`parentID` and `rootID`) are ambiguous like any two foreign keys to one target and need `inverse:`.

### Skipping the load

`excludingRelationships()` turns loading off for one query. The properties stay `nil` and `[]`, and the fetch is one statement without a transaction:

```swift
let bare = try await db.from(UserFile.self).excludingRelationships().fetch()
let sizes = try await db.from(UserFile.self).select(\.size, \.count).fetch()   // a projection loads nothing either
```

Raw SQL decodes records without loading them. The generated loader is public, so you can run it yourself over rows from any source; do it inside `db.read { }` to get the snapshot a fetch would give you:

```swift
let minSize = 1024
let loaded = try await db.read { db in
  var rows = try await db.fetch(
    #"SELECT \#(UserFile.selectList, mode: .raw) FROM "user_file" WHERE \#(UserFile.columns.size > minSize)"#,
    as: UserFile.self)
  try await UserFile.loadRelationships(into: &rows, on: db)
  return rows
}
```

`loadRelationships(into:on:)` opens no transaction itself. Called outside one it works, without the snapshot guarantee.

### Writes never touch relationships

Inserting, updating, upserting or saving a record binds its columns and nothing else. Whatever the relationship properties hold is ignored: there is no dirty tracking, no cascade save and no child delete issued by Loom.

```swift
let owner = try await db.insert(User.Draft(name: "Ada"))
let file = try await db.insert(File.Draft(path: "/tmp/report.pdf"))

let (userFile, attribute) = try await db.write { db in
  let userFile = try await db.insert(UserFile.Draft(userID: owner.id, fileID: file.id, size: 10, count: 2))
  let attribute = try await db.insert(Attributes.Draft(userFileID: userFile.id, key: "colour", value: "red"))
  return (userFile, attribute)
}
// userFile.file == nil and userFile.attributes == []: a write returns the row, not its relationships

let loaded = try await db.require(UserFile.self, id: userFile.id)
// loaded.file == file, loaded.attributes == [attribute]
```

- **Children are written through their own type**, with the parent's id in their foreign-key column. Group the writes in `db.write { }` when they must be atomic.
- **A row returned by a write is not loaded.** Its relationship properties are `nil` and `[]` even when related rows exist. Fetch it again when you need them; a write does not do so on its own, because that would double its statement count.
- **Updating a fetched row is safe.** `db.update(row)` on a row whose `file` or `attributes` were changed in Swift writes the columns only.
- **Deleting a parent follows the schema.** What happens to the children is the foreign key's `onDelete` action, enforced by SQLite. The default is `.restrict`: deleting a `UserFile` that still has `Attributes` rows throws ``LoomORMError/foreignKeyViolation(message:)``. With `@Column(onDelete: .cascade) var userFileID: UserFile.ID` on the child, SQLite deletes the children with the parent.

### Resolution errors

A to-one relationship is fully checked at compile time. A to-many relationship has one step the macro cannot do: it sees only the declaring struct, not the child's members, so the child's foreign key is found at run time from the child's static `foreignKeys`. Two errors can come out of that step:

| Error | Cause | Fix |
| --- | --- | --- |
| ``LoomORMError/unresolvedRelationship(parent:property:)`` | The child has no inferred foreign key to the parent, or `inverse:` names a column that is not one | Type the child's column with the parent's `ID`, or correct `inverse:` |
| ``LoomORMError/ambiguousRelationship(parent:property:candidates:)`` | The child has several foreign keys to the parent and the property has no `inverse:` | Add `@Relation(inverse:)` |

Both carry the parent's table name and the Swift name of the relationship property; the second also lists the candidate columns. Their texts read:

```
unresolvedRelationship: orphan.files: no foreign key to orphan found on the child type.
ambiguousRelationship: file.revisions: several foreign keys to file on the child type (file_id, previous_file_id); add @Relation(inverse:).
```

When they surface:

- **In DEBUG builds, when the database is opened.** Schema validation resolves every relationship of every table in the migrator's schema without running a statement, so a mistake fails the first launch, from `Database.open`, not the first fetch of that type (<doc:SchemaAndMigrations>).
- **Otherwise, from the fetch.** In a release build, or for a model that is not in the schema, the first fetch that loads the relationship throws, even when it returns no rows.

A successful resolution is cached for the life of the process. A many-to-many property, such as `[Group]` on `User` through a `Membership` table, has no direct foreign key and reports `unresolvedRelationship`; see the next section for what to declare.

A missing row is never an error. A to-one key without a matching row yields `nil`.

### What is not supported

Loom 1.0 keeps relationships deliberately small. These are not available:

- **Lazy loading or faulting.** A relationship is loaded with its record or not at all.
- **Nested eager loading.** There is no `include(\.file.owner)`; load the next level with ``Database/find(_:ids:)``.
- **A custom child order.** Children are ordered by the child's primary key. Sort in Swift, or fetch the children with their own ordered query.
- **Many-to-many and has-one-through.** Model the join table and reach the far side through it.
- **Relationships on views.** A `@View` struct that declares a relationship-shaped property does not compile. A view with a key can be the *target* of a to-one relationship.
- **Relationships of joined tuple rows.** `(UserFile, User)` rows from a joined query are not loaded.
- **Composite foreign keys.** A relationship follows a single-column foreign key.
- **A to-one self-reference.** Keep the id column; the to-many direction is available.

For a many-to-many link, declare the two halves that do have foreign keys and combine them:

```swift
@Table
struct Team {
  typealias RawID = Int
  var id: ID
  var name: String
  var memberships: [Membership]        // through Membership.teamID
}

@Table
struct Membership {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var teamID: Team.ID
  var role: String
  var team: Team?                      // through teamID
}

let userID: User.ID = 1

// The user's teams, through the join rows: two statements.
let memberships = try await db.from(Membership.self).where { $0.userID == userID }.fetch()
let teams = memberships.compactMap(\.team)

// Or the far side directly, with a subquery.
let sameTeams = try await db.from(Team.self)
  .where { $0.id.in(db.from(Membership.self).select(\.teamID).where { $0.userID == userID }.subquery) }
  .fetch()
```

### Compile-time diagnostics

The macro reports declarations it cannot give a meaning:

| Message | Cause |
| --- | --- |
| `'file' is a to-one relationship to 'File' (sibling 'fileID' is typed 'File.ID') and must be optional. Declare it as 'File?'.` | A non-optional property next to a matching id column |
| `'file' is ambiguous: 'fileID' and 'previousFileID' are both typed 'File.ID'. Add '@Relation(via: \Revision.fileID)' to choose the foreign key.` | Two sibling columns of the same id type |
| `'parent' would store a 'Node' inside 'Node', which a struct cannot do. …` | A property typed as the enclosing type or its optional |
| `'[X]?' is not a relationship. Use '[X]' for a to-many relationship or add '@Column' for a JSON column.` | An optional array without `@Column` |
| `Relationship properties must be 'var'; Loom assigns them after decoding.` | A `let` relationship |
| `Relationship properties are filled by loading; remove the initializer or use the default 'nil' / '[]'.` | An initial value other than `nil` or `[]` |
| `To-many relationships require a primary key on 'Log'; …` | `[X]` in a table without a key |
| `'via:' must be rooted at 'Revision' (or 'Self').` and `'inverse:' must be rooted at 'Document', the element type of 'authored'.` | A key path with the wrong root |
| `'fileID' is not a column of 'Revision'.` | `via:` names something that is not a sibling column |
| `'via:' applies to to-one relationships; use 'inverse:' for '[Attributes]'.` and `'inverse:' applies to to-many relationships; use 'via:' for 'File?'.` | The wrong argument for the property's shape |
| `'@Relation' applies only to 'X?' with a sibling 'X.ID' or to '[X]' properties.` | `@Relation` on a column or a computed property |
| `'@Relation' cannot be combined with '@Column' or '@Transient'.` | Conflicting attributes |
| `Views do not load relationships. Keep the 'File.ID' column and fetch 'File' separately, or add '@Column' if '[File]' is a JSON column.` | A relationship-shaped property, or `@Relation`, in a `@View` |

The compiler reports what needs type information, at the generated loader call inside the expansion: a to-one target without a key (`type 'File' does not conform to protocol 'Identified'`), a `via:` column whose type is not the target's `ID`, and a to-many element type that is not a table.

A frequent surprise is an array of plain values. `var tags: [String]` without `@Column` is read as a to-many relationship to `String` and fails inside the expansion; write `@Column var tags: [String]` for a JSON column.

### Relationships, observation and live objects

An observation records every table its fetch reads, and that includes the tables of the batches. An observation of a `UserFile` fetch therefore re-runs when an `attributes` or `file` row changes, and emits when the loaded value differs, since equality includes children (<doc:ObservingChanges>). A live object refreshes with ``Database/find(_:ids:)`` and so tracks its relationships the same way (<doc:LiveObjects>).

One consequence concerns self-references. A model whose relationship reads its own table, like `Node.children`, is observed by id at the level of the table, although its integer key would otherwise allow tracking the single row.

### Memory

Everything a fetch loads is materialised at once: the parents, every referenced to-one row and every matching child. The same to-one row is copied into each parent that references it; the copies share their string, array and data buffers. For large results page with `limit` and `offset`, skip loading, or project the columns you need. A to-many relationship with thousands of children per parent is better fetched with its own query:

```swift
let id: UserFile.ID = UserFile.ID()
let attributes = try await db.from(Attributes.self)
  .where { $0.userFileID == id }
  .order(\.key)
  .limit(100)
  .fetch()
```

## Topics

### Declaring relationships

- ``Relation(via:inverse:)``
- ``ForeignKeyDescriptor``

### Loading

- ``RelationshipLoader``
- ``Record/loadRelationships(into:on:)``
- ``Record/hasRelationships``

### Errors

- ``LoomORMError/unresolvedRelationship(parent:property:)``
- ``LoomORMError/ambiguousRelationship(parent:property:candidates:)``
