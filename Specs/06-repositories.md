# 06 — Repositories

## 1. Purpose

A repository is a `Sendable` object that owns a `Database` reference and exposes the operations of one entity type as methods, plus whatever custom queries the author adds. This spec defines the `Repository` protocol, the capability extensions that give it CRUD and observation for free, the named capability protocols an author may adopt, and the `@Repository(T.self)` macro that removes the boilerplate the RelationalSwift demo app wrote by hand.

## 2. Requirements

1. MUST: `@Repository(T.self)` on a `final class` or `struct` adds `typealias Entity = T`, `let database: Database`, `init(database:)` and conformance to `Repository`, and nothing else.
2. MUST: a repository gains exactly the methods its entity supports: read and observation for every `Record`; by-key reads, by-key observation and live objects for `Identified` (tables and views with a declared key, `02-identifiers.md` §6.13); inserts and `deleteAll()` for `TableRecord`; updates, upserts and deletes by key for `IdentifiedTableRecord`.
3. MUST: every repository method delegates to the `Database` methods of specs 03, 04, 05, 07 and 08 with identical semantics; repositories introduce no second query language.
4. MUST: the named protocols `IdentifiedRepository`, `WritableRepository`, `WritableIdentifiedRepository` and `ObservableRepository` exist, have no requirements of their own, and carry `where Entity:` constraints so adopting one is checked by the compiler. Each declares `Entity` as its primary associated type, so `some WritableIdentifiedRepository<UserFile>` and `any IdentifiedRepository<User>` are valid types.
5. MUST: custom methods can use the DSL (`all()`), raw statements (`database.fetch(_:as:)`) and transactions (`database.write {}`) without leaving the repository.
6. MUST: a repository is usable from any actor; its methods are `async` and hop to `DatabaseActor` internally. The closure of the closure-form `update` runs in the caller's isolation (`04-writes.md` Requirement 19). Collections of keys passed to a repository are `Sendable`, because they cross to `DatabaseActor`.
7. SHOULD: repositories are injectable by initializer and testable against `Database.openInMemory(configuration:)` with no mocking layer.
8. MUST NOT: derive queries from method names (Spring Data style) or provide a generic class hierarchy.

## 3. Public API

### 3.1 The protocol

```swift
import LoomCore

/// An object that performs operations on one entity type against one database.
///
/// Conform with `@Repository(T.self)`. Capabilities are added by the constrained extensions
/// below, so a repository for a view has no `insert`, and a repository for a table without a
/// primary key has no `find`.
public protocol Repository<Entity>: Sendable {
  associatedtype Entity: Record
  var database: Database { get }
}
```

### 3.2 Capabilities for every record

```swift
extension Repository {
  /// A query over every row, bound to `database`. The starting point for custom queries.
  public func all() -> Query<Entity, Entity> { database.from(Entity.self) }

  /// Every row, relationships loaded. Equivalent to `all().fetch()`.
  public func fetchAll() async throws -> [Entity]

  /// The number of rows in the table or view. Equivalent to `all().fetchCount()`, which for a
  /// query without clauses is `SELECT COUNT(*) FROM "t"` (`03-query-dsl.md` §6.2 rule 10).
  public func count() async throws -> Int

  /// Observes `all()`, suppressing emissions equal to the last one. See `07-observation.md`.
  public func observeAll() -> ValueObservation<[Entity]>

  /// Observes a query over `Entity`, delivering every refetch. The query is executed on
  /// `database` regardless of its own binding. Any query whose `From` is `Entity` is accepted,
  /// joined or projected: `QueryProtocol` is what the query types share
  /// (`03-query-dsl.md` §3.1).
  public func observe<Row>(
    _ query: some QueryProtocol<Entity, Row>
  ) -> ValueObservation<[Row]>

  /// Observes a query over `Entity`, suppressing emissions whose rows equal the last delivered
  /// rows. Chosen by the compiler whenever `Row` is `Equatable` (`07-observation.md` §3.3).
  public func observe<Row: Equatable>(
    _ query: some QueryProtocol<Entity, Row>
  ) -> ValueObservation<[Row]>
}
```

