# Repositories

Give one entity an object that holds its database, has the standard reads and writes, and is the place for your own queries.

## Overview

A repository is a `Sendable` object that holds a ``Database`` and exposes the operations of one record type as methods. The ``Repository(_:)`` macro generates the holder; the methods come from extensions of the ``Repository`` protocol; the custom queries are what you write:

```swift
@Repository(UserFile.self)
final class UserFileRepository {
  func large(minSize: Int) async throws -> [UserFile] {
    try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
  }
}

let files = UserFileRepository(database: db)

let big = try await files.large(minSize: 1024)
let count = try await files.count()
if let first = big.first {
  let patched = try await files.update(first.id) { $0.size = .set(0) }
  _ = try await files.delete(patched)
}
```

A repository adds no query language and no semantics of its own. Every method forwards to the ``Database`` method or query of the same meaning, described in <doc:QueryingData>, <doc:WritingData>, <doc:ObservingChanges> and <doc:LiveObjects>, and throws what that method throws. What a repository adds is a type: a value to inject, a name for the set of operations an entity supports, and a home for the queries that belong to it.

## Declaring a repository

`@Repository(T.self)` is applied to a `final class` or a `struct`. It adds exactly four things:

```swift
@Repository(UserFile.self)
final class UserFileRepository {}

// The macro adds, inside the type:
//   typealias Entity = UserFile
//   let database: Database
//   init(database: Database) { self.database = database }
// and beside it:
//   extension UserFileRepository: Loom.Repository {}
```

The rules:

- **A `final class` or a `struct`.** A class that is not `final` is an error ("@Repository requires 'final' (repositories are Sendable and must not be subclassed)"), and so is an `actor`, an `enum` and a `protocol`. Database work already runs on `DatabaseActor`, so a repository needs no actor of its own.
- **`Sendable`.** ``Repository`` refines `Sendable`, so the conformance the macro adds makes the compiler check the stored properties: they must be `let` and of `Sendable` types. A repository that needs mutable state states `@unchecked Sendable` in its inheritance clause and guards that state itself.
- **Access level.** `Entity`, `database` and `init(database:)` get the access level of the type (`public` for a `public` type). For a `private` or `fileprivate` type they get no modifier.
- **Your own `database` or `init(database:)`.** If the type declares either member, the macro does not generate it and says so in a note. A `database` you declare must have the type `Database` exactly (not `Database?`), and in a class it must be a `let`.
- **No capability protocols.** The macro adds ``Repository`` and nothing else. It sees only the tokens `UserFile.self`, not what `UserFile` conforms to, so it cannot choose a more specific protocol. The methods do not depend on one (next section).

A repository holds a strong reference to its database and nothing else. It has no cache: the identity map of live objects belongs to the ``Database``, so two repositories for one entity share it. Repositories are cheap; create them where they are needed.

## What a repository can do

The methods arrive through extensions of ``Repository`` that are constrained on the entity. A repository has exactly the methods its entity supports, and a call the entity does not support is a compile error:

| The entity is | Protocol of the entity | Methods |
|---|---|---|
| any table or view | `Record` | `all()`, `fetchAll()`, `count()`, `observeAll()`, `observe(_:)` with a query |
| a table or view with a key | `Identified` | `find(_:)`, `require(_:)`, `exists(_:)`, `find(ids:)`, `observe(_:)` with an id, `live(_:)`, `live(ids:)` |
| a table | `TableRecord` | `insert(_:)` with a draft or a row, `insert(contentsOf:)`, `insertIfAbsent(_:)`, `deleteAll()` |
| a table with a key | `IdentifiedTableRecord` | `update(_:)`, the two patch forms of `update`, `upsert(_:)`, `save(_:)`, `delete(_:)` with an id or a row, `delete(ids:)` |

So a repository for the view `CustomerEvent`, which has no key, can fetch, count and observe, and has no `find` and no `insert`. A repository for a view that declares a key also has `find`, `require`, `exists`, `observe(_:)` by id and `live(_:)`, and none of the writes: updates and deletes need a table.

