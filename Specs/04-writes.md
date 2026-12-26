# 04 — Writes

## 1. Purpose

This spec defines how rows get into, change in, and leave a table: the generated `Draft` (insert type) and `Patch` (partial-update type), `Field<T>` (which keeps "leave the column alone" apart from "set it", `NULL` included), the `IdentifiedTableRecord` protocol that carries the keyed write statements, and every write entry point on `Database` — `insert`, `insertIfAbsent`, `update` (full row and patch), `upsert`/`save`, `delete`, plus the by-key reads `find`, `require` and `exists` that the write paths depend on. It fixes the statement each call executes, why every row write is a `… RETURNING` statement run through `query`, how an empty result is classified as `.notFound` or `.staleEntity`, how `@Column(version: true)` turns a full-row update into an optimistic lock, which conflict policies exist and which are refused, and when a call opens a transaction.

## 2. Requirements

1. MUST: every row write executes one macro-generated or deterministically rendered statement with a `RETURNING` clause through `Database.query`, never through `exec`. Inserts, updates and upserts return `<selectList>` and decode the row with the type's `read(from:startingAt:)`; The exception is the deletes (`delete(_:id:)`, `delete(row)`, `delete(_:ids:)`), which have no row to return: they execute their statement without `RETURNING` through `execReturningChangeCount` and read the change count (§6.8 rules 1 and 3).
2. MUST: `insert(_ draft:)` returns the inserted row as its `RETURNING` clause reports it, including database-assigned rowid keys and `DEFAULT`-filled columns. That is the row as the statement wrote it; what an `AFTER` trigger does to the row afterwards is not in it (§6.1 rule 6).
3. MUST: `Draft` contains every column that is neither `insert: false` nor the version column, in declaration order, with `Draft.id` shaped as `02-identifiers.md` §4.1 prescribes and defaults from `@Column(default:)` and from initial values (`01-models-and-macros.md` §6.1 rule 3).
4. MUST: `Patch` contains one `Field<Value>` per column that is neither a primary-key column, nor `update: false`, nor the version column, in declaration order, and `assignments` lists only `.set` fields in that order.
5. MUST: `Field<T>` does not conform to `ExpressibleByNilLiteral`; `.unset` and `.set(nil)` are always spelled out.
6. MUST: `update(_ row:)` throws `LoomORMError.notFound` when no row has the key and `LoomORMError.staleEntity` when the row exists but its version column differs from `row`'s.
7. MUST: for a type with `@Column(version: true)`, `insertSQL` and `upsertSQL` store `0` for new rows, `updateSQL` renders `SET …, "v" = "t"."v" + 1 … WHERE <pk> AND "t"."v" = ?` (`t` is the table), and the returned entity carries the incremented version.
8. MUST: `update(_ id:_ patch:expectedVersion:)` bumps the version column unconditionally and adds `AND "t"."v" = ?` only when `expectedVersion` is non-nil.
9. MUST: the default conflict policy is SQLite's `ABORT`: a constraint failure throws the mapped `LoomORMError` (`11-errors.md` §6.1) and leaves no partial change.
10. MUST: `insertIfAbsent` uses `INSERT … ON CONFLICT DO NOTHING RETURNING` and returns `nil` when a `UNIQUE` or `PRIMARY KEY` conflict skipped the insert; every other constraint failure throws. `upsert` uses `ON CONFLICT (<pk>) DO UPDATE`, or `ON CONFLICT (<pk>) DO NOTHING` for a type that has nothing to set on conflict (§6.7 rule 4). `OR IGNORE` and `OR REPLACE` are never generated.
11. MUST: `insert(contentsOf:)` runs every insert inside one immediate transaction (`write {}`), one cached statement per draft, and returns rows in input order; an empty array returns `[]` without opening a transaction.
12. MUST: `insert(_ row:)` binds the row's key exactly as given, including integer rowid keys; a duplicate raises `uniqueViolation`.
13. MUST: no write entry point reads or writes relationship properties; rows returned from writes have relationship properties at their empty defaults.
14. MUST: every statement of every entry point runs inside `db.cached {}`; generated SQL is a `static let` so its text — the cache key — is stable for the process lifetime.
15. MUST: a `.sql` column default renders `COALESCE(?, <sql>)` in the `VALUES` list, so one static `INSERT` serves drafts with and without a value. `nil` means "use the default" only where a row is created; every update path, the conflict branch of `upsert` included, MUST write the bound value, `NULL` included.
16. MUST: constraint failures raised by any entry point are mapped with `LoomORMError.constraintError(from:table: T.tableName)`; every other error propagates unchanged.
17. SHOULD: single-statement writes run in autocommit mode and open no transaction of their own; callers group writes with `db.write {}` (`10-database-and-configuration.md` §6.4).
18. SHOULD: the number of distinct patch statements per table stays small enough for the 256-entry statement cache; assignment order is fixed by declaration order so the same set of fields always produces the same SQL text.
19. MUST: the closure that builds a patch runs in the caller's isolation, so it can read actor-isolated and non-`Sendable` state; only the finished patch crosses to `DatabaseActor`.
20. MUST: read-only entry points (`find`, `require`, `exists`) never open a savepoint; write entry points that span several statements (`insert(contentsOf:)`, multi-chunk `delete(ids:)`) are atomic and nest as savepoints.
21. MAY: `expectedVersion` be passed to the patch path to combine a partial update with an optimistic-lock check.
22. MUST: every generated statement is valid SQL for every table shape the macro accepts. For a type with no updatable column and no version column, `updateSQL` MUST be the text of `selectByIDSQL`; `update(_ row:)` MUST then return the stored row without writing, and MUST still throw `.notFound` for a missing key (§6.3 rule 7). The shapes for which no valid `INSERT` or upsert exists MUST be macro diagnostics and never reach run time: a table without an insertable column, `insert: false` on a primary-key column, and a table named `excluded` (`01-models-and-macros.md` §6.6).
23. MUST: when the statement of `insert(draft)`, `insert(row)`, a draft of `insert(contentsOf:)`, or an `upsert` / `save` of a type whose `upsertUpdatesOnConflict` is `true` (its `upsertSQL` renders `DO UPDATE`, §3.1) yields no `RETURNING` row, the method MUST throw `LoomORMError.unsupported`; it MUST NOT return a fabricated row and MUST NOT trap. Without triggers these statements always return a row; the one known cause of an empty result is a `BEFORE` trigger that executes `RAISE(IGNORE)` (§6.1 rule 7). `upsert` and `save` MUST take the form of their statement from `upsertUpdatesOnConflict` and from nothing else: not from the SQL text, and not from `updateSQL == selectByIDSQL` (§6.7 rule 4).
24. MUST: the key predicate and the version predicate of every by-key statement are table-qualified (`01-models-and-macros.md` §5 rule 1).
25. MUST: the documentation of the id-inferring `update` overload says which table it addresses when two tables share an id type, and a test pins it (§6.14).
26. MUST: an error thrown while the `RETURNING` row of a row write is decoded propagates unchanged. The statement has executed by then, so the method MUST NOT report it as a constraint failure or as a missing row, and the documentation of the row-write methods MUST say that this is the one error after which the row may have been written (§6.1 rule 8).

## 3. Public API

### 3.1 `Field` and `PatchProtocol`

```swift
import LoomCore

/// One column of a `Patch`: either left alone or set to a value.
///
/// `.unset` means "do not touch this column". `.set(value)` writes `value`; for an optional
/// column `.set(nil)` writes `NULL`. The two are different states, which is why `Field` does
/// *not* conform to `ExpressibleByNilLiteral`: if `patch.deletedAt = nil` compiled, it would have
/// to mean either "clear the column" or "leave it alone", and whichever one the library picked,
/// half of all call sites would silently do the wrong thing (the GORM zero-value pitfall, §10).
/// Both intents are spelled out instead:
///
/// ```swift
/// _ = try await db.update(entry.id) { patch in
///   patch.createdAt = .set(nil)   // writes NULL
///   patch.payload = .unset        // explicit no-op; same as not mentioning it
/// }
/// ```
public enum Field<Value: Sendable>: Sendable {
  /// The column is not part of the update.
  case unset
  /// The column is set to `value` (`NULL` when `value` is a `nil` optional).
  case set(Value)

  /// `true` for `.set`, including `.set(nil)`.
  public var isSet: Bool {
    if case .set = self { return true }
    return false
  }

  /// Applies `transform` to a set value; `.unset` stays `.unset`.
  public func map<U: Sendable>(_ transform: (Value) throws -> U) rethrows -> Field<U> {
    switch self {
    case .unset: return .unset
    case .set(let value): return .set(try transform(value))
    }
  }
}

extension Field: Equatable where Value: Equatable {}
extension Field: Hashable where Value: Hashable {}

/// The partial-update type `@Table` generates as `Patch`.
///
/// A patch is a value: build it with `init()` and assign `Field`s, or let
/// `Database.update(_:_:)` build one for you from a closure. `assignments` is what the ORM
/// renders into `UPDATE "t" SET <column> = ?, … WHERE <pk> RETURNING …`.
public protocol PatchProtocol: Sendable {
  /// The table record this patch updates.
  associatedtype OwningRecord: TableRecord

  /// An empty patch: every field `.unset`.
  init()

  /// `(quotedColumn, binder)` pairs for every `.set` field, in column declaration order.
  ///
  /// `column` is the double-quoted, unqualified SQL column name (`"user_id"`). `binder` binds the
  /// value already converted to its storage representation (`@Column(as:)`), so the renderer
  /// treats every pair the same way.
  var assignments: [(column: String, binder: Database.ManagedBinder)] { get }

  /// `true` when no field is set. Default implementation: `assignments.isEmpty`.
  var isEmpty: Bool { get }
}

extension PatchProtocol {
  public var isEmpty: Bool { assignments.isEmpty }
}

/// The insert type `@Table` generates as `Draft`.
///
/// Exists so that `db.insert(UserFile.Draft(…))` can infer the entity: Swift cannot infer `T`
/// from an argument typed `T.Draft`, but it can infer `D` from `D` and reach the table through
/// `D.OwningRecord`.
public protocol DraftProtocol: Sendable {
  /// The table record this draft inserts. `OwningRecord.Draft` is `Self`.
  associatedtype OwningRecord: TableRecord where OwningRecord.Draft == Self
}
```

`TableRecord` (`01-models-and-macros.md` §3.3) ties the two together: `associatedtype Draft: DraftProtocol where Draft.OwningRecord == Self` and `associatedtype Patch: PatchProtocol where Patch.OwningRecord == Self`.

```swift
/// A table record with a primary key: what `update`, `upsert` and `delete` operate on.
///
/// Generated by `@Table` for every table that declares a key (`02-identifiers.md` §4.1). A view
/// with a key is `Identified` but never `IdentifiedTableRecord`, which is why `deleteByIDSQL`
/// lives here and not on `Identified`.
public protocol IdentifiedTableRecord: TableRecord, Identified {
  /// Unquoted name of the `@Column(version: true)` column, or `nil`.
  static var versionColumn: String? { get }

  /// `UPDATE "t" SET <updatable columns>[, "v" = "t"."v" + 1] WHERE <pk>[ AND "t"."v" = ?] RETURNING <selectList>`,
  /// where `<pk>` is `primaryKeyPredicate`, table-qualified like every column the statement reads.
  ///
  /// For a type with no updatable column and no version column there is nothing to `SET`, and
  /// the value is the text of `selectByIDSQL` instead: executing it returns the stored row and
  /// changes nothing (§6.3 rule 7).
  static var updateSQL: String { get }

  /// Binds `updateSQL`: the updatable columns in declaration order, then the key, then the row's
  /// version when the type has a version column. Only the key when there is nothing to update.
  static func updateBinder(_ row: Self) -> Database.ManagedBinder

  /// `INSERT … ON CONFLICT (<pk>) DO UPDATE SET … RETURNING <selectList>`, or `… DO NOTHING …`
  /// when no column is both in the insert list and updatable and there is no version column
  /// (`01` §5 rule 6). Bound with `insertBinder(_ row:)`.
  static var upsertSQL: String { get }

  /// `true` when `upsertSQL` ends in `DO UPDATE SET …`, `false` when it ends in `DO NOTHING`
  /// (`01` §5 rule 6). `upsert` and `save` read it to tell the two apart when the statement
  /// returns no row (`04` §6.7 rule 4, `04` §6.1 rule 7).
  static var upsertUpdatesOnConflict: Bool { get }

  /// `DELETE FROM "t" WHERE <primaryKeyPredicate>`, without `RETURNING` (§6.8 rule 1).
  static var deleteByIDSQL: String { get }
}
```

### 3.2 `Database` write methods

All methods are extensions on `LoomCore.Database`, `async`, and return `Sendable` values. They are isolated to `DatabaseActor` like every other `Database` member, with one exception: the two closure-form `update` overloads take an `isolation:` parameter and run in the caller's isolation, so their `build` closure is called where it was written (§6.13). Every method wraps its statements in `db.cached {}` and maps constraint failures with `LoomORMError.constraintError(from:table:)` before rethrowing. An error from a row write means that nothing was written, with one exception that holds for every method returning a row: an error thrown while the returned row is decoded leaves the write in place (§6.1 rule 8).

```swift
extension Database {
  // MARK: Insert

  /// Inserts one row and returns it.
  ///
  /// Executes `OwningRecord.insertSQL` with `OwningRecord.insertBinder(draft)` and decodes the
  /// single `RETURNING` row. For integer rowid keys `draft.id == nil` binds `NULL` and the
  /// returned row carries the key SQLite assigned. `.sql` column defaults (`COALESCE(?, …)`) and
  /// the version column (`0`) are filled by the statement and visible in the result.
  ///
  /// The result is the row as the `INSERT` wrote it. If the table has an `AFTER INSERT` trigger
  /// that changes the new row, the result does not show that change; read the row again with
  /// `find` (§6.1 rule 6).
  ///
  /// Runs as one autocommit statement; inside `write {}` it joins the caller's transaction.
  /// Relationship properties of the result are `nil` / `[]` (`05-relationships.md` §6).
  ///
  /// - Throws: `LoomORMError.uniqueViolation`, `.foreignKeyViolation`, `.notNullViolation`,
  ///   `.checkViolation`, `.constraintViolation`; `.unsupported` when a `BEFORE INSERT` trigger
  ///   skipped the row with `RAISE(IGNORE)`, so that there is no row to return (§6.1 rule 7);
  ///   any other `LoomError` unchanged. A decoding error of the returned row is thrown after the
  ///   row was written (§6.1 rule 8).
  public func insert<D: DraftProtocol>(_ draft: D) async throws -> D.OwningRecord