Which overload a call gets follows from the query's row type, also when the query is written inline as one expression:

| Call | Row type | Overload |
|---|---|---|
| `observe(all().where { $0.size > 0 })` | `UserFile` | deduplicating |
| `observe(all().select(\.size))` | `Int` | deduplicating |
| `observe(all().join(File.self) { $0.fileID == $1.id }.select { $1.path })` | `String` | deduplicating |
| `observe(all().select(\.size, \.count))` | `(Int, Int)` | plain: tuples are not `Equatable`; use `removingDuplicates(by:)` (`07` §3.3) |

### 3.3 Capabilities for identified records

```swift
extension Repository where Entity: Identified {
  /// The row with `id`, relationships loaded, or `nil`.
  public func find(_ id: Entity.ID) async throws -> Entity?

  /// The row with `id`; throws `LoomORMError.notFound` when absent.
  public func require(_ id: Entity.ID) async throws -> Entity

  /// Whether a row with `id` exists. Runs `existsByIDSQL`.
  public func exists(_ id: Entity.ID) async throws -> Bool

  /// Rows for `ids` in input order, missing ids skipped. See `02-identifiers.md` §6.7.
  public func find(ids: some Collection<Entity.ID> & Sendable) async throws -> [Entity]

  /// Observes one row by key; emits `nil` while no row has it. Row-precise where the key is the
  /// rowid and no relationship of the entity reads the entity's own table; table-level
  /// otherwise. See `07-observation.md` §6.9.
  public func observe(_ id: Entity.ID) -> ValueObservation<Entity?>

  /// A live object for `id`, or `nil` when no row exists. See `08-live-objects.md`.
  @MainActor
  public func live(_ id: Entity.ID) async throws -> Live<Entity>?

  /// Live objects for `ids`, in input order, missing rows skipped.
  @MainActor
  public func live(ids: some Collection<Entity.ID> & Sendable) async throws -> [Live<Entity>]
}
```

The `ids` parameters here and in §3.5 are `some Collection<Entity.ID> & Sendable`, the type the `Database` methods take (`02` §3, `04` §3.2, `08` §3), so the argument is forwarded as it is, without a copy. `Array`, `ArraySlice` and `Set` of keys qualify, because every `EntityIdentifier` is `Sendable`.

`Identified` covers tables and views with a declared key. A repository for such a view has `find`, `require`, `exists`, `find(ids:)`, `observe(_:)`, `live(_:)` and `live(ids:)`, and none of the write methods below.

### 3.4 Capabilities for table records

```swift
extension Repository where Entity: TableRecord {
  /// Inserts a draft and returns the inserted row (`04-writes.md` §6.1 rule 6).
  public func insert(_ draft: Entity.Draft) async throws -> Entity

  /// Inserts a full row (explicit key) and returns the inserted row.
  public func insert(_ row: Entity) async throws -> Entity

  /// Inserts every draft in one immediate transaction.
  public func insert(contentsOf drafts: [Entity.Draft]) async throws -> [Entity]

  /// `INSERT … ON CONFLICT DO NOTHING`; returns `nil` when a row with the same key or unique
  /// value exists. Every other constraint failure throws.
  public func insertIfAbsent(_ draft: Entity.Draft) async throws -> Entity?

  /// Deletes every row. Equivalent to `all().delete(allRows: true)`.
  public func deleteAll() async throws -> Int
}
```

### 3.5 Capabilities for identified table records