### Reading

```swift
let files = UserFileRepository(database: db)

let everything = try await files.fetchAll()               // [UserFile], relationships loaded
let total = try await files.count()                       // SELECT COUNT(*) FROM "user_file"

if let id = everything.first?.id {
  let found = try await files.find(id)                    // UserFile?
  let row = try await files.require(id)                   // throws notFound when absent
  let present = try await files.exists(id)                // Bool
  let several = try await files.find(ids: [id])           // input order, missing ids skipped
  print(found == row, present, several.count)
}
```

`all()` is the starting point of every query: it returns `database.from(Entity.self)`, a ``Query`` bound to the repository's database. `fetchAll()` is `all().fetch()` and `count()` is `all().fetchCount()`.

### Writing

```swift
let files = UserFileRepository(database: db)
let user = try await db.insert(User.Draft(name: "Ada"))
let file = try await db.insert(File.Draft(path: "/tmp/a.txt"))

let created = try await files.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))
let patched = try await files.update(created.id) { $0.size = .set(4096) }

var row = patched
row.count = 3
let stored = try await files.update(row)
let saved = try await files.save(stored)                  // upsert

let wasDeleted = try await files.delete(saved.id)         // Bool
let removed = try await files.deleteAll()                 // Int; DELETE FROM "user_file"
```

These are the methods of <doc:WritingData> with the entity fixed, so the id-taking forms need no type argument: `files.update(id) { … }` and `files.delete(id)` work for bare and composite keys as well. As on ``Database``, no write is `@discardableResult`, the closure of the closure-form `update` runs in the caller's isolation, and `update(_:_:expectedVersion:)` takes an `expectedVersion` for models with a version column.

`deleteAll()` is the one bulk delete without a predicate, and it is named for it. `all().delete()` without `allRows: true` throws.

### Observing and live objects

```swift
let files = UserFileRepository(database: db)

let lists = files.observeAll()                                    // ValueObservation<[UserFile]>
let sizes = files.observe(files.all().select(\.size))             // ValueObservation<[Int]>

for try await current in lists {
  print(current.count)
}
```

- `observeAll()` observes `all()` and does not deliver a result equal to the last one.
- `observe(_:)` with a query accepts any query whose first table is the entity, joined or projected (`some QueryProtocol<Entity, Row>`). When the row type is `Equatable` (a record, a single value), results equal to the last delivered one are suppressed; a tuple row is not `Equatable`, so every refetch is delivered.
- The query is executed on the repository's database, **whatever database the query itself was bound to**. A repository's observations stay on its own connection.
- `observe(_:)` with an id observes one row and delivers `nil` while no row has the key.
- `live(_:)` and `live(ids:)` return ``Live`` objects and are `@MainActor`. The forms that take rows the caller already holds are not forwarded; call them on the database: `try await files.database.live(row)`.

See <doc:ObservingChanges> and <doc:LiveObjects> for what these deliver and when.

## Naming the capabilities

The constrained extensions give a repository its methods without any further declaration. Four protocols exist for *naming* a capability, so that it can be stated in a declaration and used as a type. They have no requirements of their own:

| Protocol | Requires of the entity | Says |
|---|---|---|
| ``IdentifiedRepository`` | `Identified` | by-key reads, by-key observation, live objects |
| ``WritableRepository`` | `TableRecord` | inserts |
| ``WritableIdentifiedRepository`` | `IdentifiedTableRecord` | both of the above, plus updates, upserts and deletes |
| ``ObservableRepository`` | nothing beyond ``Repository`` | intent only: every repository can observe |

Adopt one in the inheritance clause, and the compiler checks the entity against it:

```swift
@Repository(UserFile.self)
final class UserFileRepository: WritableIdentifiedRepository {}

@Repository(CustomerEvent.self)
struct CustomerEventRepository: ObservableRepository {}
```

Declaring `CustomerEventRepository` a `WritableRepository` does not compile, because `CustomerEvent` is a view and not a `TableRecord`.