  /// Inserts a full row, binding every insertable column of `row` as given — including its key.
  ///
  /// Use it to re-create a row that was fetched or built elsewhere. An integer rowid key is
  /// bound as its value, never as `NULL`, so inserting a row whose key exists throws
  /// `.uniqueViolation(table:columns: ["id"])`. A version column is stored as `0` regardless of
  /// `row`'s value; relationship properties are ignored. The result and the errors are those of
  /// ``insert(_:)``.
  public func insert<T: TableRecord>(_ row: T) async throws -> T

  /// Inserts several drafts atomically and returns the inserted rows in input order.
  ///
  /// Opens `write {}` (an immediate transaction, or a savepoint when already in one) and runs
  /// `OwningRecord.insertSQL` once per draft through the statement cache. Any failure rolls the
  /// whole batch back and rethrows; no row is kept. An empty array returns `[]` without touching
  /// the database. There is no chunking: one draft is one statement. Errors are those of
  /// ``insert(_:)``.
  public func insert<D: DraftProtocol>(contentsOf drafts: [D]) async throws -> [D.OwningRecord]

  /// Inserts `draft` unless a `UNIQUE` or `PRIMARY KEY` constraint rejects it.
  ///
  /// Executes `OwningRecord.insertIfAbsentSQL` (`INSERT … ON CONFLICT DO NOTHING RETURNING`).
  /// Returns the inserted row, or `nil` when a uniqueness conflict skipped the insert. `NOT NULL`,
  /// `CHECK` and foreign-key failures throw as they do for `insert`. The existing conflicting row
  /// is not fetched; use `find` or `upsert` when you need it. On a table with a `BEFORE INSERT`
  /// trigger that skips rows with `RAISE(IGNORE)`, `nil` is also the result for a skipped row
  /// (§6.1 rule 7). A decoding error of the returned row is thrown after the row was written
  /// (§6.1 rule 8).
  public func insertIfAbsent<D: DraftProtocol>(_ draft: D) async throws -> D.OwningRecord?

  // MARK: Update

  /// Writes every updatable column of `row` back to the row with the same key.
  ///
  /// Executes `T.updateSQL` with `T.updateBinder(row)`. With `@Column(version: true)` the
  /// statement also requires the stored version to equal `row`'s and increments it; the returned
  /// row carries the new version, and only that returned value can be updated again without a
  /// `.staleEntity`. Without a version column the last write wins.
  ///
  /// A type with nothing to update (every column is a key column or `update: false`, and there
  /// is no version column) executes a `SELECT` instead: the stored row is returned and nothing
  /// is written (§6.3 rule 7).
  ///
  /// - Throws: `LoomORMError.notFound` when no row has `row.id`; `.staleEntity` when the row
  ///   exists but its version differs (§6.4); constraint errors as for `insert`. A decoding
  ///   error of the returned row is thrown after the row was written (§6.1 rule 8).
  public func update<T: IdentifiedTableRecord>(_ row: T) async throws -> T

  /// Applies `patch` to the row with key `id` and returns the updated row.
  ///
  /// Renders `UPDATE "t" SET <assignments> [, "v" = "t"."v" + 1] WHERE <pk> [AND "t"."v" = ?] RETURNING …`
  /// from `patch.assignments` (§5.3). An empty patch writes nothing and returns the current row.
  ///
  /// - Parameter expectedVersion: For types with a version column, the version the caller last
  ///   saw. `nil` (the default) skips the check but still increments the column, so full-row
  ///   updaters holding an older snapshot notice the change. Non-nil on a type without a version
  ///   column throws `.unsupported`.
  /// - Throws: `.notFound`; `.staleEntity` when `expectedVersion` is given and does not match;
  ///   constraint errors as for `insert`. A decoding error of the returned row is thrown after
  ///   the row was written (§6.1 rule 8).
  public func update<P: PatchProtocol>(
    _ id: P.OwningRecord.ID,
    _ patch: P,
    expectedVersion: Int? = nil
  ) async throws -> P.OwningRecord where P.OwningRecord: IdentifiedTableRecord

  /// Builds a patch in `build` and applies it to the row with key `id`.
  ///
  /// `build` runs synchronously, in the caller's isolation, before any database work. The
  /// `isolation` parameter is what makes that true: it makes this method run on the caller's
  /// actor instead of `DatabaseActor`, so the closure is never sent anywhere and may read
  /// actor-isolated or non-`Sendable` state. The finished patch, a `Sendable` value, is then
  /// passed to ``update(_:_:expectedVersion:)``. Callers never write `isolation:`.
  ///
  /// This overload infers the entity from an `EntityID` key:
  ///
  /// ```swift
  /// let patched = try await db.update(created.id) { $0.size = .set(4096) }
  ///
  /// // from a @MainActor view model:
  /// _ = try await db.update(file.id) { $0.size = .set(self.editedSize) }
  /// ```
  ///
  /// The entity is the one the key's *type* names: an `EntityID<File, UUID>` addresses `File`,
  /// whichever property it was read from. A table that uses another record's id as its own key
  /// (`struct FileNote { var id: File.ID … }`, `02-identifiers.md` §6.9) has `FileNote.ID ==
  /// File.ID`, so `db.update(note.id) { … }` builds a `File.Patch` and updates the `file` table.
  /// For such a table write `db.update(FileNote.self, id: note.id) { … }` (§6.14).
  ///
  /// Semantics and errors are those of ``update(_:_:expectedVersion:)``.
  public func update<T: IdentifiedTableRecord, Raw: Bindable & Hashable>(
    _ id: EntityID<T, Raw>,
    expectedVersion: Int? = nil,
    isolation: isolated (any Actor)? = #isolation,
    _ build: (inout T.Patch) -> Void
  ) async throws -> T where T.ID == EntityID<T, Raw>

  /// Builds a patch in `build` and applies it to the row of `type` with key `id`.
  ///
  /// The explicit-type form: for bare (`Int`, `String`) and composite keys, where the key type
  /// does not name the entity, and for a table whose key is another record's id, where the key
  /// type names that other record (§6.14). `build` runs in the caller's isolation, as above.
  /// Semantics and errors are those of ``update(_:_:expectedVersion:)``.
  public func update<T: IdentifiedTableRecord>(
    _ type: T.Type,
    id: T.ID,
    expectedVersion: Int? = nil,
    isolation: isolated (any Actor)? = #isolation,
    _ build: (inout T.Patch) -> Void
  ) async throws -> T

  // MARK: Upsert

  /// Inserts `row`, or updates the existing row with the same key.
  ///
  /// Executes `T.upsertSQL` (`INSERT … ON CONFLICT (<pk>) DO UPDATE SET … RETURNING …`). Only a
  /// primary-key conflict is resolved; a conflict on another `UNIQUE` column throws
  /// `.uniqueViolation`. With a version column the inserted row starts at `0` and the updated row
  /// is incremented; `row`'s own version is neither bound nor checked (§6.5). Columns marked
  /// `update: false` keep their stored value on conflict. A `nil` in a column with a `.sql`
  /// default means "use the default" when the row is inserted and `NULL` when it is updated
  /// (§6.7). For a type whose `upsertUpdatesOnConflict` is `false` (no column is both inserted
  /// and updatable, and there is no version column) the statement ends in `DO NOTHING`; when it
  /// returns no row, the existing row is fetched with `selectByIDSQL`.
  ///
  /// - Throws: the constraint errors of `insert`; `.notFound` from the `DO NOTHING` fallback when
  ///   the row vanished in between; `.unsupported` when `upsertUpdatesOnConflict` is `true` and a
  ///   `BEFORE` trigger skipped the row with `RAISE(IGNORE)` (§6.1 rule 7). A decoding error of
  ///   the returned row is thrown after the row was written (§6.1 rule 8).
  public func upsert<T: IdentifiedTableRecord>(_ row: T) async throws -> T

  /// Alias of ``upsert(_:)``; reads better at call sites that do not care whether the row exists.
  public func save<T: IdentifiedTableRecord>(_ row: T) async throws -> T

  // MARK: Delete

  /// Deletes the row of `type` with key `id`. Returns `true` when a row was deleted.
  ///
  /// Executes `T.deleteByIDSQL` and reads the change count. Never throws for a missing row.
  /// `ON DELETE RESTRICT` children surface as `.foreignKeyViolation` (`11-errors.md` §6.1).
  public func delete<T: IdentifiedTableRecord>(_ type: T.Type, id: T.ID) async throws -> Bool

  /// Deletes the row with `row.id`. Equivalent to `delete(T.self, id: row.id)`; no column other
  /// than the key is compared, and the version column is not checked.
  public func delete<T: IdentifiedTableRecord>(_ row: T) async throws -> Bool

  /// Deletes every row whose key is in `ids` and returns the number of rows deleted.
  ///
  /// Rendering, deduplication, chunking at 500 and `IN`-list padding follow
  /// `02-identifiers.md` §6.7. More than one chunk runs inside `write {}`; a single chunk is one
  /// autocommit statement. Empty `ids` returns `0` without touching the database. `ids` crosses
  /// to `DatabaseActor` and must be `Sendable`, as for `find(_:ids:)` (`02-identifiers.md` §3).
  public func delete<T: IdentifiedTableRecord>(_ type: T.Type, ids: some Collection<T.ID> & Sendable) async throws -> Int

  // MARK: Read by key

  /// Returns the row of `type` with key `id`, relationships loaded, or `nil`.
  ///
  /// Executes `T.selectByIDSQL`, then `T.loadRelationships(into:on:)`. For a type with
  /// relationships both run in one deferred transaction so they see one snapshot; a transaction
  /// the calling task is already in is used as it is, without a savepoint; a type without
  /// relationships is one statement and opens nothing (§6.9, `05-relationships.md` §6.6).
  /// `T` may be a table or a view with a key.
  public func find<T: Identified>(_ type: T.Type, id: T.ID) async throws -> T?

  /// Like ``find(_:id:)`` but throws `LoomORMError.notFound(entity: T.tableName, id: "\(id)")`
  /// when there is no row.
  public func require<T: Identified>(_ type: T.Type, id: T.ID) async throws -> T

  /// `true` when a row of `type` has key `id`. One statement (`T.existsByIDSQL`), no transaction,
  /// no decoding beyond the row count.
  public func exists<T: Identified>(_ type: T.Type, id: T.ID) async throws -> Bool
}
```

Bulk `Query.update(…)` and `Query.delete()` over a predicate are specified in `03-query-dsl.md` §3.5 and §6.4; they share the conflict handling and error mapping of this spec (§6.6).

## 4. Macro expansion

`01-models-and-macros.md` §4 shows the complete expansions; this section states the rules those expansions follow and shows the write-related members for the versioned `AuditEntry` example in full.

### 4.1 `Draft` generation rules

| Rule | Detail |
|---|---|
| Declaration | `struct Draft: Loom.DraftProtocol { typealias OwningRecord = <Type> … }`, nested in the table struct, access level of the struct |
| Members | one `var` per column, in declaration order, skipping `insert: false` columns and the version column; relationship and `@Transient` properties are absent |
| Member type | the Swift property type, with three exceptions: an integer rowid key (one the macro recognises, `02-identifiers.md` §6.4) is `ID?`; a column with `default: .sql(_)` is `T?` (where `T` is the property type with at most one `Optional` layer — `Date?` stays `Date?`); `@Column(as:)` keeps the *value* type (`Date`, not `TextDate`) |
| `init` | memberwise, labels equal to property names, in member order. Defaults, first match wins: integer rowid key `= nil`; a UUID key declared through `typealias RawID` `= ID(UUID())`, or `= ID(Foundation.UUID())` when `RawID` is written `Foundation.UUID`, and no default for a UUID key spelled any other way, which `Draft.init` then requires (`02` §6.3 rule 5); `.value(v)` default `= v`; `.sql` default `= nil`; a property declared with an initial value (`var count: Int = 0`) `= <that expression>`, copied as written (`01` §6.1). Everything else is required, optional columns included: unlike the record's memberwise `init`, a draft has no implicit `= nil` |
| `init(_ row: OwningRecord)` | copies every Draft member from the row; the key is copied as given (an existing integer key is kept, not reset to `nil`) |
| Conformances | `DraftProtocol` (hence `Sendable`); nothing else is generated. A user who wants to compare drafts writes `extension UserFile.Draft: Equatable {}` and gets synthesis |
| Diagnostics | `insert: false` on a non-optional column without a `default:` is an error (`column 'x' is excluded from inserts but has no default; …`) because the `INSERT` would fail with `NOT NULL` on every call. `insert: false` on a primary-key column is an error (`primary-key column 'x' cannot be 'insert: false'`): `insert(row)` binds the key as given (requirement 12) and `upsertSQL` needs the key in its insert list to reach the conflict target. `insert: false` on every column is an error (`'X' has no insertable column; …`): SQLite has no `INSERT` with an empty column list, and its `DEFAULT VALUES` form takes no `ON CONFLICT` clause (`01-models-and-macros.md` §5 rule 4, §6.6) |

`insert: false` columns are also absent from the column list of `insertSQL`, `insertIfAbsentSQL` and `upsertSQL`; the database default supplies them. Because of the two diagnostics above, the column list of every generated `INSERT` holds at least one column and every primary-key column.

### 4.2 `Patch` generation rules

| Rule | Detail |
|---|---|
| Declaration | `struct Patch: Loom.PatchProtocol { typealias OwningRecord = <Type> … init() {} … }`, access level of the struct |
| Members | one `var <name>: Loom.Field<Value> = .unset` per column, in declaration order, skipping primary-key columns (single or composite), `update: false` columns and the version column; relationships and transients absent. When every column is skipped the `Patch` has no members, `assignments` is `[]`, and every patch update is the empty-patch read of §6.5 |
| `Value` | the Swift property type, optional included (`Field<Date?>`); `@Column(as:)` does not change it |
| `let` columns | included unless `update: false` (a row is a value; "updating" it yields a new value, `01` §4.3) |
| `assignments` | one `if case .set(let value) = self.<field> { result.append(("\"<col>\"", <binder>)) }` per member, in member order. The field is read through `self.`, so a column named `result` or `value` does not collide with the locals of the body (`01-models-and-macros.md` §6.8); a patchable column named `assignments` is a macro diagnostic (`01-models-and-macros.md` §6.6) |
| Binder | `value.managedBinder` for plain columns; `Repr(value).managedBinder` for `@Column(as: Repr.self)`; `value.map(Repr.init).managedBinder` when the property is optional |

### 4.3 `AuditEntry` — write members with a version column

Input (`01-models-and-macros.md` §4.3):

```swift
@Table("audit_log", formerly: ["audit"])
public struct AuditEntry {
  public typealias RawID = Int
  public var id: ID
  @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) public var createdAt: Date?
  @Column(as: JSON<[String: String]>.self) public var payload: [String: String]
  @Column(update: false) public let actor: String
  @Column(version: true) public var revision: Int
  @Transient public var isSelected: Bool = false
}
```

Generated members relevant to writes:

```swift
  public struct Draft: Loom.DraftProtocol {
    public typealias OwningRecord = AuditEntry
    public var id: ID?
    public var createdAt: Date?
    public var payload: [String: String]
    public var actor: String
    public init(id: ID? = nil, createdAt: Date? = nil, payload: [String: String], actor: String) {
      self.id = id
      self.createdAt = createdAt
      self.payload = payload
      self.actor = actor
    }
    public init(_ row: AuditEntry) {
      self.init(id: row.id, createdAt: row.createdAt, payload: row.payload, actor: row.actor)
    }
  }

  public struct Patch: Loom.PatchProtocol {
    public typealias OwningRecord = AuditEntry
    public var createdAt: Loom.Field<Date?> = .unset
    public var payload: Loom.Field<[String: String]> = .unset
    public init() {}
    public var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
      var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
      if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.map(TextDate.init).managedBinder)) }
      if case .set(let value) = self.payload { result.append(("\"payload\"", Loom.JSON(value).managedBinder)) }
      return result
    }
  }