```swift
extension Repository where Entity: IdentifiedTableRecord {
  /// Full-row update by key. Throws `.notFound` or `.staleEntity`.
  public func update(_ row: Entity) async throws -> Entity

  /// Partial update by key.
  public func update(_ id: Entity.ID, _ patch: Entity.Patch, expectedVersion: Int? = nil) async throws -> Entity

  /// Partial update by key, building the patch in place. `build` runs in the caller's isolation
  /// before any database work, so it may read actor-isolated and non-`Sendable` state; callers
  /// never write `isolation:` (`04-writes.md` §3.2, §6.13).
  public func update(
    _ id: Entity.ID,
    expectedVersion: Int? = nil,
    isolation: isolated (any Actor)? = #isolation,
    _ build: (inout Entity.Patch) -> Void
  ) async throws -> Entity

  /// Insert or update on primary-key conflict.
  public func upsert(_ row: Entity) async throws -> Entity

  /// Alias of `upsert`.
  public func save(_ row: Entity) async throws -> Entity

  /// Deletes the row with `id`; `true` when a row was deleted.
  public func delete(_ id: Entity.ID) async throws -> Bool

  /// Deletes `row` by its key.
  public func delete(_ row: Entity) async throws -> Bool

  /// Deletes every row whose key is in `ids`; returns the count.
  public func delete(ids: some Collection<Entity.ID> & Sendable) async throws -> Int
}
```

Updates and deletes are constrained to `IdentifiedTableRecord`, not `Identified`, because a view may be `Identified` (`02-identifiers.md` §6.13) but cannot be written (`04-writes.md` §3.1).

### 3.6 Named capability protocols

```swift
/// A repository whose entity has a primary key. No requirements beyond `Repository`.
public protocol IdentifiedRepository<Entity>: Repository where Entity: Identified {}

/// A repository whose entity is a table (insertable).
public protocol WritableRepository<Entity>: Repository where Entity: TableRecord {}

/// A repository whose entity is a table with a primary key (fully writable).
public protocol WritableIdentifiedRepository<Entity>: IdentifiedRepository, WritableRepository
  where Entity: IdentifiedTableRecord {}

/// Documentation grouping for the observation and live-object methods. Every `Repository`
/// qualifies; adopting it states intent.
public protocol ObservableRepository<Entity>: Repository {}
```

Each protocol names `Entity` as its primary associated type. A refining protocol does not inherit the primary associated types of the protocol it refines, so the `<Entity>` is written on every one of them; without it `some WritableIdentifiedRepository<UserFile>` is rejected ("protocol 'WritableIdentifiedRepository' does not have primary associated types that can be constrained").

An author adopts them in the declaration:

```swift
@Repository(UserFile.self)
final class UserFileRepository: WritableIdentifiedRepository { … }
```

The compiler checks `UserFile: IdentifiedTableRecord`; a view repository declared `WritableRepository` fails to compile with "type 'CustomerEvent' does not conform to protocol 'TableRecord'". Call sites can then depend on `some WritableIdentifiedRepository<UserFile>` or `any IdentifiedRepository<User>`.

### 3.7 The macro

```swift
/// Makes a class or struct a repository for `entity`.
///
/// Adds `typealias Entity`, `let database: Database`, `init(database:)` and the `Repository`
/// conformance. Capability protocols are not added; list them in the inheritance clause.
@attached(member, names: named(Entity), named(database), named(init))
@attached(extension, conformances: Repository)
public macro Repository<T: Record>(_ entity: T.Type) = #externalMacro(module: "LoomMacros", type: "RepositoryMacro")
```

## 4. Macro expansion

Input:

```swift
@Repository(UserFile.self)
final class UserFileRepository: WritableIdentifiedRepository {
  func large(minSize: Int) async throws -> [UserFile] {
    try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
  }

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

Expansion:

```swift
final class UserFileRepository: WritableIdentifiedRepository {
  func large(minSize: Int) async throws -> [UserFile] { … }
  func attach(_ attribute: Attributes.Draft, to file: UserFile.ID) async throws -> Attributes { … }