Each protocol has `Entity` as its primary associated type, so code can depend on a capability instead of a concrete repository:

```swift
func archive(_ id: UserFile.ID, in files: some WritableIdentifiedRepository<UserFile>) async throws {
  let row = try await files.require(id)
  _ = try await files.update(row.id) { $0.count = .set(0) }
}

struct Sidebar {
  let users: any IdentifiedRepository<User>

  func name(of id: User.ID) async throws -> String? {
    try await users.find(id)?.name
  }
}
```

## Custom query methods

A repository's own methods use the same three tools as any other database code, without leaving the repository.

**The DSL, from `all()`.** The query is already bound:

```swift
@Repository(UserFile.self)
final class UserFileRepository: WritableIdentifiedRepository {
  func large(minSize: Int) async throws -> [UserFile] {
    try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
  }

  func paths(of user: User.ID) async throws -> [String] {
    try await all()
      .join(File.self) { $0.fileID == $1.id }
      .where { userFile, _ in userFile.userID == user }
      .select { $1.path }
      .fetch()
  }

  func observeLarge(minSize: Int) -> ValueObservation<[UserFile]> {
    observe(all().where { $0.size >= minSize })
  }
}
```

The type-checker budget of <doc:QueryingData> applies to these closures as to any query: at most five comparisons written with operators in one closure, and the named comparisons (`eq`, `lt`, …) for a longer predicate.

**Raw SQL, through `database`.** Interpolate the entity's generated metadata and decode with ``Database/fetch(_:as:)->[R]``:

```swift
@Repository(UserFile.self)
final class UserFileRepository {
  func sizesByUser() async throws -> [(User.ID, Int)] {
    try await database.fetch(
      """
      SELECT "user_id", SUM("size") FROM \(UserFile.tableName, mode: .raw)
      GROUP BY "user_id" ORDER BY "user_id"
      """,
      as: (User.ID, Int).self
    )
  }
}
```

**Transactions, through `database`.** Wrap work of several statements in `database.write { }` or `database.read { }`:

```swift
@Repository(UserFile.self)
final class UserFileRepository: WritableIdentifiedRepository {
  func attach(_ attribute: Attributes.Draft, to file: UserFile.ID) async throws -> Attributes {
    try await database.write { db in
      guard try await db.exists(UserFile.self, id: file) else {
        throw LoomORMError.notFound(entity: UserFile.tableName, id: String(describing: file))
      }
      return try await db.insert(attribute)
    }
  }
}
```

A transaction follows the task, not the object. Inside the body, calls on `db`, calls on `self` (`try await self.find(id)`) and calls on another repository of the same database all join the transaction: a `find` there sees the rows the body has written and not yet committed. A custom method that opens `database.write { }` and is itself called inside an outer `write { }` runs as a savepoint. Do not await an observation inside a transaction body.

A method may return rows of another entity, as `attach` does. Repositories are best organised by aggregate, not by table: `UserFileRepository` owns the attributes of its files. Writes to child rows are explicit methods on the parent's repository or on a repository of their own; nothing cascades through Swift (foreign keys cascade in SQLite where they are declared to).

## Concurrency

A repository can be used from any actor.

- The `async` methods are nonisolated and hop to `DatabaseActor` inside the forwarded call, so a call from `@MainActor` code is one `await`. Two concurrent calls on one repository are serialised there like any other database work.
- `all()`, `observeAll()` and the `observe` methods are synchronous: they build a value and do no database work.
- `live(_:)` and `live(ids:)` are `@MainActor`, because ``Live`` objects are.
- The closure-form `update` runs on the caller's actor until its patch is built, so the closure can read actor-isolated state:

```swift
@MainActor
final class EditorModel {
  let files: UserFileRepository
  var editedSize = 0

  init(files: UserFileRepository) {
    self.files = files
  }

  func save(_ id: UserFile.ID) async throws {
    _ = try await files.update(id) { $0.size = .set(self.editedSize) }
  }
}
```