```

```swift
extension AuditEntry: Loom.TableRecord {
  public static let insertSQL: String =
    #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  public static let insertIfAbsentSQL: String =
    #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) ON CONFLICT DO NOTHING RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  public static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID?.bind(to: stmt, value: draft.id, at: &index)
      try TextDate?.bind(to: stmt, value: draft.createdAt.map(TextDate.init), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(draft.payload), at: &index)
      try String.bind(to: stmt, value: draft.actor, at: &index)
    }
  }
  public static func insertBinder(_ row: AuditEntry) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try ID.bind(to: stmt, value: row.id, at: &index)
      try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
      try String.bind(to: stmt, value: row.actor, at: &index)
    }
  }
}

extension AuditEntry: Loom.IdentifiedTableRecord {
  public static let versionColumn: String? = "revision"
  public static let deleteByIDSQL: String = #"DELETE FROM "audit_log" WHERE "audit_log"."id" = ?"#
  public static let updateSQL: String =
    #"UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  public static func updateBinder(_ row: AuditEntry) -> LoomCore.Database.ManagedBinder {
    { stmt, index in
      try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
      try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
      try ID.bind(to: stmt, value: row.id, at: &index)
      try Int.bind(to: stmt, value: row.revision, at: &index)
    }
  }
  public static let upsertSQL: String =
    #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?1, COALESCE(?2, CURRENT_TIMESTAMP), ?3, ?4, 0) ON CONFLICT ("id") DO UPDATE SET "created_at" = ?2, "payload" = "excluded"."payload", "revision" = "audit_log"."revision" + 1 RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
  public static let upsertUpdatesOnConflict = true
}
```

The members of the `IdentifiedTableRecord` extension are in the order every expansion prints them: `versionColumn`, `deleteByIDSQL`, `updateSQL`, `updateBinder`, `upsertSQL`, `upsertUpdatesOnConflict`.

Binder order is the placeholder order: `insertBinder` binds the `VALUES` slots that are `?` (the version slot is the literal `0`, so it binds nothing); `updateBinder` binds the `SET` values, then the key, then the expected version.

`upsertSQL` is bound with `insertBinder(_ row:)`: four values. Its placeholders are numbered because `created_at` has a `.sql` default and the conflict branch must reuse the value bound for it (`?2`) instead of `"excluded"."created_at"`, which is already `COALESCE`d (§6.7 rule 3). A type without a `.sql` default keeps plain `?` and `"excluded"."col"` everywhere (`UserFile`, §5.1).

`upsertUpdatesOnConflict` is `true` because `upsertSQL` ends in `DO UPDATE SET …`. A type whose `upsertSQL` ends in `DO NOTHING` gets `false` (`Favorite`, §5.6; `Stamp`, §5.7). The macro writes the constant from the same decision that chose the conflict clause (`01` §5 rule 6); `upsert` and `save` read it (§6.7 rule 4).

The `UserFile` (UUID key, no version) and `User` (integer rowid key) members are in `01` §4.1 and `02` §4.3, unchanged.

## 5. Generated SQL

### 5.1 `UserFile`

`<selectList>` is `"user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count"`.

```sql
-- insertSQL
INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) RETURNING <selectList>
-- insertIfAbsentSQL
INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING <selectList>
-- updateSQL (no version column)
UPDATE "user_file" SET "user_id" = ?, "file_id" = ?, "size" = ?, "count" = ? WHERE "user_file"."id" = ? RETURNING <selectList>
-- upsertSQL
INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "user_id" = "excluded"."user_id", "file_id" = "excluded"."file_id", "size" = "excluded"."size", "count" = "excluded"."count" RETURNING <selectList>
-- deleteByIDSQL
DELETE FROM "user_file" WHERE "user_file"."id" = ?
-- selectByIDSQL / existsByIDSQL (02 §5.1)
SELECT <selectList> FROM "user_file" WHERE "user_file"."id" = ?
SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?
```

### 5.2 `AuditEntry` (version column, `.sql` default, representations)

`<selectList>` is `"audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision"`.

```sql
-- insertSQL
INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) RETURNING <selectList>
-- insertIfAbsentSQL
INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) ON CONFLICT DO NOTHING RETURNING <selectList>
-- updateSQL (with version column)
UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING <selectList>
-- upsertSQL (numbered placeholders: "created_at" has a .sql default)
INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?1, COALESCE(?2, CURRENT_TIMESTAMP), ?3, ?4, 0) ON CONFLICT ("id") DO UPDATE SET "created_at" = ?2, "payload" = "excluded"."payload", "revision" = "audit_log"."revision" + 1 RETURNING <selectList>
-- deleteByIDSQL
DELETE FROM "audit_log" WHERE "audit_log"."id" = ?
-- DDL for the version column (09)
"revision" INTEGER NOT NULL DEFAULT 0
```

`"actor"` (`update: false`) is in the insert list but absent from `SET` and `DO UPDATE SET`. In `DO UPDATE SET`, `"audit_log"."revision"` is the stored row's value and `"excluded"."x"` the value the insert proposed (SQLite upsert rules), so the conflict branch increments the existing version (checked on SQLite 3.54: two upserts of an existing key return `revision` 1 and 2). `"created_at" = ?2` writes the value bound for the column, `NULL` when the row's property is `nil`; `"excluded"."created_at"` would be the current timestamp in that case.

### 5.3 Patch statements (rendered at call time)

Shape: `UPDATE "<table>" SET <col1> = ?, <col2> = ?[, "<v>" = "<table>"."<v>" + 1] WHERE <primaryKeyPredicate>[ AND "<table>"."<v>" = ?] RETURNING <selectList>`. `<col>` is the bare quoted name from `assignments`; `<primaryKeyPredicate>` is table-qualified (`02-identifiers.md` §3). Binders: the assignment binders in order, then `id.bind`, then `expectedVersion` when present.

```sql
-- UserFile: db.update(id) { $0.size = .set(4096) }
UPDATE "user_file" SET "size" = ? WHERE "user_file"."id" = ? RETURNING <UserFile selectList>
-- UserFile: { $0.size = .set(1); $0.count = .set(2) }  (declaration order, whatever the assignment order)
UPDATE "user_file" SET "size" = ?, "count" = ? WHERE "user_file"."id" = ? RETURNING <UserFile selectList>
-- AuditEntry: db.update(id) { $0.payload = .set(["k": "v"]) }            (expectedVersion nil)
UPDATE "audit_log" SET "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? RETURNING <AuditEntry selectList>
-- AuditEntry: db.update(id, expectedVersion: 3) { $0.payload = .set(…) }
UPDATE "audit_log" SET "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING <AuditEntry selectList>
-- AuditEntry: { $0.createdAt = .set(nil) }  → binds NULL; no COALESCE in UPDATE
UPDATE "audit_log" SET "created_at" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? RETURNING <AuditEntry selectList>
-- Membership (composite key, 02 §4.4): { $0.role = .set("admin") }
UPDATE "membership" SET "role" = ? WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING "membership"."user_id", "membership"."group_id", "membership"."role"
```

### 5.4 Probe and empty-patch statements

```sql
-- stale/not-found probe after an empty RETURNING (existsByIDSQL)
SELECT 1 FROM "audit_log" WHERE "audit_log"."id" = ?
-- empty patch with expectedVersion (rendered: selectByIDSQL + version predicate)
SELECT <AuditEntry selectList> FROM "audit_log" WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ?
-- empty patch without expectedVersion (selectByIDSQL)
SELECT <AuditEntry selectList> FROM "audit_log" WHERE "audit_log"."id" = ?
```

### 5.5 `User` (integer rowid key)

```sql
-- insertSQL; User.Draft(name:) binds NULL for "id", RETURNING carries the assigned rowid
INSERT INTO "user" ("id", "name") VALUES (?, ?) RETURNING "user"."id", "user"."name"
```

### 5.6 `Favorite` (nothing to update)

```swift
@Table
struct Favorite {
  @Column(primaryKey: true) var userID: User.ID
  @Column(primaryKey: true) var fileID: File.ID
}
```

Every column is a key column and there is no version column, so no statement can have a `SET` list. `Favorite.Patch` has no members, and `Favorite.upsertUpdatesOnConflict` is `false`.

```sql
-- insertSQL
INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) RETURNING "favorite"."user_id", "favorite"."file_id"
-- updateSQL: the text of selectByIDSQL (§6.3 rule 7); updateBinder binds the two key columns
SELECT "favorite"."user_id", "favorite"."file_id" FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ?
-- upsertSQL (§6.7 rule 4)
INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) ON CONFLICT ("user_id", "file_id") DO NOTHING RETURNING "favorite"."user_id", "favorite"."file_id"
```

The statement an `UPDATE` template would give, `UPDATE "favorite" SET WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ? RETURNING …`, is rejected by SQLite when it is prepared (`near "WHERE": syntax error`).

### 5.7 `Stamp` (a real `UPDATE` beside a `DO NOTHING` upsert)

```swift
@Table
struct Stamp {
  typealias RawID = Int
  var id: ID
  @Column(default: .value("x"), insert: false) var tag: String
}
```

`tag` is updatable and not insertable. `updateSQL` therefore has a `SET` list and `Stamp.Patch` has `tag`, while the `DO UPDATE SET` list of the upsert, which takes only columns that are both in the insert list and updatable (§6.7 rule 2), is empty.

```sql
-- insertSQL
INSERT INTO "stamp" ("id") VALUES (?) RETURNING "stamp"."id", "stamp"."tag"
-- updateSQL: a write, and not the text of selectByIDSQL
UPDATE "stamp" SET "tag" = ? WHERE "stamp"."id" = ? RETURNING "stamp"."id", "stamp"."tag"
-- upsertSQL (§6.7 rule 4); upsertUpdatesOnConflict is false
INSERT INTO "stamp" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "stamp"."id", "stamp"."tag"
```

This is the shape for which "nothing to update" (§6.3 rule 7) and "nothing to set on conflict" (§6.7 rule 4) differ, and the reason `upsert` reads `upsertUpdatesOnConflict` instead of comparing `updateSQL` with `selectByIDSQL`. On SQLite 3.54.0 the upsert of an existing key returns no row and leaves the stored `tag`, and the `UPDATE` returns the row with the new `tag`.

Rendering rules shared with `01` §5: identifiers double-quoted; a column that is read is table-qualified (the key predicate, the version predicate, the right-hand side of the version bump, and `RETURNING`, which is the qualified `selectList`); a column named as a target is bare (the `INSERT` column list, the left-hand side of `SET`, the `ON CONFLICT` target); placeholders are `?`, or `?1 … ?n` throughout the `upsertSQL` of a type with a `.sql` default. `01` §5 rule 1 gives the reason: a qualified name is never read as a string literal, so a statement run against a table that lacks the key or version column fails at prepare instead of matching every row or none. SQLite 3.54 accepts a qualified column in the `WHERE` of `UPDATE … RETURNING` and of `DELETE … RETURNING` and rejects one on the left of `SET` and in an `INSERT` column list (`near ".": syntax error`); every statement of this section was run in the form shown.

## 6. Semantics and edge cases

### 6.1 Why `RETURNING` through `query`, never `exec`

1. A write needs the row back: assigned rowids, `COALESCE`d defaults, the incremented version, and — for `update` — proof that a row matched. `RETURNING <selectList>` gives all of this in the statement that made the change, atomically, with no second read and no `last_insert_rowid()` (a connection-global counter that races across `await`).
2. LoomCore's `exec` steps a `RETURNING` statement to completion and discards its rows, and returns `Void`; it cannot report a match. `query` collects the rows and `read(from:startingAt:)` decodes them with the same code path as a `SELECT`, because the `RETURNING` list equals `selectList`.
3. Loom never sets `stop` in the stepper: a write statement is stepped until SQLite reports `SQLITE_DONE`, so it is reset in a clean state and an autocommit write ends with the statement. One path leaves a write statement before `SQLITE_DONE`: a throw while its `RETURNING` row is decoded. LoomCore's statement handle then resets the abandoned statement. The reset ends an autocommit write as well, and the changes the statement made stay (rule 8).
4. `exec` is used by Loom only for DDL and pragmas (`09`, `10`). `execReturningChangeCount` (`12` §3.5) serves bulk `Query.update`/`delete` (`03` §6.4), which return counts, not rows, and the by-key deletes (§6.8 rules 1 and 3).
5. An empty result from a write with a `WHERE` (`update`, `delete`) means "no row matched". It is never an error from SQLite's point of view; the ORM classifies it (§6.4).
6. **What the returned row is.** `RETURNING` reports each row as the statement itself wrote it, before any `AFTER` trigger of the table runs. Every row a write method returns (`insert`, `insert(row)`, `insert(contentsOf:)`, `insertIfAbsent`, `update`, the patch forms, `upsert`, `save`) is that row. On a table without triggers it is the stored row. On a table whose `AFTER INSERT` or `AFTER UPDATE` trigger changes the row just written, the returned value lacks that change, and when such a trigger deletes the row the method still returns it. Loom does not read the row a second time: that would cost a statement on every write for a case most schemas do not have. A caller who needs what the trigger left reads it with `find` or `require`, inside the same `write {}` when the two must agree. Checked on SQLite 3.54: with an `AFTER INSERT` trigger that sets a column to `42`, `INSERT … RETURNING` reports the inserted value and a following `SELECT` reports `42`; the same holds for `UPDATE … RETURNING` and for the conflict branch of an upsert. Triggers are not part of `Schema`; an application creates them in `Migrator.seed` and in a migration (`09-schema-and-migrations.md` §6.19 rule 60), and this rule is what it must know when it does.
7. **A statement that a trigger skipped.** A `BEFORE` trigger that executes `RAISE(IGNORE)` makes SQLite abandon the row's change without an error: nothing is written and `RETURNING` yields no row (checked on SQLite 3.54 for `INSERT`, for `INSERT … ON CONFLICT DO NOTHING`, for both branches of an upsert, for `UPDATE` and for `DELETE`; an enclosing transaction stays open and unaffected). An `AFTER` trigger with `RAISE(IGNORE)` is not this case: the row is written and returned. `RAISE(ABORT, 'm')`, `RAISE(FAIL, 'm')` and `RAISE(ROLLBACK, 'm')` fail the statement with `SQLITE_CONSTRAINT_TRIGGER` (1811) and the message `m`, which arrives as `.constraintViolation(message:)` (`11-errors.md` §6.1); `RAISE(ROLLBACK, …)` also ends the enclosing transaction, with the consequence §6.6 describes for the `ROLLBACK` policy. What each method does with the empty result:

   | Method | Result |
   |---|---|
   | `insert(draft)`, `insert(row)` | throws `LoomORMError.unsupported("insert into <table> returned no row; a trigger skipped it with RAISE(IGNORE)")`. The method promises a row and has none; it does not invent one from the draft, because the draft lacks assigned keys and defaults |
   | `insert(contentsOf:)` | the same error from the first skipped draft; the batch rolls back like any failed batch (§6.2 rule 6) |
   | `insertIfAbsent` | returns `nil`. The statement cannot tell a skipped row from a uniqueness conflict, and `nil` already means "nothing was inserted" |
   | `upsert`, `save` of a type whose `upsertUpdatesOnConflict` is `true` (`DO UPDATE`) | throws `LoomORMError.unsupported("upsert into <table> returned no row; a trigger skipped it with RAISE(IGNORE)")`. Without a trigger this statement always returns a row. A `BEFORE INSERT` trigger runs before SQLite looks for the conflict, so it skips the update of an existing row as well; a `BEFORE UPDATE` trigger skips the conflict branch only |
   | `upsert`, `save` of a type whose `upsertUpdatesOnConflict` is `false` (`DO NOTHING`, §6.7 rule 4) | unchanged: the fallback `selectByIDSQL` returns the existing row, or throws `.notFound` when there is none |
   | `update(row)`, the patch forms | classified by §6.4 like any empty result: `.notFound` when the statement carried no version check, although the row exists; `.staleEntity` when it carried one, because the probe finds the row. Loom does not run a second statement to tell a skipped update from a missing row |
   | `delete(id)`, `delete(row)`, `delete(ids:)` | the row is not counted: `false`, or a smaller count. The row is still there |

   In `<table>` the message carries the table name and nothing of the row (`11-errors.md` requirement 7). An application that uses `RAISE(IGNORE)` on a table it also writes through Loom should treat these outcomes as part of the trigger's contract; `RAISE(ABORT, 'reason')` gives every method an error instead.
8. **A returned row that cannot be decoded.** The write statement has executed when its `RETURNING` row is decoded: SQLite makes every change of a statement with a `RETURNING` clause during the first `sqlite3_step` and hands the rows out afterwards. An error thrown while that row is decoded therefore does not undo the write. The errors are LoomCore's `LoomError.core(.typeMappingFailed)` and `LoomError.core(.nullValue)`, and Foundation's `DecodingError` from a JSON-valued column (`11-errors.md` §6.3); each propagates unchanged (requirement 26).
   - Outside a transaction scope the write is committed. `rowDidChange` has fired for the row during the step; resetting the abandoned statement (rule 3) ends the autocommit transaction and fires `connectionWillCommit`, and observers are notified as for any other commit (`07` §6, `12` §3.1).
   - Inside `write {}` or `transaction {}` the write rolls back with the scope when the error leaves it. A caller that catches the error inside the scope keeps the write.
   - This is the one error of a row write that does not mean "nothing was written". It can come from every method that returns a row: `insert(draft)`, `insert(row)`, `insertIfAbsent`, `update(row)`, the patch forms, `upsert` and `save`. `insert(contentsOf:)` runs inside `write {}`, so its batch rolls back. `delete` returns `1` per row and decodes no column of the table.
   - The returned row holds every column of the table, not only those the statement wrote. An `update` or a patch therefore fails this way when *another* column of the row holds a value the model cannot read: a raw value no `enum` case has, written by a newer build or by raw SQL; JSON text that does not match the property type; `NULL` in a column the model declares non-optional after schema drift. The same value fails `find` and `fetch` of that row.
   - A caller that needs all or nothing wraps the write in `write {}` (§6.10 rule 1). Loom does not open a scope of its own around a single row write: it would cost two more statements on every write (§12 Q10).

   Checked on SQLite 3.54.0 through the C API: after the first `sqlite3_step` of an `UPDATE … RETURNING` returned its row, the update hook had fired and a second connection still read the old value; after `sqlite3_reset` the commit hook had fired and the second connection read the new value; an update of two rows that was reset after its first returned row had changed both. Inside a transaction the same sequence followed by `ROLLBACK` left the old value. Checked on LoomCore 1.0.1 with a cached `UPDATE … RETURNING` whose returned row holds an `enum` raw value no case has: outside a transaction scope the call throws `typeMappingFailed` and a second connection reads the new value; when the error leaves `transaction {}` the second connection reads the old value; when the error is caught inside the scope, the scope commits the new value.

### 6.2 Insert paths

| Call | Statement | Key binding | Result |
|---|---|---|---|
| `insert(draft)` | `insertSQL` + `insertBinder(draft)` | rowid key: `draft.id` (`NULL` when `nil`); other keys: the draft's value | the inserted row (§6.1 rule 6) |
| `insert(row)` | `insertSQL` + `insertBinder(row)` | `row.id`, always explicit | the inserted row |
| `insert(contentsOf:)` | `insertSQL` per draft, inside `write {}` | as `insert(draft)` | `[row]` in input order |
| `insertIfAbsent(draft)` | `insertIfAbsentSQL` + `insertBinder(draft)` | as `insert(draft)` | row or `nil` |

Rules:

1. Integer rowid keys: `NULL` bound → SQLite assigns the key (`max(rowid) + 1`; with `autoincrement: true`, one more than the largest key the table ever held) → `RETURNING` returns the row with the key → `read` fills `id`. A non-nil `Draft.id` or an `insert(row)` binds the explicit value; a collision is `SQLITE_CONSTRAINT_PRIMARYKEY` → `.uniqueViolation(table:columns: ["id"])`.
2. A UUID key declared with `typealias RawID = UUID` or `typealias RawID = Foundation.UUID` is generated in Swift (the `Draft.init` default of §4.1) and bound; a `Draft` built once and inserted twice collides on its key. A UUID key spelled any other way has no default and the caller supplies it (`02` §6.3 rule 5).
3. The version column is the literal `0` in `insertSQL`; neither `Draft` nor `insert(row)` can set it. `insert(row)` of a row whose `revision` is `7` stores `0` and returns `0`.
4. `.sql` defaults: `COALESCE(?, <sql>)` binds the draft's optional; `nil` lets the default win and the returned row shows the stored value. `nil` therefore means "use the default" wherever a row is *created*: `insert(draft)`, `insert(row)`, `insert(contentsOf:)`, `insertIfAbsent` and the insert branch of `upsert`. For a *nullable* column with a `.sql` default (`createdAt: Date?` in `AuditEntry`) this has two consequences: the column cannot be created as `NULL` (insert, then `update` with `.set(nil)`), and `insert(row)` of a row whose property is `nil` stores the default, not `NULL`. Updates are not affected: `update(row)`, patches and the conflict branch of `upsert` write the bound value, `NULL` included (§6.7 rule 3). A non-optional property with a `.sql` default (`var createdAt: Date`) has neither edge, because a row always carries a value. `.value` defaults are plain Swift parameter defaults, bound like any value; the DDL `DEFAULT` exists for raw SQL and migrations.
5. `insert: false` columns are absent from the column list; the database default fills them, and the returned row shows it. The list is never empty and always holds every key column: the macro refuses a table whose columns are all `insert: false` and refuses `insert: false` on a key column (§4.1), so neither `INSERT INTO "t" () VALUES ()` (`near ")": syntax error`) nor an upsert whose conflict target is absent from its insert list is ever generated.
6. `insert(contentsOf:)`: `guard !drafts.isEmpty else { return [] }`; then `write { for draft in drafts { … } }`. One statement per draft keeps the result index aligned with the input (SQLite does not define the order of `RETURNING` rows for multi-row `VALUES`), keeps one cache entry per table, and avoids `SQLITE_MAX_VARIABLE_NUMBER`. Inside a caller's transaction the batch is a savepoint: a failure rolls back the batch only, and the caller may catch and continue. A cancelled task interrupts the current statement; LoomCore rolls the scope back and `CancellationError` propagates.
7. `insertIfAbsent`: `ON CONFLICT DO NOTHING` without a conflict target applies to every uniqueness constraint of the table (`PRIMARY KEY`, `UNIQUE` columns, unique indexes) and to nothing else. On such a conflict the statement inserts nothing and `RETURNING` yields no row, so the method returns `nil`. `NOT NULL`, `CHECK` and foreign-key failures are not conflicts in this sense and throw exactly as they do for `insert`. `nil` therefore means "a row with this key or unique value exists" on every table without a `BEFORE INSERT` trigger that skips rows (§6.1 rule 7). For a rowid key with `draft.id == nil` only `UNIQUE` columns and unique indexes can cause `nil`. `INSERT OR IGNORE` is not used because it also skips rows that fail `NOT NULL` or `CHECK`, which would turn a bug in the caller's data into a silent `nil` (§10).
8. A table with no primary key (`LogLine`, `02` §4.5) supports `insert`, `insert(contentsOf:)` and `insertIfAbsent`; nothing else in this spec applies to it.

### 6.3 Full-row update

1. `update(row)` executes `T.updateSQL` with `T.updateBinder(row)`: non-key updatable columns in declaration order, then the key, then (versioned types) `row`'s version.
2. One row returned → return it. For versioned types its version is `row`'s + 1.
3. No row returned → §6.4.
4. Primary-key columns are never in `SET`; a key cannot change through `update`. `07-observation.md` §6.9 rule 34 depends on this.
5. `update: false` columns are not in `SET`; whatever `row` holds for them is ignored.
6. Relationship properties are ignored (`05` §6).
7. **Nothing to update.** A type in which every column is a key column or `update: false`, and which has no version column, has an empty `SET` list, and SQLite has no `UPDATE` without one. For such a type `updateSQL` is the text of `selectByIDSQL` and `updateBinder` binds the key only (§5.6; `01` §5 rule 5). `update(row)` does not branch on this; rules 1–3 apply to the generated text as it is:
   - one row returned → return it. It is the *stored* row, so it can differ from `row` in `update: false` columns, exactly as rule 5 implies for every type;
   - no row returned → `.notFound` (§6.4 rule 1; the type has no version column, so there is no probe).

   The call is a read. It records no change, wakes no observer, takes no write lock, and succeeds on a database opened with `readOnly: true`. A type whose only updatable column is its version column is not this case: its `updateSQL` is `UPDATE "t" SET "v" = "t"."v" + 1 WHERE <pk> AND "t"."v" = ? RETURNING …`, a write that checks and bumps the version. Patch updates of a type with nothing to update are always the empty-patch read of §6.5, and `upsert` / `save` follow §6.7 rule 4. `updateSQL == selectByIDSQL` identifies this case and no other. It does not say which form `upsertSQL` has: a type with a real `UPDATE` can have a `DO NOTHING` upsert (§5.7), and `upsert` reads `upsertUpdatesOnConflict` for that.

### 6.4 The stale / not-found probe

After an empty `RETURNING` from `update(row)`, `update(id, patch, expectedVersion:)` or the closure forms:

1. If `T.versionColumn == nil`, or the call carried no version check (`expectedVersion == nil`), the only explanation is a missing row: throw `.notFound(entity: T.tableName, id: String(describing: id))`. No probe.
2. Otherwise execute `T.existsByIDSQL` with the key. A row → `.staleEntity(entity:id:)`; none → `.notFound(entity:id:)`.
3. The probe is a second autocommit statement unless the caller is inside `read {}`/`write {}`; between the two statements another task may insert or delete the row, so outside a transaction the classification is best-effort (`10` §6.5, `11` §6.4). Inside `write {}` it is exact. The write methods do not consult `isInTransaction` to change their statements; LoomCore's `transaction` already turns a nested write scope into a savepoint. Only the read paths consult it, to skip their own transaction (§6.9).
4. `require` throws `.notFound` on an empty `selectByIDSQL`; it has no version to compare. `delete` never throws for a missing row.

### 6.5 Optimistic locking with `@Column(version: true)`

| Aspect | Rule |
|---|---|
| Declaration | exactly one `Int` column; `version: true` twice or on a non-`Int` is a diagnostic (`01` §6.6) |
| DDL | `"revision" INTEGER NOT NULL DEFAULT 0` (`09`) |
| `Draft` / `Patch` | excluded; the version is never user-settable |
| `insertSQL`, `upsertSQL` insert branch | literal `0` |
| `updateSQL` | `SET …, "revision" = "audit_log"."revision" + 1 WHERE <pk> AND "audit_log"."revision" = ?`; binder appends `row.revision` |
| Returned row | carries the stored, incremented value; the next `update(row)` must use it |
| Patch path, `expectedVersion: nil` | `SET …, "revision" = "audit_log"."revision" + 1 WHERE <pk>`; no check |
| Patch path, `expectedVersion: n` | adds `AND "audit_log"."revision" = ?` binding `n`; mismatch → `.staleEntity` via §6.4 |
| Patch path on a type without a version column, `expectedVersion` non-nil | `LoomORMError.unsupported("user_file has no version column")` before any statement (the table name, `00` Conventions) |
| Empty patch | no `UPDATE`, no bump. With `expectedVersion` the current row is read with `selectByIDSQL + " AND \"audit_log\".\"revision\" = ?"` (§5.4); empty → §6.4 probe. Without it, `selectByIDSQL`; empty → `.notFound`. Relationships are not loaded, matching every other write return |
| `upsert` | insert branch stores `0`; conflict branch increments; `row.revision` is not bound and not checked |
| `delete` | not checked (§12) |
| Bulk `Query.update` | bumps the version column on every affected row unless the update assigns it itself; no check (`03` §6.4 rule 25) |

Why the patch path bumps without checking: a patch is typically issued by a caller who never read the row ("mark id X as read") and therefore has no version to offer; demanding one would force a read-before-write and turn every patch into two statements. The bump still happens so that any full-row updater holding an older snapshot sees `.staleEntity` on its next write — the column counts modifications, not checked modifications (JPA `@Version` semantics). When a patch caller does hold a version, `expectedVersion` gives it the same protection.

### 6.6 Conflict policies

There is no policy parameter; the method is the policy.

| Method | SQL conflict clause | On `UNIQUE`/PK conflict | On FK failure |
|---|---|---|---|
| `insert`, `insert(row)`, `insert(contentsOf:)`, `update`, `upsert` (non-PK unique) | none (`ABORT`) | throw `.uniqueViolation(table:columns:)`; statement rolled back, enclosing transaction intact | throw `.foreignKeyViolation` |
| `insertIfAbsent` | `ON CONFLICT DO NOTHING` | return `nil` | throw `.foreignKeyViolation` |
| `upsert` / `save` (PK conflict) | `ON CONFLICT (<pk>) DO UPDATE`; `ON CONFLICT (<pk>) DO NOTHING` for a type whose `upsertUpdatesOnConflict` is `false` | update the existing row, return it; with `DO NOTHING`, change nothing and return the existing row (§6.7 rule 4) | throw `.foreignKeyViolation` |

`OR REPLACE` is never generated and never accepted: it deletes the conflicting row and inserts a new one, which fires `ON DELETE` cascades on children, deletes rows that conflict on *any* unique constraint (not just the key), assigns a new rowid on rowid tables (breaking rowid-level observation and external references), and bypasses update hooks' notion of an update. `ON CONFLICT … DO UPDATE` changes the row in place and reports it as an update.

`ABORT` (SQLite's default) rather than `ROLLBACK` or `FAIL`: `ABORT` undoes only the failing statement, so a constraint error inside `write {}` leaves earlier work in place and lets the caller decide; `ROLLBACK` would tear down the caller's transaction underneath LoomCore's scope tracking (`transactionScopeLost`), and `FAIL` leaves partial multi-row changes in place.

Mapping: every entry point does

```swift
do { … } catch {
  if let mapped = LoomORMError.constraintError(from: error, table: T.tableName) { throw mapped }
  throw error
}
```

For `insert(contentsOf:)` the `write {}` scope rolls back first, then the error is mapped.

### 6.7 `upsert` details

1. `ON CONFLICT (<all primary-key columns>)` — one conflict target, the key. A conflict on another `UNIQUE` column is not matched by the target and raises `.uniqueViolation`; use `insertIfAbsent` or a bulk `Query.update` for "unique by other column" semantics.
2. `DO UPDATE SET` lists the columns that are both in the insert list and updatable (not key, not `update: false`, not `insert: false`), as `"col" = "excluded"."col"`; a version column appends `"v" = "t"."v" + 1`, in which `"t"."v"` is the stored row's value. `"excluded"` is SQLite's name for the row the insert proposed; a table of that name would capture it, which is why the macro refuses one (`01` §6.2). `insert: false` columns are excluded because `excluded.col` would hold the column default, not a user value (`01` §5 rule 6).
3. A column with a `.sql` default takes its conflict-branch value from the bound parameter, not from `excluded`. `excluded.created_at` is the `COALESCE`d value, so using it would replace a stored `NULL` with the default every time a row whose property is `nil` is upserted: a fetch followed by `save` would change data the caller never touched. The `upsertSQL` of such a type numbers its placeholders `?1 … ?n` in binder order and writes `"created_at" = ?2`. SQLite allows a numbered parameter to appear twice and the parameter count stays `n`, so `insertBinder(_ row:)` binds it unchanged (verified with SQLite 3.54: the conflict branch stores `NULL` for a `nil` property and the insert branch stores the default).
4. When the `DO UPDATE SET` list is empty (no column qualifies under rule 2 and there is no version column) the macro emits `DO NOTHING` and `static let upsertUpdatesOnConflict = false`; for every other type it emits `DO UPDATE SET …` and `true` (§3.1). `upsert` reads that constant to decide what a statement without a `RETURNING` row means:
   - `false`: on conflict the statement returns no row, so `upsert` executes `selectByIDSQL` and returns the existing row. If that also returns nothing (deleted in between, outside a transaction, or a new row that a trigger skipped), `.notFound`.
   - `true`: the statement returns a row on both branches, so no row means that a trigger skipped it, and `upsert` throws `.unsupported` (§6.1 rule 7). It does not run `selectByIDSQL`.

   The constant is the only source of that decision. The runtime does not inspect the text of `upsertSQL`, and it does not use `updateSQL == selectByIDSQL` (§6.3 rule 7): a table whose non-key columns are all `insert: false` but updatable has a real `UPDATE` and a `DO NOTHING` upsert (`Stamp`, §5.7). Nor can the result alone decide: "no row, and a row with the key exists" is what a `DO NOTHING` upsert of an existing key yields, and also what a `DO UPDATE` upsert of an existing key yields under a `BEFORE INSERT` trigger with `RAISE(IGNORE)` (checked on SQLite 3.54.0), and the two must end differently.
5. A rowid-keyed row is upserted with its explicit key; the insert branch never binds `NULL`.
6. `save(_:)` is `upsert(_:)`; it exists for call sites that read as "persist this".

### 6.8 Delete

1. `delete(type, id:)`: `deleteByIDSQL` through `execReturningChangeCount` → change count `1` or `0` → `Bool`. The statement has no `RETURNING` clause (decided by the project owner, 2026-12-26, after LoomBench put the clause at 3 to 4 µs per statement inside SQLite). The change count is read in the same synchronous stretch as the statement and counts only the row the statement itself deleted, not rows removed by triggers or foreign-key actions; a row a `BEFORE DELETE` trigger skipped with `RAISE(IGNORE)` is not counted (§6.1 rule 7).
2. `delete(row)`: `delete(T.self, id: row.id)`; nothing else about `row` is compared.
3. `delete(type, ids:)`: `02` §6.7 rendering (`"t"."id" IN (?, …)` padded to `[1, 2, 4, 8, 16, 32, 64, 128, 256, 500]`; `("t"."a", "t"."b") IN (VALUES (?, ?), …)` for composite keys), no `RETURNING`; each chunk runs through `execReturningChangeCount` and the change counts are summed (decided with rule 1, 2026-12-26). A key repeated by the padding counts once, and rows removed by triggers or foreign-key actions are not counted. One chunk → autocommit; several → `write {}`.
4. `ON DELETE RESTRICT` (the default FK action, `02` §6.9) makes a parent delete with children fail with `.foreignKeyViolation`; `.cascade` deletes them, and the count reports only the parent rows. SQLite reports the `RESTRICT` failure with a different extended result code than a dangling reference on insert; `11-errors.md` §6.1 maps both to `.foreignKeyViolation`, so callers see one error.
5. Bulk `Query.delete()` over a predicate is `03` §3.5; it returns a count from `execReturningChangeCount` and maps errors as here.

### 6.9 Read by key

1. `find`: `selectByIDSQL` → `[T]` of 0 or 1 → `loadRelationships(into:on:)` → first. The transaction rule is the one every loading fetch follows (`03` §6.3 rule 19, `05` §6.6): when `T.hasRelationships` and the calling task is not in a transaction, both steps run inside one `db.transaction(kind: .deferred)`; when the task is already in a transaction they run in it and no savepoint is opened, because a read has nothing to roll back; when `T.hasRelationships` is `false` the single statement runs as it is.
2. `require`: `find` or `.notFound(entity: T.tableName, id: String(describing: id))`.
3. `exists`: `existsByIDSQL` → `!rows.isEmpty`; autocommit, no decoding.
4. `find(ids:)` is `02` §3.

### 6.10 Transactions

| Call | Scope opened when not already in one |
|---|---|
| `insert(draft)`, `insert(row)`, `insertIfAbsent`, `update(id, patch)`, closure updates, `upsert`, `save`, `delete(id)`, `delete(row)`, `exists` | none — one autocommit statement |
| `update(row)` with a version check | none; the probe is a second autocommit statement (§6.4) |
| `update(row)` of a type with nothing to update | none — one autocommit `SELECT`; nothing is written (§6.3 rule 7) |
| `upsert`, `save` of a type whose `upsertUpdatesOnConflict` is `false` | none; the fallback select is a second autocommit statement |
| `insert(contentsOf:)` | `write {}` (`BEGIN IMMEDIATE`) |
| `delete(ids:)`, more than one chunk | `write {}` |
| `find`, `require` of a type with relationships | a deferred transaction (`BEGIN DEFERRED`) |
| `find`, `require` of a type without relationships | none — one statement |

Rules:

1. Inside a caller's `read {}`, `write {}`, `transaction {}` or migration body, the two *write* scopes above (`insert(contentsOf:)`, multi-chunk `delete(ids:)`) become savepoints (`LoomCore.Database.transaction` nesting); a thrown error rolls back to the savepoint and leaves the caller's work intact. The *read* scope of `find`/`require` opens nothing there: no `BEGIN`, no `SAVEPOINT` (§6.9). A caller who wants several writes atomic wraps them: `try await db.write { db in let u = try await db.insert(User.Draft(name: "a")); _ = try await db.insert(UserFile.Draft(userID: u.id, …)) }`. The same scope makes a single write and the decoding of its returned row all or nothing (§6.1 rule 8).
2. Autocommit writes fire `rowDidChange` and `connectionWillCommit` like any commit (`07` §6, `12` §3.1); observers refetch once per statement. Grouping writes in `write {}` yields one commit and one refetch.
3. Writing inside `read {}` is allowed by SQLite (lock upgrade) but gets no fail-fast; prefer `write {}` (`10` §6.3).
4. A `busy` at `BEGIN IMMEDIATE` (`insert(contentsOf:)` under contention) throws `LoomError` `.busy` before any draft is inserted.
5. Deferred foreign-key constraints are not generated by Loom; FK failures are immediate and surface at the statement.

### 6.11 Statement caching

1. Every method body is `try await cached { … }`. Nested `cached` calls share the scope, so a caller's own `cached {}` or `write {}` adds nothing.
2. Static SQL (`insertSQL`, `insertIfAbsentSQL`, `updateSQL`, `upsertSQL`, `selectByIDSQL`, `existsByIDSQL`, `deleteByIDSQL`) are `static let` string constants; LoomCore keys its cache by SQL text, so each is prepared once per `Database` and reused until evicted. Seven slots per table; six for a type with nothing to update, whose `updateSQL` and `selectByIDSQL` are the same text and share one entry.
3. Patch SQL is concatenated at call time from `T.tableName`, `patch.assignments.map(\.column)`, `T.versionColumn`, `T.primaryKeyPredicate` and `T.selectList`. The concatenation is a small string join per call; the prepare is what the cache saves. Because `assignments` follows declaration order, a given set of fields always yields the same text: at most `2^n × 2` variants per table (`n` patchable columns, with and without the version predicate), in practice a handful of hot shapes. The 256-entry LRU (`DatabaseConfiguration.statementCacheCapacity`) evicts cold shapes; a miss costs one prepare, never a wrong result.
4. `IN`-list statements from `delete(ids:)` are bounded to ten sizes per table (`02` §6.7).
5. Transaction control statements are LoomCore's and uncached.

### 6.12 Relationship properties

Writes bind columns only. `insert(row)` / `update(row)` / `upsert(row)` with `file` or `attributes` populated write nothing for them; children are written through their own type. Rows returned from any write have `file == nil`, `attributes == []`; re-fetch with `find` for a loaded value (`05` §6).

### 6.13 Concurrency

1. All methods run on `DatabaseActor` except the two closure-form `update` overloads. Those declare `isolation: isolated (any Actor)? = #isolation`, which makes them run on the caller's actor (or on no actor, for a nonisolated caller). They create `T.Patch()`, call `build(&patch)` there, and then `await` the patch-value overload, which hops to `DatabaseActor` with a `Sendable` patch. `build` is a plain non-escaping, non-`Sendable` closure: it may read `@MainActor` state and capture non-`Sendable` locals. An extension method of the `@DatabaseActor`-isolated `Database` class may declare an isolated parameter; it replaces the global-actor isolation for that method (checked against LoomCore with Swift 6.4, called from `@MainActor`, from a nonisolated `async` function and from `DatabaseActor`).
2. Once past LoomCore's gate a statement runs to completion without interleaving. Two autocommit statements (`update` + probe, `upsert` + fallback select) can interleave with other tasks; the documented best-effort classification is the only consequence.
3. Cancellation mid-statement interrupts it and throws `CancellationError`; SQLite rolls back the statement (autocommit) or the physical transaction (inside a scope, reported as `transactionScopeLost` to the scope).