  typealias Entity = UserFile
  let database: Database
  init(database: Database) {
    self.database = database
  }
}

extension UserFileRepository: Loom.Repository {}
```

Rules:

1. The access level of the type propagates to `Entity`, `database` and `init(database:)`. For a `private` or `fileprivate` type the members get no modifier, as in `01-models-and-macros.md` §6.4.
2. If the type already declares `database` or `init(database:)`, the macro skips generating that member and emits a note (`'database' is declared by the type; @Repository did not generate it`). The user's `database` must have the type `Database` exactly. With any other type, `Database?` included, the conformance the macro adds fails ("type 'UserFileRepository' does not conform to protocol 'Repository'"). In a class it must also be `let`, by rule 6 ("stored property 'database' of 'Sendable'-conforming class 'UserFileRepository' is mutable"). A struct may declare it `var`: the protocol asks for a getter only, and a struct with a `var` of a `Sendable` type is `Sendable`.
3. `@Repository` on a non-final class is an error: `@Repository requires 'final' (repositories are Sendable and must not be subclassed)`.
4. `@Repository` on an `actor` is an error: `repositories must be a final class or a struct; database work already runs on DatabaseActor`.
5. `@Repository` on an `enum` or `protocol` is an error.
6. The type must be `Sendable`, and the conformance the macro adds is what says so: `Repository` refines `Sendable`, so `extension UserFileRepository: Loom.Repository {}` declares the type `Sendable` and the compiler checks its stored properties. The macro writes no separate `Sendable` conformance and the author writes none either. The check passes for a struct, or a `final class`, whose stored properties are all `let` and of `Sendable` type. It fails for a class with a `var` stored property ("stored property 'cache' of 'Sendable'-conforming class 'UserFileRepository' is mutable") and would fail for a non-final class ("non-final class 'UserFileRepository' cannot conform to the 'Sendable' protocol"), which rule 3 reports first with its own message. A repository that needs mutable state declares `@unchecked Sendable` in its inheritance clause and guards that state itself, with a lock for example.

A struct repository expands the same way with `let database` and a memberwise-compatible `init`.

## 5. Generated SQL

None beyond the statements of the delegated operations. `count()` renders `SELECT COUNT(*) FROM "user_file"`, the short form of `fetchCount()` (`03` §6.2 rule 10); `deleteAll()` renders `DELETE FROM "user_file"` (`03` §6.4).

## 6. Semantics and edge cases

### 6.1 Delegation

| Repository method | Delegates to |
|---|---|
| `all()` | `database.from(Entity.self)` (`03`) |
| `fetchAll()` | `all().fetch()` |
| `count()` | `all().fetchCount()` (`03` §3.5, `03` §6.2 rule 10) |
| `find`, `require`, `exists`, `find(ids:)` | `database.find/require/exists` (`04` §3.2, `02` §6.7); `ids` is passed through unchanged |
| `insert…`, `update…`, `upsert`, `save`, `delete…` | the same-named `Database` methods (`04` §3.2). The closure-form `update` builds the patch itself, in the caller's isolation, and delegates to `database.update(id, patch, expectedVersion:)` |
| `deleteAll()` | `all().delete(allRows: true)` (`03` §3.5, §6.4) |
| `observeAll()`, `observe(query)` | `query.observe(on: database)` (`07` §3.3); each `observe(query)` overload calls the `QueryProtocol.observe` overload with the same constraint |
| `observe(id)` | `database.observe(Entity.self, id: id)` (`07` §3.3, §6.9) |
| `live(id)`, `live(ids:)` | `database.live(Entity.self, id: id)`, `database.live(Entity.self, ids: ids)` (`08` §3) |

`observe(_ query:)` always executes on `database`, even when the query was built on another database; this keeps a repository's observations on its own connection.

The two row forms of `08` §3, `live(_ row:)` and `live(_ rows:)`, have no repository forward. They take rows the caller already holds and need no entity type from the repository; call them on `database`: `try await repository.database.live(row)`.

### 6.2 Custom queries

1. Start from `all()` for DSL queries; the query is already bound. The type-checking budget of `03` §6.5 holds for the closures of custom methods as for any query: at most five comparisons written with operators in one closure, and the named comparisons (`eq`, `lt`, …, `03` §3.6) for a longer predicate.
2. Use `database.fetch(_:as:)` for raw SQL, interpolating `Entity.selectList` and `Entity.columns` (`03` §3.7).
3. Wrap multi-statement work in `database.write { db in … }` or `database.read { db in … }`. `db` is `database`; a transaction scope follows the task, so repository methods called from the body (`self.find(id)`, another repository's `insert`) join the same transaction exactly like calls on `db`. Do not await an observation inside the body (`07-observation.md` §6.6 rule 29).
4. A repository method that returns rows of another entity (`attach` above returns `Attributes`) is fine; repositories are organised by aggregate root, not by table.

### 6.3 Composition

5. One repository per aggregate root is the recommended shape (`UserFileRepository` owns `attributes`). Child writes are explicit methods on the parent's repository or on the child's own repository; nothing cascades through Swift (foreign keys cascade in SQLite when declared).
6. Repositories do not hold caches. The identity map for live objects lives on the `Database` (`08`), so two repositories for the same entity share it.

### 6.4 Injection and lifetime

7. Construct with `init(database:)`. In SwiftUI, build repositories from `Environment(\.loomDatabase)` in the owning view model or inject them through a custom environment key. The environment value is a `Database?` and is `nil` until a database is injected (`10` §3).
8. A repository holds a strong reference to `Database`. Repositories are cheap; create them where needed rather than sharing singletons.
9. After `close()`, every repository call that reaches the database throws `LoomError.core(.databaseClosed)`, `live(_:)` and `live(ids:)` included (`08` §6.1 rule 5). A call that issues no statement returns as before: `find(ids: [])` and `delete(ids: [])` (`02` §6.7 rule 1). The synchronous members do no database work and do not throw: `all()` returns a query, which throws when it is executed. Observation is the exception to the error: an observation ends normally, with `next()` returning `nil` and nothing thrown, both when it was running as the database closed (`07` §6.5 rule 25) and when `observeAll()` or `observe(…)` is called on a repository whose database is already closed (`07` §6.5 rule 26). Live objects obtained earlier keep their last value (`08` §6.2 rule 9).

### 6.5 Testing

10. `let db = try await Database.openInMemory(configuration: config)` with the app's migrator in `config` yields a fully migrated database that holds only what the migrator's `seed` writes (`09` §6.9); `UserFileRepository(database: db)` is the unit under test. No mocking layer is provided or needed.
11. For code that must not touch SQLite, depend on a protocol you define (`protocol UserFiles { func large(minSize: Int) async throws -> [UserFile] }`) and conform the repository to it; `Repository` itself is not designed as a test seam.

### 6.6 Concurrency

12. Methods are nonisolated and `async`; each hops to `DatabaseActor` inside the delegated call, so a call from `MainActor` code is one `await`. Three kinds of members differ: `all()`, `observeAll()` and the `observe` methods are synchronous and build values; `live(_:)` and `live(ids:)` are `@MainActor`; the closure-form `update` runs on the caller's actor until its patch is built.
13. Two concurrent calls on one repository serialise on `DatabaseActor` like any other database work.
14. `find(ids:)`, `live(ids:)` and `delete(ids:)` require a `Sendable` collection because the method runs outside `DatabaseActor` (nonisolated, or on `MainActor` for `live(ids:)`) and hands the collection to a `DatabaseActor`-isolated method. With a plain `some Collection<Entity.ID>` the forwarding call is rejected ("sending 'ids' risks causing data races"). The repository does not copy the collection into an array to get around that; the requirement is stated in the signature instead, where the `Database` methods state it too.

## 7. Safety defaults

- `deleteAll()` is the only predicate-less bulk delete and is named for it; `all().delete()` without `allRows: true` throws (`03` §6.4).
- Repositories cannot be subclassed and must be `Sendable`.
- The macro never adds capability protocols the entity may not support.

## 8. Errors

Repositories add no error cases. Each method throws what its delegate throws (`02` §8, `03` §8, `04` §8, `07` §8, `08` §8).

Macro diagnostics: errors for a non-final class, an actor, an enum and a protocol (§4 rules 3 to 5), and a note when the type declares `database` or `init(database:)` itself (§4 rule 2). A user-declared `database` of another type is not a macro diagnostic; the compiler reports it at the conformance, and a `var database` in a class at the property (§4 rule 2).

## 9. Interaction with other specs

- `01-models-and-macros.md`: entity protocols that gate the capability extensions.
- `02-identifiers.md`: `find(ids:)` behaviour (§6.7); keys on views (§6.13).
- `03-query-dsl.md`: `all()`; `QueryProtocol`, through which `observe(_:)` accepts a query of any shape (§3.1); `fetchCount()` behind `count()` (§6.2 rule 10); bulk delete (§6.4); the budget for predicates in custom queries and the named comparisons (§6.5, §3.6).
- `04-writes.md`: every write method, `expectedVersion`, `IdentifiedTableRecord` (§3.1), the caller-isolated patch closure (§6.13).
- `07-observation.md`: `observeAll`, `observe(query)`, `observe(id)`.
- `08-live-objects.md`: `live(id)`, `live(ids:)`; the row forms stay on `Database` (§6.1).
- `09-schema-and-migrations.md`: the migrator and its `seed`, which decide what a test database holds (§6.5 rule 10).
- `10-database-and-configuration.md`: `read`/`write`, `close()`, SwiftUI environment.

## 10. Prior art and rationale

- **Spring Data JPA** `JpaRepository<T, ID>`: the idea of CRUD by conformance. Rejected: derived query method names (`findByEmailAndLastname`), which a macro cannot type-check, and the interface-per-capability hierarchy as the *only* way to get methods (Loom uses constrained extensions, so the methods exist without naming the capability).
- **Room** `@Dao`: compile-time checked `@Query` strings are not reproducible without linking SQLite in the macro plugin; Loom's custom methods use the DSL.
- **Ecto** `Repo`: a single repository module plus composable queries; Loom's `all()` plus `Query` is the same shape per entity.
- **EF Core** `DbSet<T>` and **TypeORM** `Repository<T>`: generic repository objects per entity type. Loom keeps the per-entity object but generates it from a user type so custom methods live next to the generated ones.
- **GRDB** recommends an app-level "AppDatabase" façade; repositories are that façade split per aggregate.
- **RelationalSwift-ContactsDemo** (`Demo/Repositories/ContactRepository.swift`): every repository there was a protocol plus a class holding `db`, with `@DatabaseActor` methods wrapping `from(T.self).where { … }.select()`, `insert`, `update` and `delete(from:byKey:)`. The `@Repository` macro generates the holder and the CRUD; only `ContactPropertyRepository.properties(of:)`-style custom queries remain user code. The demo's services also reloaded lists by hand after every write; `observeAll()` replaces that.

## 11. Test plan

- `RepositoryMacroTests`: expansion for `final class`, `struct`, with and without user-declared `database` (a `let` in a class, a `var` in a struct); `public` propagation; no modifier for a `private` type; diagnostics for non-final class, actor, enum. A `final class` with a `var` stored property declared `@unchecked Sendable` expands and compiles.
- `RepositoryTests` (in-memory, migrated running example):
  - `UserFileRepository`: `fetchAll` loads relationships; `find`/`require`/`exists`; `insert`/`update`/`upsert`/`delete` round-trips; `count()` equals `fetchAll().count` and executes `SELECT COUNT(*) FROM "user_file"` (the list of `recordingExecutedSQL` is that one statement: `fetchCount` opens no transaction, `10-database-and-configuration.md` §6.5); `deleteAll`.
  - `CustomerEventRepository` (view without key): `fetchAll`, `count`, `observeAll` compile and run.
  - `FileUsageRepository` (view with a key, `02` §4.6): `find`, `require`, `exists`, `observe(id)`, `live(id)` work.
  - `MembershipRepository` (composite key): `find(ids:)`, `delete(ids:)`.
  - `find(ids:)` and `delete(ids:)` called with an `Array`, an `ArraySlice` and a `Set` of keys, from a nonisolated function and from a `@MainActor` function, compile under Swift 6 mode and return what the `Database` methods return for the same keys.
  - Named protocols as types: a function taking `some WritableIdentifiedRepository<UserFile>` calls `insert`, `update` and `find` on its argument; a property typed `any IdentifiedRepository<User>` calls `find`; a function generic over `R: ObservableRepository<UserFile>` calls `observeAll`.
  - Closure-form `update` called from a `@MainActor` type reads `self` state inside the closure; called from a nonisolated function it captures a non-`Sendable` local.
  - A custom method using `database.write`, called inside an outer `write`, opens a savepoint and no second transaction. The list of `recordingExecutedSQL` around the outer call holds LoomCore's own statements with their exact texts (`12` §3.15): one `BEGIN IMMEDIATE TRANSACTION`, then one statement with the prefix `SAVEPOINT ` and the `RELEASE SAVEPOINT ` of the same name, then one `COMMIT TRANSACTION`, and no other statement that begins with `BEGIN`. The savepoint is matched by its prefix because its name is LoomCore's. `self.find` inside `database.write` sees the uncommitted row.
  - After `close()` (§6.4 rule 9): `find`, `count`, `insert`, `live(id)` and `all().fetch()` throw `LoomError.core(.databaseClosed)`; `find(ids: [])` returns `[]`; `all()`, `observeAll()` and `observe(id)` return without throwing; an observation started before `close()` and one started after it both end with `next()` returning `nil`, and neither throws.
- `RepositoryObservationTests`: `observeAll` emits after `insert`; `observe(id)` emits `nil` after `delete`; `observe(query)` with `Equatable` rows suppresses an unchanged refetch and with tuple rows does not. The four calls of the §3.2 table, each written inline as one expression, behave as the table says (a write that leaves the selected values unchanged delivers nothing for the first three and one emission for the fourth).
- `CompileFailTests` (`03-query-dsl.md` §11): `insert` on a view repository; `update` and `delete` on a keyed-view repository; `find` on a repository whose entity has no key; `WritableIdentifiedRepository` adopted for `CustomerEvent`; `@Repository` on a `final class` with a `var` stored property and no `@unchecked Sendable`; a user-declared `database` of type `Database?`; a user-declared `var database` in a class; `observe(_:)` given a query over another entity (a `User` repository observing `UserFile.all()`).

## 12. Open questions

1. **Should the macro accept `@Repository(UserFile.self, conformances: .writableIdentified)` to add the named protocol?** Proposed default: no; the inheritance clause is one token and is checked by the compiler. Revisit if users ask.
2. **`observe(_ query:)` ignoring the query's own binding.** Proposed default: keep (repository owns the connection); document.
3. **Should repositories expose `database` publicly?** Proposed default: yes (`let database`), because custom methods need it and hiding it would require a second API surface.
4. **Repositories for ad-hoc `RowDecodable` rows** (no `Record`). Proposed default: not supported; use `Database.fetch(_:as:)` directly.
5. **`ObservableRepository`.** It has no requirement and every repository qualifies, so adopting it documents intent and nothing else. Proposed default: keep it for symmetry with the other named protocols; drop it if it confuses more than it documents.