- The `ids` parameters of `find(ids:)`, `live(ids:)` and `delete(ids:)` are `some Collection<Entity.ID> & Sendable`, because the collection crosses to `DatabaseActor`. Arrays, array slices and sets of ids qualify.

After the database is closed, every repository call that reaches it throws LoomCore's `LoomError.core(.databaseClosed)`. Calls that issue no statement return as before (`find(ids: [])`, and `all()`, which only builds a query). An observation is the exception to the error: it ends normally, without a value and without throwing, whether it was running when the database closed or was started afterwards.

## Injecting repositories

Construct a repository with `init(database:)` wherever a database is at hand. In SwiftUI the database usually comes from the environment, which holds a `Database?` that is `nil` until one is injected (<doc:DatabaseAndConfiguration>):

```swift
import SwiftUI

struct FileCount: View {
  @Environment(\.loomDatabase) private var database
  @State private var count: Int?

  var body: some View {
    Text(count.map { "\($0) files" } ?? "…")
      .task(id: database.map(ObjectIdentifier.init)) {
        guard let database else { return }
        count = try? await UserFileRepository(database: database).count()
      }
  }
}
```

## Testing

A repository is tested against a real, in-memory database; no mocking layer is provided or needed. `Database.openInMemory(configuration:)` with the application's migrator yields a fully migrated database that holds only what the migrator's seed writes:

```swift
func makeDatabase() async throws -> Database {
  var configuration = DatabaseConfiguration()
  configuration.migrator = Migrator(
    migrations: [],
    schema: Schema(tables: [User.self, File.self, UserFile.self, Attributes.self], views: [CustomerEvent.self])
  )
  return try await Database.openInMemory(configuration: configuration)
}

func largeReturnsDescendingSizes() async throws {
  let db = try await makeDatabase()
  let files = UserFileRepository(database: db)

  let user = try await db.insert(User.Draft(name: "Ada"))
  let file = try await db.insert(File.Draft(path: "/tmp/a.txt"))
  _ = try await files.insert(contentsOf: [10, 3000, 2000].map {
    UserFile.Draft(userID: user.id, fileID: file.id, size: $0, count: 1)
  })

  let large = try await files.large(minSize: 1024)
  precondition(large.map(\.size) == [3000, 2000])
}
```

Use the migrator the application ships, not a schema built for the test, so that the test runs against the tables the application will have (<doc:SchemaAndMigrations>, <doc:TestingMigrations>).

``Repository`` itself is not designed as a seam for code that must not touch SQLite. For that, define a protocol with the methods the code needs and conform the repository to it:

```swift
protocol LargeFiles: Sendable {
  func large(minSize: Int) async throws -> [UserFile]
}

extension UserFileRepository: LargeFiles {}
```

## Limitations

Repositories do not derive queries from method names, have no generic base class, and support `Record` types only: for rows of an ad-hoc type, call ``Database/fetch(_:as:)->[R]`` directly.

Two shapes need a declaration the macro cannot write for you:

**A `private` repository nested in another type must state `: Repository` itself.** The conformance the macro adds is an extension at file scope, which cannot name a `private` nested type ("'Files' is inaccessible due to 'private' protection level"). A capability protocol in the inheritance clause does not help, because the macro is still asked for the ``Repository`` conformance. Stating ``Repository`` in the inheritance clause does: the macro then adds no extension.

```swift
enum Scope {
  @Repository(File.self)
  private struct Files: Repository {}

  static func count(on database: Database) async throws -> Int {
    try await Files(database: database).count()
  }
}
```

A `private` repository at file scope needs nothing extra.

**A module that declares its own type named `Database` declares the two members itself.** The generated `database` property and `init(database:)` are written with the plain name `Database`, which in such a module means the module's type. Declare both with the library's type, and the macro leaves them alone:

<!-- doc-check: skip -->
```swift
@Repository(Paper.self)
struct PaperRepository: Loom.WritableIdentifiedRepository {
  let database: LoomCore.Database

  init(database: LoomCore.Database) {
    self.database = database
  }
}
```

The conformance is not affected by a type of the module named `Repository`: the macro writes it as `Loom.Repository`.