### 6.14 Which table a keyed call addresses

1. A keyed call takes its table from one of three places, and each method uses exactly one:

   | Source of the entity | Methods |
   |---|---|
   | an explicit metatype | `find`, `require`, `exists`, `find(ids:)`, `delete(_:id:)`, `delete(_:ids:)`, `update(_:id:…)` with a closure |
   | the row or patch value | `insert(row)`, `update(row)`, `upsert`, `save`, `delete(row)`, `update(id, patch)` (the table of `P.OwningRecord`) |
   | the type of the id | `update(_ id: EntityID<T, Raw>, …)` with a closure, and nothing else |

2. The third form reads the entity out of the id's *type*. For a table with its own id type that is the table the id came from. For a table that uses another record's id as its key (`02-identifiers.md` §6.9 rule 1), it is the other table:

   ```swift
   @Table struct FileNote { var id: File.ID; var text: String }     // FileNote.ID == File.ID

   _ = try await db.update(note.id) { $0.path = .set("x") }          // updates "file", returns File
   _ = try await db.update(FileNote.self, id: note.id) { $0.text = .set("x") }   // updates "file_note"
   ```

   The first call is not an error Loom or the compiler can see: `note.id` *is* a `File.ID`, and updating a file by its id is what the overload is for. The compiler catches the mistake only where the two tables differ: `let n: FileNote = try await db.update(note.id) { … }` fails with `cannot convert value of type 'File' to specified type 'FileNote'`, and a closure that sets a column only `FileNote` has fails with `value of type 'File.Patch' has no member 'text'` (both checked with Swift 6.4). A closure that sets a column both tables have, with the result discarded, compiles and writes the other table.
3. Rule for callers: every keyed call on a table whose key is another record's id names the type. `update(FileNote.self, id:)` exists for this (§3.2); `find`, `require`, `exists` and `delete` take the type in every form, and the patch-value overload takes it from the patch (`FileNote.Patch`).
4. No overload is removed and no constraint is added. A constraint that excluded shared-key tables would have to hold on the *id*, and the id of a shared-key table is, by construction, indistinguishable from the id of the table it shares with. Dropping the id-inferring overload would take `db.update(file.id) { … }` away from every table to protect a rare shape. A table that wants the protection declares its own id type (`typealias RawID`) and references the other table through a separate column.

## 7. Safety defaults

- `ABORT` conflict resolution; nothing is replaced, ignored or merged unless the method name says so (`insertIfAbsent`, `upsert`).
- `OR REPLACE` is never generated; a request for it is `LoomORMError.unsupported` if ever exposed through an option (it is not).
- Keys are never updated; `Patch` has no key fields; `Draft` of a rowid table lets SQLite assign keys.
- The version column is never settable from Swift; it starts at `0` and only the database increments it.
- `insert(row)` binds the given key so an accidental re-insert is an error, not a silent new row.
- Empty `RETURNING` on a keyed update is always surfaced (`.notFound`/`.staleEntity`), never swallowed. Empty `RETURNING` on an insert that has no conflict clause, or on an upsert of a type whose `upsertUpdatesOnConflict` is `true`, is an error too (`.unsupported`, §6.1 rule 7); no method returns a row the database did not report.
- Every generated statement is valid for every table shape the macro accepts: a table with nothing to update gets a read where others get an `UPDATE`, never a statement that fails to prepare (§6.3 rule 7). A shape for which no valid `INSERT` exists does not compile (§4.1).
- Key and version predicates are table-qualified, so a by-key write against a table that lacks the column fails at prepare instead of matching every row (§5).
- Every value is bound; identifiers are quoted; `.sql` defaults come only from source literals (`01` §7).
- `foreign_keys = ON` (`10`): dangling foreign keys fail at the statement.
- All statements cached; no interpolated SQL on the write path.
- An error from a row write means that nothing was written, with one documented exception: a returned row that cannot be decoded (§6.1 rule 8). Loom does not hide it by returning a partial row or by reporting a different error, and `write {}` makes that case all or nothing as well.

## 8. Errors

| Error | Raised by | When |
|---|---|---|
| `LoomORMError.uniqueViolation(table:columns:)` | all inserts except `insertIfAbsent` (returns `nil`), `update`, `upsert` (non-key unique) | `SQLITE_CONSTRAINT_UNIQUE` / `_PRIMARYKEY` |
| `.foreignKeyViolation(message:)` | every write including `insertIfAbsent` and deletes | dangling FK on insert/update; parent delete, or parent key change, refused by `RESTRICT` children. SQLite uses two extended codes for these; both are mapped in `11-errors.md` §6.1 |
| `.notNullViolation(table:column:)` | inserts including `insertIfAbsent`, updates | a `.set(nil)` on a nullable Swift property backing a `NOT NULL` column after schema drift; a `.sql` default evaluating to `NULL`; `insert: false` on a `NOT NULL` column without a default (also a macro diagnostic) |
| `.checkViolation(message:)` | inserts including `insertIfAbsent`, updates | a `CHECK` declared with `@Table(checks:)` or added by a migration |
| `.constraintViolation(message:)` | any write | other `SQLITE_CONSTRAINT_*` (`STRICT` datatype; a trigger's `RAISE(ABORT, …)`, `RAISE(FAIL, …)` or `RAISE(ROLLBACK, …)`, whose message is the trigger's own text) |
| `.notFound(entity:id:)` | `update(row)` (also for a type with nothing to update, §6.3 rule 7), patch updates, `require`, `upsert` fallback | no row with the key; also an unchecked update that a `BEFORE UPDATE` trigger skipped with `RAISE(IGNORE)` (§6.1 rule 7) |
| `.staleEntity(entity:id:)` | `update(row)` on versioned types; patch updates with `expectedVersion` | row exists, version differs; also a version-checked update that a `BEFORE UPDATE` trigger skipped with `RAISE(IGNORE)` |
| `.unsupported(String)` | patch updates | `expectedVersion` on a type without a version column |
| `.unsupported(String)` | `insert(draft)`, `insert(row)`, `insert(contentsOf:)`, `upsert` / `save` of a type whose `upsertUpdatesOnConflict` is `true` | the statement returned no row because a `BEFORE` trigger skipped it with `RAISE(IGNORE)` (§6.1 rule 7) |
| `LoomError` (unchanged) | all | `.busy`, `.readOnly`, cancellation/interrupt, `databaseClosed`, `transactionScopeLost`, decoding errors (for those of a returned row, see the last line of this table) |
| `EncodingError` / `DecodingError` (Foundation, unchanged) | every write that binds or returns a JSON-backed column (`JSON<T>`, `JSONBindable`, arrays and dictionaries; `01` §3.4) | the value cannot be encoded (thrown while binding, before the statement runs), or the text in the returned row is not valid JSON for the column type (`11-errors.md` §6.3) |
| `LoomError.core(.typeMappingFailed)`, `LoomError.core(.nullValue)`, `DecodingError`, thrown while the `RETURNING` row is decoded (unchanged) | every method that returns a row: `insert(draft)`, `insert(row)`, `insertIfAbsent`, `update(row)`, patch updates, `upsert`, `save`; `insert(contentsOf:)` for the draft concerned | a column of the returned row holds a value the model cannot read. **The statement has executed.** Outside a transaction scope the write is committed and observers are notified; inside `write {}` or `transaction {}` it rolls back with the scope when the error leaves it. The one error of a row write that does not mean "nothing was written" (§6.1 rule 8, `11-errors.md` §6.3) |

`delete` returns `false`/`0` for missing rows and never throws `.notFound`. Mapping and message parsing are `11-errors.md` §6.1. No error text composed on the write path contains a bound column value: constraint errors name tables and columns, and `.notFound` and `.staleEntity` carry the primary-key value and nothing else of the row (`11-errors.md` requirement 7). `message:` holds SQLite's own text, whose built-in constraint messages name the constraint and never a value; the message of a trigger's `RAISE` is whatever the trigger's author wrote, and a trigger that puts a column value there puts it in the error. In `.notFound` and `.staleEntity`, `entity` is the table name (`T.tableName`, `"user_file"`) and `id` is `String(describing: id)` (`"UserFile#3B2C…"` for an `EntityID`), in every spec.

## 9. Interaction with other specs

- `01-models-and-macros.md` §3.3, §3.6, §4, §5 — `TableRecord`'s `Draft`/`Patch` requirements, `@Column(as:default:version:insert:update:)` effects, static SQL constants and binders, rendering rules including the numbered `upsertSQL`, the choice between `DO UPDATE` and `DO NOTHING` that `upsertUpdatesOnConflict` records (§5 rule 6) and the qualification rule (§5 rule 1); §6.6 — the diagnostics that keep invalid insert shapes and a table named `excluded` out; §6.8 — `self.` in generated bodies; §6.9 — the `Draft` default of a `.value` column.
- `02-identifiers.md` §3 (`Identified`, the qualified `primaryKeyPredicate`), §4.1 (`Draft.id` shapes), §6.4 (rowid assignment), §6.9 rule 1 (tables that share a key, §6.14 here), §6.6 (composite keys absent from `Patch`), §6.7 (`find(ids:)`, `delete(ids:)` rendering and padding), §6.13 (views with keys are readable by key, never writable).
- `03-query-dsl.md` §3.5, §6.3–6.4 — bulk `Query.update`/`Query.delete`; the transaction rule for loading fetches that `find` shares.
- `05-relationships.md` §6 — writes ignore relationship properties; write returns are unloaded; `find`/`require` load.
- `06-repositories.md` §3 — repository write methods delegate one-to-one to the methods here.
- `07-observation.md` §6 — autocommit writes commit per statement; keys never change.
- `09-schema-and-migrations.md` §5–6 — `DEFAULT` rendering, version column DDL, `CHECK` constraints from `@Table(checks:)`.
- `10-database-and-configuration.md` §6.3–6.6 — `read {}`/`write {}`, implicit transactions table, `cached {}` policy, cache capacity.
- `11-errors.md` §3, §6.1, §6.3, §6.4, §6.8 — `LoomORMError` cases, `constraintError(from:table:)`, the errors that propagate unchanged (with the line for a returned row that cannot be decoded, §6.1 rule 8 here), probe classification, the list of `.unsupported` uses (which gains the trigger-skipped insert and upsert of §6.1 rule 7).
- `12-loomcore-changes.md` — hook names (§3.1), `SQLiteExtendedResultCode` (§3.3), `execReturningChangeCount` (§3.5), `quotedSQLIdentifier` (§3.6), task-relative `isInTransaction` (§3.8), `statementStatistics` and `recordingExecutedSQL` (§3.15).

## 10. Prior art and rationale

| Source | Taken | Rejected |
|---|---|---|
| StructuredQueries `Draft` / `upsert` | A generated insert type with an optional auto key; `INSERT … ON CONFLICT DO UPDATE` as the upsert; `RETURNING` for results | Its `Draft` doubles as a query-builder selection; Loom's `Draft` is only an insert payload. Its upsert conflict target is configurable per call; Loom fixes it to the key so the statement stays static |
| Drift `Companion` / `Value.absent()` | The idea that "absent" and "null" are different states, realised as `Field.unset` vs `.set(nil)` | A `Value<T>` wrapper on every insert field; Loom's `Draft` uses plain Swift defaults and only the key is optional |
| SeaORM `ActiveValue` (`Set` / `NotSet` / `Unchanged`) | Tri-state per field for partial updates | The third `Unchanged` state and dirty tracking on the model; Loom's rows are values and the patch is a separate type |
| GORM zero-value pitfall (`Updates(struct)` skips zero-valued fields; `nil` ambiguous) | Motivates refusing `ExpressibleByNilLiteral` on `Field` and never inferring "unset" from a value | Any value-based "omit if default" rule |
| JPA `@Version` | `UPDATE … SET v = v + 1 WHERE pk AND v = ?`; version starts at `0`; every modification increments even when not checked; `OptimisticLockException` ≈ `.staleEntity` | Managed-entity dirty checking and automatic version propagation into the live object |
| Ecto `optimistic_lock` | Explicit lock field on the schema; stale detected by zero affected rows; `StaleEntryError` | Lock field as part of every changeset (Loom's patch path checks only when `expectedVersion` is given) |
| GRDB `updateChanges` / `persistenceConflictPolicy` | Partial updates that write only changed columns; a per-record conflict policy for insert and update; `RETURNING`-based `inserted` | `updateChanges` computes the diff from two records, which needs the original row; Loom's `Patch` is explicit. A `.replace` policy, which GRDB allows, is refused for the cascade/rowid reasons in §6.6 |
| RelationalSwift `inout` round-trip (`insert(&row)` fills the key) | Filling the assigned key after insert | Mutating the argument: an `inout` on an `async` actor hop is awkward and the row may be a `let`; Loom returns a new value |
| SQLite `RETURNING` (3.35) | The whole write path | `last_insert_rowid()` / `changes()` for row writes |

Rejected alternatives:

- **A `ConflictPolicy` parameter on `insert`.** One method with a policy argument would have to render a conflict-clause variant of the same statement per policy and return `T?` for every call. Separate methods keep return types honest (`insert → T`, `insertIfAbsent → T?`) and keep `OR REPLACE` unspellable.
- **`INSERT OR IGNORE` for `insertIfAbsent`.** The first draft used it. `OR IGNORE` resolves `NOT NULL` and `CHECK` failures by skipping the row as well, so a draft that violates a check came back as `nil`, indistinguishable from "already there". `ON CONFLICT DO NOTHING` skips on uniqueness conflicts only (checked on SQLite 3.54: a check or not-null failure raises, a unique or key conflict returns no row, on rowid and `WITHOUT ROWID` tables alike).
- **Multi-row `VALUES` for `insert(contentsOf:)`.** Faster for very large batches, but `RETURNING` order is unspecified, the cache would hold one statement per batch size, and `SQLITE_MAX_VARIABLE_NUMBER` caps the row count. One cached statement per draft inside one immediate transaction is within a few percent of the multi-row form in LoomBench-style loops; revisit in `13` if measurements disagree.
- **Patch SQL that always lists every column with `COALESCE(?, col)`.** Would give one static `UPDATE` per table but cannot write `NULL` and binds every column on every call.
- **Generating `Draft` without `DraftProtocol`.** `func insert<T: TableRecord>(_ draft: T.Draft)` does not compile at the call site `db.insert(UserFile.Draft(…))` — Swift cannot infer `T` from `T.Draft`. Constraining on the draft (`D: DraftProtocol`, result `D.OwningRecord`) is the smallest change that makes the overview example type-check.
- **Version check on `delete`.** Deleting a stale row is rarely wrong and the common "delete by id" caller has no version; kept as an open question.
- **Reading the row again after every write, so that the result includes what `AFTER` triggers did.** One more statement per write, and outside a transaction the second read can already see another task's change. `RETURNING` is exact for the statement and free; the trigger case is documented (§6.1 rule 6).
- **Returning the draft's values when a trigger skipped an insert.** The caller would hold a row that is not in the database, with no assigned key and no defaults. An error says what happened (§6.1 rule 7).
- **A no-op `UPDATE` for a table with nothing to update** (`UPDATE "favorite" SET "user_id" = "user_id" WHERE …`). Valid SQL, but a real write that changes nothing: it takes the write lock, counts as a change and fires the update hook for the row (checked on SQLite 3.54), so every observer of the table refetches, and it fails on a read-only database. The `selectByIDSQL` text returns the same row with none of that. Throwing `.unsupported` from `update(row)` was rejected as well: generic code (`save`, repositories) calls `update` on any `IdentifiedTableRecord` and should not need a special case for link tables.

## 11. Test plan

All suites in `LoomTests` (Swift Testing, `Database.openInMemory(configuration:)` with the running-example schema plus `AuditEntry`, `Membership`, `LogLine`, `Tag`, `Favorite`, `Stamp`). Executed SQL is captured with `recordingExecutedSQL` and prepare counts are read from `statementStatistics` (`12` §3.15). The static statements are compared verbatim; statements rendered at run time are compared after `normalizedSQL(_:)` (`00-overview.md`, Conventions). "The recording" below means the list `recordingExecutedSQL` returned. It holds every statement stepped, LoomCore's own transaction statements included, and those have exactly these texts: `BEGIN DEFERRED TRANSACTION`, `BEGIN IMMEDIATE TRANSACTION`, `BEGIN EXCLUSIVE TRANSACTION`, `COMMIT TRANSACTION`, `ROLLBACK TRANSACTION`, `SAVEPOINT <name>`, `RELEASE SAVEPOINT <name>` and `ROLLBACK TO SAVEPOINT <name>`. A savepoint statement is matched by its prefix, because the name is LoomCore's. `statementStatistics.prepares` counts the statements Loom passes in, cached or not; LoomCore's transaction statements are never cached and are not counted (`12` §3.15).

**`WritesTests`**
- `insertDraftReturnsStoredRow` — `UserFile.Draft` → returned row equals the draft's columns; `file == nil`, `attributes == []`.
- `insertRowidKeyAssignsID` — two `User.Draft(name:)` inserts return ids `1`, `2`; the statement bound `NULL`.
- `insertRowKeepsExplicitID` — `insert(User(id: 10, name:))` → id `10`; inserting the same row again → `.uniqueViolation(table: "user", columns: ["id"])`.
- `insertRowIgnoresRelationships` — `insert(UserFile(…, file: someFile, attributes: [a, b]))` creates no `attributes` rows.
- `insertRowStoresVersionZero` — `insert(AuditEntry(… revision: 7))` returns `revision == 0`.
- `coalesceDefaultFillsTimestamp` — `AuditEntry.Draft(createdAt: nil, …)` → returned `createdAt` within 2 s of now; `createdAt: someDate` → `someDate` (second precision of `TextDate`).
- `insertFalseColumnUsesDatabaseDefault` — a table with `@Column(default: .value("x"), insert: false) var tag: String` → `Draft` has no `tag`; the returned row has `"x"`.
- `keyOnlyInsertList` — a table `stamp` whose every non-key column is `insert: false` with a default: `insertSQL` is `INSERT INTO "stamp" ("id") VALUES (?) RETURNING …`, `upsertSQL` ends in `ON CONFLICT ("id") DO NOTHING RETURNING …`; `insert(Stamp.Draft())` returns a row with an assigned key and the defaults, `insertIfAbsent` of an existing key returns `nil`, `upsert` of an existing key returns the stored row. With `tag` updatable (`Stamp`, §5.7): `Stamp.upsertUpdatesOnConflict == false` although `Stamp.updateSQL` is an `UPDATE` and differs from `Stamp.selectByIDSQL`; `upsert` of an existing key with a changed `tag` returns the row with the stored `tag`, records `upsertSQL` followed by `selectByIDSQL`, and changes nothing; `update` of the same value then stores the new `tag`. The two shapes with no valid `INSERT` (no insertable column; `insert: false` on a key column) are diagnostics tested in `01` §11 (`noInsertableColumn`, `insertFalseOnKeyColumn`).
- `returnedRowPrecedesAfterTriggers` — a table with a raw-SQL trigger `AFTER INSERT … BEGIN UPDATE "t" SET "n" = 42 WHERE "id" = NEW."id"; END` and the same for `AFTER UPDATE` with `142`: `insert(draft)` returns the draft's `n` while `find` returns `42`; `update(row)` and `upsert(row)` return what they wrote while `find` returns `142`; inside one `write {}`, `insert` followed by `require` returns the trigger's value (§6.1 rule 6).
- `triggerSkippedInsertThrowsUnsupported` — a table with `BEFORE INSERT … WHEN NEW."n" < 0 BEGIN SELECT RAISE(IGNORE); END`: `insert(draft)` and `insert(row)` with `n == -1` throw `.unsupported` whose text contains the table name and not the bound values; nothing is stored; `insert(contentsOf: [ok, skipped, ok])` throws `.unsupported` and stores nothing; inside `write {}` the error is catchable and an earlier and a later insert of the block commit; `insertIfAbsent` returns `nil`; `upsert` of a new and of an existing key with `n == -1` throws `.unsupported`, leaves the existing row unchanged and records no `selectByIDSQL` after the upsert statement (§6.1 rule 7, §6.7 rule 4).
- `triggerSkippedUpdateAndDelete` — `BEFORE UPDATE … RAISE(IGNORE)` on an unversioned table: `update(row)` → `.notFound` although `exists` is `true`; on `AuditEntry`: `update(row)` → `.staleEntity`. `BEFORE DELETE … RAISE(IGNORE)`: `delete` returns `false` and the row remains. An `AFTER INSERT` trigger with `RAISE(IGNORE)`: `insert` returns the row and it is stored.
- `triggerRaiseAbortIsConstraintViolation` — `RAISE(ABORT, 'not allowed')` in a `BEFORE INSERT` trigger → `.constraintViolation(message: "not allowed")`; the underlying `LoomError` has `sqliteExtended == .constraintTrigger`.
- `byKeyStatementsFailAtPrepareOnDriftedTable` — on a database opened with LoomCore alone (double-quoted strings on), with tables that lack the key column or the version column: `find`, `exists`, `update(row)`, a patch with `expectedVersion`, an empty patch with `expectedVersion` and `delete(id)` each throw a `LoomError` whose message starts with `no such column:`, and no row of the table is changed or deleted (`01` §5 rule 1).
- `nilSQLDefaultMeansDefaultOnCreate` — `insert(AuditEntry(…, createdAt: nil, …))` stores a timestamp, not `NULL`; so does the insert branch of `upsert`.
- `upsertConflictWritesBoundValue` — set `created_at` to `NULL` with a patch, fetch, `upsert(row)` → stored `created_at` is still `NULL` and `payload` is updated; `upsertSQL` contains `"created_at" = ?2` and binds four values.
- `updateRowWritesAllUpdatableColumns` — change `size` and `count`, `update(row)` → returned row and `find` agree; `userID` unchanged when the same.
- `updateRowMissingThrowsNotFound` — delete, then `update(row)` → `.notFound(entity: "user_file", id: "\(row.id)")`; the recording has no `existsByIDSQL` for an unversioned type.
- `updateFalseColumnIgnored` — `update(entry)` with a changed `actor` → stored `actor` unchanged.
- `upsertInsertsThenUpdates` — `upsert(row)` twice with a changed `size` → one row, second `size`.
- `upsertNonKeyUniqueThrows` — table with `@Column(unique: true) var email` → `upsert` of a different key with an existing email → `.uniqueViolation(columns: ["email"])`.
- `upsertDoNothingFallsBackToSelect` — a table whose only non-key column is `update: false` → `upsertSQL` contains `DO NOTHING` and `upsertUpdatesOnConflict == false`; `upsert` of an existing key returns the stored row.
- `upsertFormComesFromTheFlag` — for every fixture type, `T.upsertUpdatesOnConflict` equals `T.upsertSQL.contains("DO UPDATE SET")`: `true` for `User`, `UserFile`, `AuditEntry`, `Membership` and `counter`, `false` for `Favorite`, `Stamp` and the `update: false`-only table. With a trigger `BEFORE INSERT ON "stamp" BEGIN SELECT RAISE(IGNORE); END`, `upsert(stamp)` returns the stored row for an existing key and throws `.notFound` for a new one (§6.1 rule 7, the row for a type whose `upsertUpdatesOnConflict` is `false`); the `DO UPDATE` side of the same trigger is `triggerSkippedInsertThrowsUnsupported`. Two hand-written conformances on one table pin that the constant alone decides (§6.7 rule 4): both have a real `UPDATE` as `updateSQL` and the same `DO NOTHING` text as `upsertSQL`; the one whose constant is `false` returns the stored row from `upsert` of an existing key, the one whose constant is `true` throws `.unsupported` and records no `selectByIDSQL`.
- `saveIsUpsert` — same observable behaviour and same SQL text.
- `upsertWithColumnNamedExcluded` — a table with a column named `excluded`: `upsert` of an existing key stores and returns the new value of that column (`"excluded" = "excluded"."excluded"` is the proposed value). A *table* named `excluded` does not compile (`01` §11, `tableNamedExcluded`); a raw-SQL check in the same test pins why: on a hand-created table `"excluded"`, the upsert text returns the old row and changes nothing.
- `nothingToUpdateStatementsAreValid` — for `Favorite` (§5.6) and for the `update: false`-only table of `upsertDoNothingFallsBackToSelect`, each of the seven static statements is executed once against a migrated database and none fails to prepare; `Favorite.updateSQL == Favorite.selectByIDSQL`; no static statement of any example type contains `SET WHERE`.
- `updateRowWithNothingToUpdateReadsStoredRow` — `update(favorite)` of a stored row returns it; the recording holds exactly one statement, a `SELECT`, and no `UPDATE`; `sqlite3_total_changes` (read through `withUnsafeHandle`) is unchanged, a `Database.Service` subclass sees no `rowDidChange`, and a running observation of `Favorite` emits nothing new. For the `update: false`-only table, `update(row)` with a changed `update: false` value returns the stored value, not the argument's.
- `updateRowWithNothingToUpdateMissingThrowsNotFound` — after `delete`, `update(favorite)` → `.notFound(entity: "favorite", id:)`; no `existsByIDSQL` in the recording.
- `updateRowWithNothingToUpdateOnReadOnlyDatabase` — on a file database reopened with `readOnly: true`, `update(favorite)` returns the row while `insert` of a new one throws `LoomError` `.readOnly`.
- `versionOnlyTypeStillUpdates` — a table `counter` whose columns are the key and a version column: `updateSQL` is `UPDATE "counter" SET "revision" = "counter"."revision" + 1 WHERE "counter"."id" = ? AND "counter"."revision" = ? RETURNING …`; `update(row)` twice with the first value → second call `.staleEntity`.
- `emptyPatchType` — `Favorite.Patch()` has `assignments == []`; `update(Favorite.self, id:) { _ in }` returns the stored row with one `SELECT`; `Favorite.upsertUpdatesOnConflict == false`; `upsert(favorite)` of an existing key records `DO NOTHING` followed by `selectByIDSQL`.
- `deleteByIDReturnsBool` — `true` once, then `false`.
- `deleteRowUsesKeyOnly` — a row with changed non-key columns still deletes.
- `deleteRestrictThrowsForeignKey` — `delete(User.self, id:)` with files → `.foreignKeyViolation`; row still present. The underlying `LoomError`, captured with a raw `db.exec` of the same `DELETE`, has `sqliteExtended == .constraintTrigger` (1811), while a raw insert with a dangling `user_id` has `.constraintForeignKey` (787): the test pins both, so a mapping that handles only 787 fails here.
- `deleteIDsCompositeUsesValuesList` — `delete(Membership.self, ids:)` records `IN (VALUES (?, ?), (?, ?))` and returns the number of rows removed.
- `deleteIDsAcceptsSendableCollections` — called with an array, a `Set`, an `ArraySlice` and a dictionary's `keys` from a nonisolated `Sendable` type.
- `findRequireExists` — `find` loads `file` and `attributes`; `require` throws `.notFound` with `entity == "user_file"` and `id == "UserFile#…"`; `exists` executes only `existsByIDSQL`.
- `findTransactionRule` — `find(UserFile.self, id:)` outside a transaction records `BEGIN DEFERRED TRANSACTION`, three statements and `COMMIT TRANSACTION`; inside `read {}` and inside `write {}` the recording of the `find` call alone holds the three statements and nothing that starts with `BEGIN` or `SAVEPOINT`; `find(User.self, id:)` records one statement and nothing else.
- `noKeyTableInserts` — `LogLine.Draft` inserts and returns the row.
- `everyWriteUsesQueryWithReturning` — the recording of the whole suite has no `INSERT`, `UPDATE` or `DELETE` without `RETURNING` other than the by-key deletes (`deleteByIDSQL` and the `IN`-list statements of `delete(ids:)`).
- `writesRunInsideCached` — a second `insert` leaves `statementStatistics.prepares` unchanged and raises `cacheHits` by one.
- `failedWritesDoNotLeakValues` — the sentinel `"S3NTINEL-7f3a"` is bound as a non-key column value into an insert that fails four ways (duplicate unique column, `CHECK`, `NOT NULL` on a drifted column, unknown foreign key), into a failing `update(row)` and a failing patch. For every thrown error, `errorDescription`, `localizedDescription`, `String(describing:)` and `String(reflecting:)` do not contain the sentinel, and neither does anything Loom logged during the test (log capture, DEBUG build). The same insert with the sentinel as the primary key of a `String`-keyed table, followed by `require` of a missing key, does show it in `.notFound`: the documented exception (`11` requirement 7).
- `jsonEncodingFailurePropagates` — inserting a draft whose `JSON<Double>` column holds `.nan` throws `EncodingError`, not `LoomORMError`; nothing was executed.
- `returnedRowDecodeFailureLeavesTheWrite` — a file database with a table `job` (`size INTEGER`, `status TEXT` read as a `String`-backed `enum`) and one row whose `status` raw SQL has set to a text no case has (§6.1 rule 8). Outside a transaction scope, `db.update(id) { $0.size = .set(9) }` throws `LoomError.core(.typeMappingFailed)` and no `LoomORMError`; a raw `SELECT "size"` on the same database and on a second connection to the file both return `9`; a `Database.Service` subclass saw one `rowDidChange` and one `connectionWillCommit`; the recording holds the `UPDATE` and no transaction statement. The same call inside `write {}`, with the error leaving the block: `size` is unchanged afterwards and the recording ends with `ROLLBACK TRANSACTION`. With the error caught inside the block, the block commits and `size` is `9`. `update(row)` and `upsert(row)` on a variant whose `status` column is `update: false` behave like the patch. On an empty table of a variant whose `status` column is `insert: false` with a database default no case has, `insert(draft)` throws `typeMappingFailed` and `SELECT COUNT(*)` is `1`; on another empty table of that variant, `insert(contentsOf:)` of three drafts throws and leaves `0` rows. A JSON-valued column whose stored text does not match the property type gives the same results with `DecodingError`, and a `NULL` in a column the model declares non-optional gives them with `LoomError.core(.nullValue)`.
- `checkViolationMapped` — `insert(Tag.Draft(ownerID: u.id, label: "", …))` → `.checkViolation`; `insertIfAbsent` of the same draft throws `.checkViolation` too and stores nothing (§6.2 rule 7).
- `insideWriteBlockIsSavepoint` — `write { insert; insert(contentsOf:) throwing }` with the inner error caught → the first insert is committed, the batch is not.

**`PatchTests`**
- `singleFieldPatchSQL` — `{ $0.size = .set(4096) }` renders exactly the §5.3 text and binds `4096`, then the id.
- `declarationOrderIndependentOfAssignmentOrder` — `{ $0.count = …; $0.size = … }` renders `"size" = ?, "count" = ?`.
- `setNilWritesNull` — `AuditEntry` `{ $0.createdAt = .set(nil) }` → stored `NULL`, returned `createdAt == nil`.
- `unsetLeavesColumn` — a patch with every field `.unset` → no `UPDATE` prepared; returns the current row; `.notFound` when missing.
- `representationConversion` — `payload` patch binds JSON text; `createdAt` binds `TextDate` text.
- `keyColumnsAbsent` — `Membership.Patch` has only `role` (compile-time: `\Membership.Patch.userID` does not exist; runtime: `assignments` of a full patch has one entry).
- `updateFalseAbsent` — `AuditEntry.Patch` has no `actor`.
- `patchValueOverload` — `update(id, patch)` with a prebuilt `UserFile.Patch` equals the closure form.
- `explicitTypeOverloadForCompositeKey` — `update(Membership.self, id: m.id) { $0.role = .set("admin") }`.
- `entityIDOverloadInfers` — `db.update(created.id) { $0.size = .set(1) }` compiles and returns `UserFile`.
- `sharedKeyClosureAddressesTheIdsOwner` — fixtures `File` and `@Table struct FileNote { var id: File.ID; var text: String }` with one row each under the same key: `db.update(note.id) { $0.path = .set("x") }` returns a `File`, records `UPDATE "file" …` and leaves `file_note` unchanged; `db.update(FileNote.self, id: note.id) { $0.text = .set("y") }` returns a `FileNote`, records `UPDATE "file_note" …` and leaves `file` unchanged; the patch-value form with a `FileNote.Patch` (`var p = FileNote.Patch(); p.text = .set("z"); db.update(note.id, p)`) addresses `file_note`. `CompileFailTests`: `let _: FileNote = try await db.update(note.id) { $0.path = .set("x") }` and `db.update(note.id) { $0.text = .set("x") }` do not compile (§6.14).
- `buildRunsInCallerIsolation` — from a `@MainActor` function, `db.update(id) { $0.size = .set(model.size + box.value) }` compiles, where `model` is `@MainActor`-isolated and `box` is a non-`Sendable` local class instance; inside `build`, `MainActor.assertIsolated()` passes.
- `patchMissingRowThrowsNotFound`.
- `patchConstraintMapped` — `{ $0.userID = .set(unknownUser) }` → `.foreignKeyViolation`.
- `fieldHasNoNilLiteral` — `patch.createdAt = nil` must not compile (`CompileFailTests`, `03` §11).
- `fieldEquatableAndMap` — `Field<Int>.set(1) == .set(1)`, `.unset.map { $0 + 1 } == .unset`.
- `fieldStates` — `Field<Int>` has two states (`.unset`, `.set(v)`); `Field<Int?>` distinguishes three outcomes (`.unset`, `.set(nil)`, `.set(v)`) and `.set(nil) != .unset`.
- `cacheVariantsBounded` — 300 distinct patch shapes on a 9-column table never fail and the cache size stays ≤ 256.

**`OptimisticLockingTests`**
- `insertStartsAtZero` — `insert(AuditEntry.Draft(…)).revision == 0`.
- `updateRowIncrements` — `update(row).revision == 1`; SQL bound `0` as the last parameter.
- `staleRowThrows` — `a = insert(…)`; `b = update(a)`; `update(a)` → `.staleEntity(entity: "audit_log", id: "AuditEntry#1")`; `update(b)` succeeds.
- `missingVersionedRowThrowsNotFound` — delete then `update(row)` → `.notFound`; both `updateSQL` and `existsByIDSQL` were prepared.
- `probeExactInsideWrite` — inside `write {}`, the recording, taken with `allTasks: true` while a second task writes to the same table, shows `updateSQL` and `existsByIDSQL` between `BEGIN IMMEDIATE TRANSACTION` and `COMMIT TRANSACTION`, with no statement of the other task between them.
- `patchBumpsWithoutCheck` — `update(id) { $0.payload = … }` → `revision + 1`; the SQL holds `"revision" = "audit_log"."revision" + 1` and no `"audit_log"."revision" = ?` predicate.
- `patchWithExpectedVersion` — matching → success and bump; mismatching → `.staleEntity`; missing row → `.notFound`.
- `patchStaleMakesFullRowUpdateStale` — patch after a fetch; `update(fetchedRow)` → `.staleEntity`.
- `emptyPatchWithExpectedVersion` — matching → current row, no bump; mismatching → `.staleEntity`; the rendered select carries `AND "audit_log"."revision" = ?`.
- `expectedVersionOnUnversionedTypeThrowsUnsupported` — `update(userFile.id, expectedVersion: 0) { … }` → `.unsupported`, no statement prepared.
- `upsertIncrementsOnConflict` — `upsert(row)` of an existing key → `revision + 1` regardless of `row.revision`; of a new key → `0`.
- `deleteIgnoresVersion` — stale row deletes.
- `ddlHasNotNullDefaultZero` — `AuditEntry.schema.createTableSQL()` contains `"revision" INTEGER NOT NULL DEFAULT 0`.

**`ConflictPolicyTests`**
- `insertDuplicateUUIDKey` — same `Draft` twice → `.uniqueViolation(table: "user_file", columns: ["id"])`; one row.
- `insertDuplicateRowidKey` — `insert(User(id: 1, …))` twice → `.uniqueViolation(columns: ["id"])`.
- `insertIfAbsentReturnsNilOnKeyConflict` — second call `nil`; first row unchanged; the recorded SQL contains `ON CONFLICT DO NOTHING` and no `OR IGNORE`. `insertIfAbsentReturnsNilOnUniqueIndexConflict` — `Tag` with `#Unique<Tag>(\.ownerID, \.label)` and a fresh key → `nil`. `insertIfAbsentThrowsOnForeignKey` — dangling `ownerID` → `.foreignKeyViolation`.
- `insertIfAbsentReturnsNilOnUniqueColumn` — rowid key `nil`, duplicate `email` → `nil`.
- `insertIfAbsentStillThrowsForeignKey` — unknown `userID` → `.foreignKeyViolation`, not `nil`.
- `abortLeavesEnclosingTransactionIntact` — `write { insert(a); try? insert(aDuplicate); insert(b) }` → `a` and `b` committed.
- `noOrReplaceAnywhere` — every static SQL constant of every example type is asserted not to contain `OR REPLACE`; the recording of the whole suite contains none.
- `upsertDoesNotCascade` — a `UserFile` with `Attributes` children (`onDelete: .cascade`) is upserted → children survive, rowid unchanged.
- `constraintErrorsCarryTableAndColumns` — `Tag` with `#Unique<Tag>(\.ownerID, \.label)` → a duplicate pair throws `.uniqueViolation(table: "tag", columns: ["owner_id", "label"])`.
- `nonConstraintErrorsPropagate` — read-only database → `LoomError` `.readOnly` from `insert`, unwrapped.

**`BatchInsertTests`**
- `emptyArrayNoStatementNoTransaction` — `insert(contentsOf: [])` → `[]`; the recording is empty (no `BEGIN IMMEDIATE TRANSACTION` either) and `statementStatistics` is unchanged.
- `returnsRowsInInputOrder` — 50 drafts with distinct sizes → `result.map(\.size) == input.map(\.size)`.
- `rowidKeysAssignedSequentially` — 10 `User.Draft`s → ids `1…10` in order.
- `oneImmediateTransaction` — the recording is `BEGIN IMMEDIATE TRANSACTION`, one `insertSQL` per draft, `COMMIT TRANSACTION`; a `Database.Service` subclass sees exactly one `transactionWillBegin`.
- `oneStatementPerDraftOneCacheEntry` — 100 drafts → 100 executions of the same SQL text; `statementStatistics.prepares` rises by one, the transaction statements around the batch not being counted.
- `failureRollsBackAll` — the 7th of 10 drafts violates a unique constraint → `.uniqueViolation`; zero rows stored; the recording ends with `ROLLBACK TRANSACTION` and holds no `COMMIT TRANSACTION`.
- `savepointWhenNested` — `write { insert(a); try? insert(contentsOf: [ok, bad]); insert(b) }` → `a`, `b` stored, neither batch row; the recording has one `BEGIN IMMEDIATE TRANSACTION`, exactly one statement with the prefix `SAVEPOINT `, after it one `ROLLBACK TO SAVEPOINT <name>` and one `RELEASE SAVEPOINT <name>` with that statement's name, and one `COMMIT TRANSACTION` at the end.
- `cancellationLeavesNothing` — cancel the task mid-batch (a draft whose insert awaits a gate) → `CancellationError`; zero rows.
- `largeBatchNoChunking` — 5 000 drafts succeed in one transaction; no `IN` or multi-row `VALUES` statement appears.
- `busyAtBeginThrowsBeforeAnyInsert` — second connection holds the write lock; `busyTimeout = .milliseconds(50)` → `LoomError` `.busy`; no draft statement prepared.

## 12. Open questions

1. **Version check on `delete`.** Proposed default: none, as specified. Alternative: `delete(_ row:)` adds `AND "t"."v" = ?` and throws `.staleEntity`; `delete(type, id:)` stays unchecked. Decide after the first consumer app.
2. **`upsert` and the row's version.** Proposed default: ignore and bump (specified). Alternative: `DO UPDATE … WHERE "t"."v" = ?` with `.staleEntity` on an empty result — but an empty result is then ambiguous with `DO NOTHING`, and `upsert` is meant for "write what I have".
3. **Memoising patch SQL.** Proposed default: concatenate per call (specified). If profiling shows the join on the hot path, cache the text per `(table, column set, versioned)` in a small per-type dictionary on `DatabaseActor`.
4. **`insertIfAbsent` returning the existing row.** Proposed default: `nil` (specified); the row would need a second select and a unique-column lookup that the key does not give. A `findOrInsert(_:)` built on `insertIfAbsent` + `find` is a candidate for `06`.
5. **Multi-row `VALUES` for bulk inserts.** Proposed default: no (§10). Revisit with LoomBench numbers for 10 000-row batches.
6. **Creating a `NULL` in a nullable column with a `.sql` default.** Not possible through `Draft` or `insert(row)` (§6.2 rule 4). Proposed default: keep; the combination is rare, and the alternative, a draft field that tells "use the default" apart from "store `NULL`" (a `Field<Date?>` in the draft), would put `Field` on the insert path. A macro warning for "optional property with a `.sql` default" is a candidate if it turns out to surprise people.
7. **`isolation:` in the closure-form signatures.** The parameter shows up in code completion although callers never write it. Proposed default: keep; the alternative, a `@Sendable` closure run on `DatabaseActor`, rejects `{ $0.size = .set(self.size) }` from a `@MainActor` type.
8. **Unused results.** No write method is `@discardableResult`, so a call whose row, `Bool` or count is not used is written `_ = try await db.update(…)`, or the compiler warns. Decided (project owner, 2026-12-24): keep, for every write method. For `insert`, `insertIfAbsent`, `update`, `upsert` and `save` the returned row is the only place the assigned key, the defaults and the new version appear. The three `delete` methods stay unmarked as well; marking them `@discardableResult` was the alternative and is not taken. The examples in the specs assign or discard explicitly.
9. **Telling a trigger-skipped update from a missing row.** An unchecked update that a `BEFORE UPDATE` trigger skips with `RAISE(IGNORE)` reports `.notFound` for a row that exists (§6.1 rule 7). Decided (project owner, 2026-12-24): keep; the alternative runs `existsByIDSQL` after every empty unchecked update, a second statement on the path §6.4 rule 1 keeps to one, for schemas that use a rarely used trigger feature.
10. **A write whose returned row cannot be decoded.** The statement has executed when the row is decoded, so outside a transaction scope the write is committed although the method throws (§6.1 rule 8). Proposed default: document it, as specified; a caller who needs all or nothing wraps the write in `write {}`. Alternative: every row write opens a savepoint or a transaction of its own so that the failure rolls back, at the price of two more statements per write, which gives up `00` Goal 3 for the by-key path. Decided (project owner, 2026-12-24): document it; no savepoint.

Resolved since the first draft:

- **`Draft: Equatable`.** Not generated; users add the conformance (§4.1).
- **`Draft(_ row:)` versus `Draft(from:)`.** `init(_ row:)` everywhere.
- **Skipping the probe for unchecked updates.** Specified in §6.4 rule 1; `11` §6.4 says the same.
- **`insert: false` columns in `DO UPDATE SET`.** Excluded; `01` §5 rule 6 says the same.
- **`upsert` overwriting a stored `NULL` with a `.sql` default.** Fixed by numbered placeholders (§6.7 rule 3).
- **Where `build` runs.** In the caller's isolation (§6.13 rule 1); the first draft claimed that without a mechanism.
- **Unqualified key and version predicates.** Qualified (§5, `01` §5 rule 1); on a connection that still reads unknown double-quoted names as strings, the unqualified forms matched every row or none instead of failing.
- **Insert shapes without a valid statement.** Refused by the macro (§4.1, requirement 22).
- **What a returned row is when triggers exist.** §6.1 rules 6 and 7.
- **`db.update(note.id) { … }` on a table keyed with another record's id.** Addresses the other record; documented and tested (§6.14).
