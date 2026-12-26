# 05 — Relationships

## 1. Purpose

A relationship is a property on a record that holds another record (`var file: File?`) or a list of records (`var attributes: [Attributes]`). It is not a column. Loom infers relationships from the shape of the declaration at macro time, resolves the cross-type details (target table, primary key, inverse foreign key) at runtime, and fills them eagerly, one level deep, with batched `IN` queries that run inside the parent fetch's transaction. There is no lazy loading, no faulting, no proxy object, and no cascade performed by Loom; a fetched row is a complete, `Sendable` value.

## 2. Requirements

**Classification (macro time)**

1. `@Table` MUST classify a stored property `var x: X?` as a to-one relationship when exactly one sibling stored property has the written type `X.ID` or `X.ID?` (`Optional<X.ID>`), or when it carries `@Relation(via:)`. The match is textual on the type syntax and does not depend on `@Column(references:)`.
2. `@Table` MUST emit an error when two or more sibling properties are typed `X.ID` / `X.ID?` and the property has no `@Relation(via:)`.
3. `@Table` MUST classify `var x: X?` with zero candidate siblings as a nullable column.
4. `@Table` MUST emit an error for a non-optional `var x: X` when a sibling is typed `X.ID` / `X.ID?`.
5. `@Table` MUST classify a stored property typed `[X]` (or `Array<X>`) without `@Column` as a to-many relationship. With `@Column` it is a JSON column (`01-models-and-macros.md`).
6. `@Table` MUST accept `@Relation(via:)` only on a to-one property and `@Relation(inverse:)` only on a to-many property. Both arguments MUST be rooted, one-component key-path literals; the macro MUST check that `via:` is rooted at the enclosing type (or `Self`) and names a sibling column, and that `inverse:` is rooted at the element type of the property.
7. Relationship properties MUST be `var`, MUST have no initializer other than the canonical default (`= nil`, `= []`), and MUST NOT carry `@Column` or `@Transient`.
8. Relationship properties MUST be excluded from `Columns`, `Draft`, `Patch`, `columnNames`, `selectList`, `schema`, `foreignKeys`, and every generated SQL string and binder.
9. `@View` MUST NOT load relationships in 1.0. A view property that the rules of §4.4 would classify as a relationship MUST be an error (`relation.onView`), not a column and not a silently unloaded property. `@Relation` inside a `@View` is an error.

**Resolution (runtime)**

10. `RelationshipLoader.loadToMany` MUST resolve the child's foreign key by filtering `Child.foreignKeys` for `target == Parent.self`; exactly one match is used, zero throws `.unresolvedRelationship`, more than one throws `.ambiguousRelationship`.
11. When `inverse` is given, the loader MUST use the descriptor whose `keyPath == inverse` and whose `target == Parent.self`, and throw `.unresolvedRelationship` otherwise.
12. Resolution MUST happen at most once per `(Parent, Child, inverse)` triple per process and MUST be cached on `DatabaseActor`.
13. In DEBUG builds `Migrator.migrate` MUST resolve every relationship of every table in the migrator's `schema` as part of schema validation and fail with the same errors a fetch would throw (`09-schema-and-migrations.md` §6.4 rule 29).

**Loading**

14. `fetch()`, `fetchOne()`, `find(_:id:)`, `require(_:id:)`, `find(_:ids:)`, observation refetches and `Live` refreshes MUST load relationships of the fetched record type. `insert`, `update`, `upsert`, `save`, projections (`select`, `selectAll`), raw `fetch(_:as:)` and `excludingRelationships()` MUST NOT.
15. Loading MUST use select-in batches: distinct keys collected in parent order, bucketed and chunked at 500, bound as parameters, decoded with the child's `read(from:startingAt:)`.
16. Loading MUST preserve the parent order and MUST order children by the child's primary key, or by `rowid` when the child table has none.
17. Loading MUST issue no statement for an empty parent list or when every key is `nil`.
18. Loading MUST run inside the same deferred transaction as the parent statement so that parents and children come from one snapshot. When the calling task is already in a transaction, the fetch MUST use it as it is and MUST NOT open a savepoint.
19. Loading MUST be one level deep: children are returned with their own relationship properties at `nil` / `[]`.
20. A fetch of `n` parents with `R` relationships MUST execute at most `1 + Σ_r ⌈k_r / 500⌉` statements, where `k_r ≤ n` is the number of distinct non-nil keys of relationship `r`.
21. Parent writes MUST ignore relationship properties. Children are written through their own type. Deletion cascades come only from the schema's `onDelete` action.
22. `select(\.file)` MUST NOT compile: `Columns` has no member for a relationship.

**SHOULD / MAY**

23. The loader SHOULD pad the last chunk to a fixed bucket size so that the number of distinct statement texts per relationship stays bounded (≤ 10).
24. A future `include(\.file.owner)` MAY add deeper loading; `@Relation(order:)` MAY add child ordering. Both are roadmap items and MUST NOT be assumed by 1.0 code.

**Self-references**

25. `@Table` and `@View` MUST emit `relation.selfToOne` for a stored property whose written type is the enclosing type or its optional. A to-one relationship from a type to itself is not expressible, because a struct cannot store a value of its own type; a to-many self-reference (`var children: [Node]`) MUST work (§6.3 rule 8, §6.7).

**Statement text**

26. The child statements MUST be rendered by the one by-key `IN` renderer that `find(ids:)` and `delete(ids:)` use (`02-identifiers.md` §6.7 rule 6): `WHERE "<t>"."<col>" IN (?, …)`, or `WHERE ("<t>"."<a>", "<t>"."<b>") IN (VALUES (?, ?), …)`, with no parentheses around the predicate. A to-one batch over a key and a `find(ids:)` of the same size MUST have the same text.

## 3. Public API

```swift
import LoomCore

/// Marks a relationship property and resolves ambiguity.
///
/// `via:` names the sibling foreign-key property of a to-one relationship.
/// `inverse:` names the foreign-key property on the child type of a to-many relationship.
/// Both are rooted key-path literals with one component. The macro reads them as syntax:
/// it checks the root, and uses the final component (`via:`) or copies the literal (`inverse:`).
/// The attribute is an error on a property that is not a relationship.
///
/// ```swift
/// @Relation(via: \Revision.previousFileID) var previous: File?     // or \Self.previousFileID
/// @Relation(inverse: \Document.authorID) var authored: [Document]
/// ```
///
/// A root-less key path (`\.fileID`) does not compile here: the parameter type `AnyKeyPath?`
/// gives the compiler no root to infer (§4.3).
@attached(peer)
public macro Relation(via: AnyKeyPath? = nil, inverse: AnyKeyPath? = nil) =
  #externalMacro(module: "LoomMacros", type: "RelationMacro")

/// Eager loading of one-level relationships with select-in batches.
///
/// All entry points are `@DatabaseActor`, issue statements through `db.cached {}`, and assume
/// the caller holds the transaction that produced `rows` (every Loom fetch path does).
public enum RelationshipLoader {
  /// Maximum number of keys bound by one `IN` list.
  public static let chunkSize = 500

  /// Bucket sizes the last chunk is padded to, so each relationship produces at most ten
  /// distinct statement texts. Padding repeats the last key; duplicates in `IN` are harmless.
  public static let buckets: [Int] = [1, 2, 4, 8, 16, 32, 64, 128, 256, 500]

  /// Fills a to-one relationship whose foreign key is non-nullable.
  ///
  /// Collects `rows[i][keyPath: foreignKey]` in order, deduplicates, runs
  /// `SELECT <C.selectList> FROM "<c>" WHERE "<c>"."<pk>" IN (…)` per chunk, indexes the
  /// result by `C.ID`, and assigns `rows[i][keyPath: into] = index[key]`. A key with no
  /// matching row (possible when `foreign_keys` was off at write time, or for a
  /// `references: .none` column) yields `nil`. `C` is any `Identified` record: a table, or a
  /// view with a key.
  @DatabaseActor
  public static func loadToOne<P: Record, C: Identified>(
    _ rows: inout [P],
    into: WritableKeyPath<P, C?>,
    foreignKey: KeyPath<P, C.ID>,
    target: C.Type,
    on db: Database
  ) async throws

  /// Fills a to-one relationship whose foreign key is nullable. Parents with a `nil` key are
  /// assigned `nil` without a lookup; when every key is `nil` no statement runs.
  @DatabaseActor
  public static func loadToOne<P: Record, C: Identified>(
    _ rows: inout [P],
    into: WritableKeyPath<P, C?>,
    foreignKey: KeyPath<P, C.ID?>,
    target: C.Type,
    on db: Database
  ) async throws

  /// Fills a to-many relationship.
  ///
  /// Resolves the child's foreign key to `P` (see §6.3), collects distinct parent IDs in
  /// order, runs `SELECT <C.selectList> FROM "<c>" WHERE "<c>"."<fk>" IN (…) ORDER BY <order>`
  /// per chunk, groups the children by the foreign-key value read through the descriptor's
  /// key path, and assigns `rows[i][keyPath: into] = groups[rows[i].id] ?? []`. `<order>` is the
  /// child's primary key (`C.schema.primaryKey`), or `"<c>"."rowid"` when the child has none.
  ///
  /// - Parameters:
  ///   - inverse: `nil` to resolve by target type; otherwise the child's foreign-key key path
  ///     (`\Document.authorID`) when the child has several foreign keys to `P`.
  ///   - property: the Swift name of the relationship property, for error messages. The macro
  ///     passes it as a string literal.
  /// - Throws: `LoomORMError.unresolvedRelationship`, `LoomORMError.ambiguousRelationship`.
  @DatabaseActor
  public static func loadToMany<P: Identified, C: TableRecord>(
    _ rows: inout [P],
    into: WritableKeyPath<P, [C]>,
    child: C.Type,
    inverse: AnyKeyPath?,
    property: String,
    on db: Database
  ) async throws

  /// Resolves every relationship of every table in `schema` without issuing SQL.
  ///
  /// Calls `loadRelationships(into: &[], on: db)` for each table type; resolution precedes
  /// the empty check, so unresolved or ambiguous relationships throw here. `validateSchema`
  /// calls this in DEBUG (`09-schema-and-migrations.md` §6.4 rule 29).
  @DatabaseActor
  public static func validate(_ schema: Schema, on db: Database) async throws
}
```

Declared elsewhere and used here:

- `Record.hasRelationships` and `Record.loadRelationships(into:on:)` are protocol requirements with defaults (`false`, no-op), declared in `01-models-and-macros.md` §3.3. `hasRelationships` has to be a requirement: fetch paths read it through a generic parameter, and a member that exists only in a protocol extension would always yield the default there.
- `ForeignKeyDescriptor` (`columns`, `column`, `target`, `keyPath`, `nullable`) is declared in `02-identifiers.md` §3. Only foreign keys inferred from typed IDs have a descriptor.

## 4. Macro expansion

`@Relation` is a marker: its own expansion is empty. `@Table` reads it from the member list. The parts of the `@Table` expansion that relationships affect, for the running example (the complete expansion is `01-models-and-macros.md` §4.1; this is an excerpt of it):

Input:

```swift
@Table
struct UserFile {
  typealias RawID = UUID
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
  var total: Int { size * count }
  var file: File?
  var attributes: [Attributes]
}
```

Generated members:

```swift
  init(
    id: ID,
    userID: User.ID,
    fileID: File.ID,
    size: Int,
    count: Int,
    file: File? = nil,
    attributes: [Attributes] = []
  ) {
    self.id = id
    self.userID = userID
    self.fileID = fileID
    self.size = size
    self.count = count
    self.file = file
    self.attributes = attributes
  }

  struct Columns: Loom.ColumnNamespace { /* id, userID, fileID, size, count — no file, no attributes */ }
  struct Draft: Loom.DraftProtocol { /* id, userID, fileID, size, count */ }
  struct Patch: Loom.PatchProtocol { /* userID, fileID, size, count */ }
```

Generated extension:

```swift
extension UserFile: Loom.Record {
  static let tableName: String = "user_file"
  static let columnNames: [String] = ["id", "user_id", "file_id", "size", "count"]
  static let columns: Columns = Columns(qualifier: "user_file")
  static let selectList: String =
    #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#

  @LoomCore.DatabaseActor
  static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> UserFile {
    UserFile(
      id: try ID.column(of: stmt, at: &index),
      userID: try User.ID.column(of: stmt, at: &index),
      fileID: try File.ID.column(of: stmt, at: &index),
      size: try Int.column(of: stmt, at: &index),
      count: try Int.column(of: stmt, at: &index),
      file: nil,
      attributes: []
    )
  }

  static let hasRelationships: Bool = true
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [UserFile], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.attributes, child: Attributes.self, inverse: nil, property: "attributes", on: database)
  }
}
```

Relationship calls are emitted in declaration order. `hasRelationships` and `loadRelationships` are omitted entirely when the type has no relationships, so the protocol defaults (`false`, no-op) witness the requirements.

### 4.1 `@Relation(inverse:)`

Input:

```swift
@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
  @Relation(inverse: \Document.authorID) var authored: [Document]
  @Relation(inverse: \Document.editorID) var edited: [Document]
}
```

Generated calls. The macro checks that the root (`Document`) is the element type of the property as written, and copies the literal:

```swift
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [User], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.authored, child: Document.self, inverse: \Document.authorID, property: "authored", on: database)
    try await Loom.RelationshipLoader.loadToMany(
      &rows, into: \.edited, child: Document.self, inverse: \Document.editorID, property: "edited", on: database)
  }
```

### 4.2 `@Relation(via:)` with two candidates

Input:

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

Generated calls. The macro checks that the root is the enclosing type (`Revision` or `Self`), takes the final component, and the compiler selects the nullable overload from the sibling's type:

```swift
  @LoomCore.DatabaseActor
  static func loadRelationships(into rows: inout [Revision], on database: LoomCore.Database) async throws {
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
    try await Loom.RelationshipLoader.loadToOne(
      &rows, into: \.previous, foreignKey: \.previousFileID, target: File.self, on: database)
  }
```

### 4.3 Key-path spelling

| Spelling | Result |
|---|---|
| `@Relation(via: \Revision.fileID)` | accepted |
| `@Relation(via: \Self.fileID)` | accepted; `Self` is the enclosing type |
| `@Relation(inverse: \Document.authorID)` | accepted |
| `@Relation(via: \.fileID)` | compiler error: `cannot infer key path type from context; consider explicitly specifying a root type` |
| `@Relation(via: \File.id)`, `@Relation(inverse: \User.id)` | macro error `relation.keyPathRoot` |
| `@Relation(via: \Revision.file.id)` | macro error `relation.keyPathShape` |

The compiler type-checks the argument against `AnyKeyPath?` before the macro runs, so a misspelled property is an ordinary compiler error at the attribute. The three accepted rows and the rejected root-less row were compiled with Swift 6.4 against a member macro that generates `ID` and `Columns` for the same types; an attribute on a member may refer to the enclosing type's members, which an attribute on the type itself may not (`01-models-and-macros.md` §3.5).

### 4.4 Classification rules

**Self-reference pre-check.** Before the table is applied, a stored property whose written type is the enclosing type, bare or optional (`Node`, `Node?`, `Optional<Node>`, `Self`, `Self?` inside `Node`), is the error `relation.selfToOne`, whatever attributes it carries. A struct cannot have a stored property of its own type, so no row of the table could give such a property a meaning: not a to-one relationship (rule 6 would otherwise select it next to `parentID: Node.ID?`), not a column, not a transient. The compiler reports the same declaration as `value type 'Node' cannot have a stored property that recursively contains it`; the macro's diagnostic appears next to it and says what to write instead (§6.7 rule 2). `[Node]` is not affected: an array stores its elements out of line, and rule 3 classifies it. The check is textual like the rest: the macro compares the written type with the enclosing type's name, simple or qualified by the types it is nested in, and with `Self`. A spelling it cannot recognise (a type alias for the enclosing type) gets the compiler's message only.

Applied to each remaining stored property of a `@Table` type, in order; the first matching rule wins.

| # | Declaration shape | Result |
|---|---|---|
| 1 | `@Transient` | transient (`01-models-and-macros.md`) |
| 2 | `@Column` present, any type | column (`@Column var tags: [String]` is a JSON column; `@Column var blob: File?` is a column of a `Bindable` type) |
| 3 | written type is `[X]` or `Array<X>` | to-many relationship to `X` |
| 4 | written type is `[X]?` / `Optional<[X]>` | error `relation.optionalArray` |
| 5 | written type is `X?` / `Optional<X>` and `@Relation(via:)` is present | to-one relationship via the named sibling column, whatever that sibling's written type |
| 6 | written type is `X?` / `Optional<X>` where `X` is a nominal type, and exactly one sibling has written type `X.ID` / `X.ID?` / `Optional<X.ID>` | to-one relationship via that sibling |
| 7 | as 6, but two or more such siblings | error `relation.ambiguousToOne` |
| 8 | written type is `X?` with no such sibling | nullable column |
| 9 | written type is non-optional `X` and a sibling is typed `X.ID` / `X.ID?` | error `relation.nonOptionalToOne` |
| 10 | anything else | column |

"Textual" means the type syntax after trimming trivia and normalising `Optional<T>` to `T?`. `Models.File?` matches a sibling typed `Models.File.ID`; it does not match `File.ID`. Rule 5 is the way out when the spellings differ or when the key is typed through an alias (`var usage: FileUsage?` loaded through a sibling `fileID: File.ID`, because `FileUsage.ID` *is* `File.ID`, `02-identifiers.md` §4.6): the macro takes the named sibling on trust and the compiler checks the types at the generated call.

The macro never resolves names. Whether `File` is a Loom record is checked by the compiler at the generated `loadToOne(target: File.self)` call, which requires `File: Identified` (error text: `type 'File' does not conform to protocol 'Identified'`) and a `foreignKey` key path whose value is `File.ID` or `File.ID?`. Likewise `loadToMany` requires the child to be a `TableRecord` and the parent to be `Identified`; the macro diagnoses the parent half (`relation.toManyNeedsPrimaryKey`) because it can see the primary key.

`@Relation` applies to a property whose written type has the shape of a relationship, `X?` or `[X]`: it names the foreign key, and it does not make a property of another shape a relationship. On a property that lands on rule 8 or rule 10 the attribute is the error `relation.notARelationship`, whatever its arguments: `@Relation var count: Int`, `@Relation var note: Note?` without a `Note.ID` sibling, and `@Relation(via: \Self.fileID) var usage: FileUsage`, which is not optional and has no sibling typed `FileUsage.ID`, so that neither rule 5 nor rule 9 applies. One case reports a more specific diagnostic instead: `inverse:` on an `X?` property is `relation.inverseOnToOne` (§4.5).

`@Column(references:)` plays no part in classification. A sibling marked `references: .none` still makes `X?` a to-one relationship: loading needs the key value, not the constraint (§6.2 rule 4).

The table's own id is never a sibling candidate. A property typed `ID`, `Self.ID` or `<StructName>.ID` (the key property, or a self-reference column such as `parentID: Node.ID?`) could only be the sibling of a property typed as the enclosing type, and the pre-check has already rejected that property; rules 6, 7 and 9 therefore never count it. A key typed with another record's id is an ordinary candidate: `var id: File.ID` next to `var file: File?` is a to-one relationship through `id`.

**Views.** `@View` runs the same table. A property that lands on rule 3, 5, 6 or 7 is the error `relation.onView`; rule 9 does not apply to views (a non-optional `X` next to an `X.ID` is a column there, and compiles only if `X` is `Bindable`). Views load no relationships in 1.0 (§12).

### 4.5 Diagnostics

| ID | Trigger | Severity | Message |
|---|---|---|---|
| `relation.selfToOne` | the self-reference pre-check of §4.4: a stored property typed as the enclosing type or its optional | error | `'parent' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.` |
| `relation.nonOptionalToOne` | rule 9 | error | `'file' is a to-one relationship to 'File' (sibling 'fileID' is typed 'File.ID') and must be optional. Declare it as 'File?'.` Fix-it: insert `?`. |
| `relation.ambiguousToOne` | rule 7 | error | `'file' is ambiguous: 'fileID' and 'previousFileID' are both typed 'File.ID'. Add '@Relation(via: \Revision.fileID)' to choose the foreign key.` One fix-it per candidate, each inserting the rooted attribute. |
| `relation.optionalArray` | rule 4 | error | `'[X]?' is not a relationship. Use '[X]' for a to-many relationship or add '@Column' for a JSON column.` |
| `relation.viaNotFound` | `@Relation(via: \T.p)` where `p` is not a sibling column property (a relationship, a transient, a computed property, or the property itself) | error | `'p' is not a column of 'Revision'.` |
| `relation.keyPathRoot` | `via:` rooted at a type other than the enclosing one or `Self`; `inverse:` rooted at a type other than the property's element type | error | `'via:' must be rooted at 'Revision' (or 'Self').` / `'inverse:' must be rooted at 'Document', the element type of 'authored'.` Fix-it: replace the root. |
| `relation.keyPathShape` | `via:` / `inverse:` argument is not a key-path literal with exactly one property component | error | `Expected a key path such as '\Revision.fileID'.` |
| `relation.viaOnToMany` | `via:` on a `[X]` property | error | `'via:' applies to to-one relationships; use 'inverse:' for '[Attributes]'.` |
| `relation.inverseOnToOne` | `inverse:` on an `X?` property | error | `'inverse:' applies to to-many relationships; use 'via:' for 'File?'.` |
| `relation.notARelationship` | `@Relation`, with or without arguments, on a stored property of a `@Table` struct that the table of §4.4 makes a column (rule 8 or rule 10), unless `relation.inverseOnToOne` applies to it; `@Relation` on a computed property | error | `'@Relation' applies only to 'X?' with a sibling 'X.ID' or to '[X]' properties.` |
| `relation.conflictingAttributes` | `@Relation` together with `@Column` or `@Transient` | error | `'@Relation' cannot be combined with '@Column' or '@Transient'.` |
| `relation.mustBeVar` | `let file: File?` or `let attributes: [Attributes]` | error | `Relationship properties must be 'var'; Loom assigns them after decoding.` |
| `relation.initializer` | initializer other than `= nil` / `= []` | error | `Relationship properties are filled by loading; remove the initializer or use the default 'nil' / '[]'.` |
| `relation.toManyNeedsPrimaryKey` | `[X]` in a table without a primary key | error | `To-many relationships require a primary key on 'Log'; add 'typealias RawID' and 'var id: ID' or '@Column(primaryKey: true)'.` |
| `relation.onView` | a relationship-shaped property, or `@Relation`, in a `@View` | error | `Views do not load relationships. Keep the 'File.ID' column and fetch 'File' separately, or add '@Column' if '[X]' is a JSON column.` |

## 5. Generated SQL

Statement texts are built once per `(child type, columns, bucket)` and executed through `db.cached {}`; every value is bound. The child statements come from the one renderer of by-key `IN` statements that `find(ids:)` and `delete(ids:)` also use (`inListSQL`, §6.4; `02-identifiers.md` §6.7 rule 6), and their text is exact as shown, on one line: the predicate is `"<t>"."<col>" IN (…)` with no parentheses around it. A to-one batch over a key is therefore the same text as `find(_:ids:)` of the same size and shares its cache entry. The parent statements of §5.1 and §5.3 come from `Query` (`03-query-dsl.md` §5), whose predicates carry the parentheses of LoomCore's expression rendering, and are shown in the normalised form of `00-overview.md` (Conventions).

### 5.1 `db.from(UserFile.self).where { $0.userID == someUser.id }.fetch()`

Assume three rows come back, referencing two distinct files. Keys: `fileID` bucket 2, `id` bucket 4 (three keys padded with the last one).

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

`BEGIN` / `COMMIT` are omitted when the calling task is already inside `read {}`, `write {}` or `transaction {}`; no `SAVEPOINT` takes their place (§6.6).

### 5.2 `db.find(UserFile.self, id:)`

```sql
BEGIN DEFERRED TRANSACTION
SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count"
  FROM "user_file" WHERE "user_file"."id" = ?
SELECT "file"."id", "file"."path"
  FROM "file" WHERE "file"."id" IN (?)
SELECT "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value"
  FROM "attributes" WHERE "attributes"."user_file_id" IN (?) ORDER BY "attributes"."id"
COMMIT TRANSACTION
```

When the row is absent the parent list is empty and the two child statements are not issued.

### 5.3 Nullable to-one

```swift
@Table
struct Attachment {
  typealias RawID = Int
  var id: ID
  var ownerID: User.ID?
  var owner: User?
}
```

Five attachments fetched; two have `ownerID == nil`, the other three reference two distinct users (bucket 2):

```sql
SELECT "attachment"."id", "attachment"."owner_id" FROM "attachment"
SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" IN (?, ?)
```

The two parents with a `nil` key receive `owner = nil` without a lookup. If all five keys were `nil`, the second statement would not run.

### 5.4 Composite parent key (row value `IN (VALUES …)`)

For a parent whose `ID` has `columnCount == 2` (`02-identifiers.md`) and a child whose descriptor lists two columns, the to-many statement renders row values; two parents, bucket 2:

```sql
SELECT "membership_note"."id", "membership_note"."user_id", "membership_note"."group_id", "membership_note"."text"
  FROM "membership_note"
  WHERE ("membership_note"."user_id", "membership_note"."group_id") IN (VALUES (?, ?), (?, ?))
  ORDER BY "membership_note"."id"
```

The right-hand side is a `VALUES` list, the documented subquery form of a row-value `IN` (`02-identifiers.md` §6.7 rule 3); with an index on the two child columns SQLite searches that index once per key and sorts the matches for the `ORDER BY`. The plan of the statement above, with the index `idx_membership_note_user_id_group_id` on (`user_id`, `group_id`), is `SEARCH membership_note USING INDEX idx_membership_note_user_id_group_id (user_id=? AND group_id=?)`, `LIST SUBQUERY` with `SCAN 2-ROW VALUES CLAUSE`, and `USE TEMP B-TREE FOR ORDER BY` (`EXPLAIN QUERY PLAN` on SQLite 3.54, with and without rows and `ANALYZE` statistics). The index is not covering, because the statement selects `text`; the sort is over one chunk's children. The single-column statement of §5.1 has the same shape: `SEARCH attributes USING INDEX idx_attributes_user_file_id (user_file_id=?)` and `USE TEMP B-TREE FOR ORDER BY`. Keys are bound through `EntityIdentifier.bind(to:at:)`, which writes `columnCount` parameters per key. In 1.0 the macros emit single-column descriptors only; the multi-column form is exercised by hand-written descriptors in tests and is the hook for composite foreign keys on the roadmap.

### 5.5 Chunking

1 200 distinct keys produce three statements: two with 500 placeholders and one padded to bucket 256 (200 real keys plus 56 repeats of the last key). Bucketing keeps the number of distinct statement texts per relationship at ten, which fits the 256-statement cache (`10-database-and-configuration.md`).

## 6. Semantics and edge cases

### 6.1 What the macro removes and what it leaves

1. Relationship properties exist only on the Swift struct: the memberwise `init` gives them defaults (`nil` / `[]`), `read` passes those defaults, and nothing else generated mentions them.
2. Because they are absent from `Columns`, `select(\.file)` and `where { $0.file … }` fail to compile with `value of type 'UserFile.Columns' has no member 'file'`. This is the mechanism behind requirement 22; there is no runtime check.
3. `Equatable` synthesis includes relationship properties. Two fetches of the same row compare equal only if their children are equal, which is what observation's "equal values are not re-emitted" rule needs (`07-observation.md`). The loader never hashes a record: it collects and groups by `ID`, which is always `Hashable`, so a record needs `Hashable` only when its author declares it (`01-models-and-macros.md` §6.5); a model declared `Hashable` then needs its relationship targets to be `Hashable` too.

### 6.2 To-one

1. The foreign-key property is the source of truth. Assigning `row.file = otherFile` without changing `row.fileID` has no effect on any write.
2. The loader reads keys through `KeyPath<P, C.ID>` / `KeyPath<P, C.ID?>`, so the parent needs no primary key (`P: Record`).
3. Dedupe is by `C.ID` hashing, in first-seen order. Order matters only for deterministic statement binding.
4. The result is indexed by `C.ID` (`[C.ID: C]`) and assigned by key. A parent whose key has no row receives `nil`; this is not an error. It happens for a dangling reference written while `foreign_keys` was off and for a `@Column(references: .none)` key, which has no constraint by design. Such a column is a legitimate to-one key (`02-identifiers.md` §6.9 rule 5): it is how a soft reference, or a reference to a view with a key, is loaded.
5. The same child value is copied into every parent that references it. Struct copies share their copy-on-write buffers (strings, arrays, data), so the duplication is cheap.

### 6.3 To-many and inverse resolution

1. `P` must be `Identified`; the parent key is `rows[i].id`.
2. Resolution order: if `inverse` is non-nil, select the descriptor `d` in `C.foreignKeys` with `d.keyPath == inverse`; it must also satisfy `ObjectIdentifier(d.target) == ObjectIdentifier(P.self)`, else `.unresolvedRelationship`. If `inverse` is nil, filter by target only: one → use, zero → `.unresolvedRelationship`, several → `.ambiguousRelationship(candidates: columns)`.
3. The resolved descriptor is cached in a `@DatabaseActor` static dictionary keyed by `(ObjectIdentifier(P.self), ObjectIdentifier(C.self), inverse)`. Errors are not cached, so a startup validation failure and a later fetch report the same problem.
4. The error's `property` is the `property:` argument the macro passed (`"attributes"`); `parent` is `P.tableName`, like every type named in an error (`00-overview.md`, Conventions). Nothing is derived from a key path's debug description.
5. Children are grouped by the value read through the descriptor (`child[keyPath: d.keyPath as AnyKeyPath] as? P.ID`; a `nil` foreign key never matches). Groups are `[P.ID: [C]]`, built in result order, so per-parent order equals the statement's `ORDER BY`: the child's primary key (`C.schema.primaryKey`), or `"<c>"."rowid"` for a child table without one (such a table is always a rowid table, `02-identifiers.md` §4.1). For `Int` rowid keys this is insertion order; for `UUID` keys it is byte order and should not be relied upon (see `@Relation(order:)`, §12).
6. Each parent key is in exactly one chunk, so chunking never splits one parent's children across statements and never breaks their order.
7. A child type with a foreign key to `P` of `references: .none` has no descriptor and cannot be an inverse; this is the documented way to opt a column out of relationship resolution.
8. Self-referencing to-many (`Node.children: [Node]` with `Node.parentID: Node.ID?`) resolves normally; the nullable FK yields no match for root nodes. `Node.foreignKeys` holds one descriptor with `target == Node.self`, the one for `parent_id`: the key property `id` has none, however its type is spelled (`02-identifiers.md` §6.9 rule 1), so no `@Relation(inverse:)` is needed. Two self-reference columns (`parentID` and `rootID`) are ambiguous like any two foreign keys to one target and need `inverse:`. Because `children` is loaded from the type's own table, `observe(Node.self, id:)` and `Live<Node>` work at table level although the key is the rowid (`07-observation.md` §6.9 rule 34, `08-live-objects.md` §6.8 rule 32).

### 6.4 Loading algorithm (reference)

```swift
// loadToOne (nullable variant; the non-nullable one wraps keys in .some)
guard !rows.isEmpty else { return }
var seen = Set<C.ID>(); var keys: [C.ID] = []
for row in rows { if let k = row[keyPath: foreignKey], seen.insert(k).inserted { keys.append(k) } }
guard !keys.isEmpty else { return }                       // all nil: no statement
var index: [C.ID: C] = [:]
index.reserveCapacity(keys.count)
for chunk in chunks(keys) {                               // ≤ 500 each; last padded to a bucket
  let sql = inListSQL(C.self, columns: C.primaryKeyColumns, count: chunk.count)   // §5
  let found: [C] = try await db.cached {
    try await db.query(raw: sql,
      binder: { stmt, i in for k in chunk { try k.bind(to: stmt, at: &i) } },
      stepper: { stmt, i, _ in try C.read(from: stmt, startingAt: &i) })
  }
  for c in found { index[c.id] = c }
}
for i in rows.indices { rows[i][keyPath: into] = rows[i][keyPath: foreignKey].flatMap { index[$0] } }

// loadToMany
let fk = try resolve(parent: P.self, child: C.self, inverse: inverse, property: property)   // cached, may throw
guard !rows.isEmpty else { return }
var seen = Set<P.ID>(); var keys: [P.ID] = []
for row in rows where seen.insert(row.id).inserted { keys.append(row.id) }
var groups: [P.ID: [C]] = [:]
for chunk in chunks(keys) {
  let order = C.schema.primaryKey.isEmpty ? ["rowid"] : C.schema.primaryKey
  let sql = inListSQL(C.self, columns: fk.columns, count: chunk.count, orderBy: order)
  let found: [C] = try await db.cached { /* as above */ }
  for c in found { if let k = c[keyPath: fk.keyPath as AnyKeyPath] as? P.ID { groups[k, default: []].append(c) } }
}
for i in rows.indices { rows[i][keyPath: into] = groups[rows[i].id] ?? [] }
```

`inListSQL` renders `SELECT <selectList> FROM "<table>" WHERE "<table>"."<col>" IN (?, …)` for one column and `WHERE ("<table>"."<a>", "<table>"."<b>") IN (VALUES (?, ?), …)` for several, with `ORDER BY "<table>"."<pk>"[, …]` when requested. Identifiers go through `quotedSQLIdentifier` (`12-loomcore-changes.md` §3.6). It is the renderer of `02-identifiers.md` §6.7 rule 6: `find(ids:)` calls it with `T.primaryKeyColumns` and no order, and `delete(ids:)` uses its `DELETE` variant (no `RETURNING`, `04` §6.8 rule 3), so Loom has one text per `(table, columns, bucket, order)` and not one per caller. The first drafts showed the loader's predicate inside an extra pair of parentheses, which made a second statement text, and a second cache entry, for the same read.

### 6.5 Who loads

| Entry point | Loads | Reason |
|---|---|---|
| `Query.fetch()` / `fetchOne()` with `Row == From` | yes | record fetch |
| `Database.find(_:id:)`, `require(_:id:)`, `find(_:ids:)` | yes | record fetch |
| `Query.select(…)`, `select { … }`, `selectAll()` | no | projection; tuple rows carry no loader (§12 Q2) |
| `Query.excludingRelationships().fetch()` | no | explicit opt-out; properties stay `nil` / `[]` |
| `Database.fetch(_:as:)` (raw SQL) | no | the row decoder is `read`, which sets defaults; call `T.loadRelationships(into:on:)` yourself inside `read {}` if needed |
| `insert`, `insertIfAbsent`, `update`, `upsert`, `save` return values | no | `RETURNING` decodes the row only (`04-writes.md`) |
| `ValueObservation` refetch | yes | the observed closure runs a loading fetch; child tables join the recorded region, so a change in `attributes` re-emits the `UserFile` observation (`07-observation.md`) |
| `Live<Entity>` refresh | yes | `LiveRegistry` refreshes with `find(_:ids:)` (`08-live-objects.md`) |
| `Repository.fetchAll()`, `find`, `require`, `find(ids:)` | yes | delegate to the above (`06-repositories.md`) |
| `Query.fetchCount()`, `delete()`, `update(…)` | no | no rows decoded |

Every loading entry point calls the generated `T.loadRelationships(into:on:)`. `Database.findRecordingRelationships` (`07-observation.md` §3.4) calls it inside a nested `recordingReadRegion`; the generated member needs nothing for that.

### 6.6 Transactions and consistency

1. A loading fetch runs the parent statement and every child statement inside one deferred transaction: `db.transaction(kind: .deferred) { … }` from `Database+Transaction.swift`. SQLite then serves all statements from one snapshot, so a concurrent commit between the parent and child statements cannot produce children that disagree with their parents.
2. If `db.isInTransaction` is `true`, the fetch opens nothing: no `BEGIN` and no `SAVEPOINT`. `isInTransaction` is relative to the calling task (`12-loomcore-changes.md` §3.8): it is `true` inside the task's own `read {}`, `write {}` or `transaction {}`, and `false` when only some other task holds a transaction, in which case this fetch waits at the gate and then opens its own. The enclosing transaction already provides the snapshot, and a read has nothing to roll back, so a savepoint would add three statements and no guarantee.
3. The wrapper is opened only when `From.hasRelationships && loadsRelationships`. Relationship-free records and `excludingRelationships()` fetches run their single statement without `BEGIN` / `COMMIT`.
4. LoomCore's transaction gate means an outside writer waits until the fetch commits; a fetch of many parents with large child sets therefore holds the gate for its whole duration. Use `limit`, `excludingRelationships()` or a projection when latency matters.
5. `loadRelationships` itself never begins a transaction. Calling it directly outside one is allowed and works, but without the snapshot guarantee.
6. The rule is the same for every loading entry point: `Query.fetch()` / `fetchOne()` (`03-query-dsl.md` §6.3 rule 19), `find`, `require` and `find(ids:)` (`04-writes.md` §6.9, `02-identifiers.md` §6.7).

### 6.7 Depth and cycles

1. Children are decoded with their own `read`, which sets their relationship properties to `nil` / `[]`, and the loader does not call `C.loadRelationships`. `userFile.file?.owner` (if `File` had one) is always `nil` after a `UserFile` fetch.
2. Cycles in declarations are legal when at least one edge of the cycle is to-many, and they terminate because of rule 1: `UserFile.file: File?` with `File.userFiles: [UserFile]`, or the self-reference `Node.children: [Node]`. A cycle made of to-one edges only cannot be declared, because each to-one property stores its target inline and Swift rejects a struct that contains itself:
   - **Direct** (`var parent: Node?` in `Node`): the macro error `relation.selfToOne` (§4.4). Keep the column `var parentID: Node.ID?`, which is a foreign key to the same table (`02-identifiers.md` §6.9 rule 1), and load the parent on demand with `db.find(Node.self, id:)`, or the parents of many nodes with `db.find(Node.self, ids: Set(nodes.compactMap(\.parentID)))`. The other direction is declarable: `var children: [Node]`.
   - **Across types** (`User.profile: Profile?` together with `Profile.user: User?`, or a longer chain): the macro sees one type at a time and cannot detect it; the compiler reports `value type 'User' cannot have a stored property that recursively contains it` on each type of the cycle. Declare the to-one side on the type that holds the foreign key (`Profile.user`, through `Profile.userID`) and the other side as to-many (`User.profiles: [Profile]`, which holds zero or one element for a 1:1 link), or fetch it with a query.
3. Deeper loading is the roadmap `include(\.file.owner)` API (§12 Q4): an explicit, per-query opt-in that lists the paths to load, so that the depth is visible at the call site and cycles are bounded by the path.

### 6.8 Writes

1. `insert`, `update`, `upsert` and `save` of a parent bind only columns. Whatever `file` or `attributes` hold is ignored; there is no dirty tracking and no cascade save.
2. Children are written through their own type (`db.insert(Attributes.Draft(userFileID: parent.id, key: …, value: …))`) or repository. Group parent and child writes in `db.write {}` when they must be atomic.
3. Deleting a parent deletes or orphans children according to the foreign key's `onDelete` (`@Column(onDelete:)`, default `.restrict`), enforced by SQLite because `foreign_keys` is on. Loom never issues child deletes on the parent's behalf.
4. A row returned from a write has `file == nil` and `attributes == []`. Re-fetch (`find`) to obtain a loaded value; `insert` does not do this for you because it would double the write path's statement count.

### 6.9 Memory

1. Everything is materialised: `n` parents, up to `n` to-one children and every matching to-many child are in memory at once, plus the transient `[C.ID: C]` or `[P.ID: [C]]` index. Peak memory is roughly twice the result size during assignment.
2. The index is released before `fetch` returns; parents own their children by value.
3. For large result sets prefer `limit`/`offset` paging, `excludingRelationships()`, or a projection. A to-many relationship with thousands of children per parent is a sign that the children should be fetched by their own query (`db.from(Attributes.self).where { $0.userFileID == id }`).

### 6.10 Concurrency

1. All loader functions are `@DatabaseActor`; they are called from the fetch path already on the actor. They hop nowhere.
2. The resolution cache lives on `DatabaseActor`, so it needs no lock and is process-wide (types, not databases, are the key).
3. Returned values are plain `Sendable` structs; nothing retains the database.

## 7. Safety defaults

| Default | Value | Override |
|---|---|---|
| Loading | on for record fetches | `excludingRelationships()` |
| Depth | one level | none in 1.0 |
| Chunk size | 500 keys per statement | none (constant) |
| Bucketing | on | none |
| Child order | child primary key | none in 1.0 (`@Relation(order:)` roadmap) |
| Transaction | deferred, opened by the fetch when needed | caller's transaction is reused |
| Cascade on delete | from schema `onDelete` (`.restrict` default) | `@Column(onDelete: .cascade)` |
| Non-optional to-one | refused at compile time | none |
| Ambiguous inverse | refused at startup (DEBUG) and at fetch | `@Relation(inverse:)` |
| Bare `[X]` | relationship | `@Column` for JSON |
| Relationships on views | refused at compile time (`relation.onView`) | none in 1.0 |
| `references: .none` key | still loads to-one; never an inverse | none |

Nothing in this spec issues a write.

## 8. Errors

| Error | When |
|---|---|
| `LoomORMError.unresolvedRelationship(parent:property:)` | `loadToMany` finds no descriptor in `Child.foreignKeys` targeting the parent, or `inverse` names a key path that is not a descriptor targeting the parent. Thrown from `RelationshipLoader.validate` in DEBUG at startup and from any loading fetch otherwise. |
| `LoomORMError.ambiguousRelationship(parent:property:candidates:)` | `inverse` is nil and more than one descriptor targets the parent. `candidates` lists the child's column names. |
| `LoomError` (LoomCore) | statement preparation, binding, stepping or transaction failures propagate unchanged. |
| `CancellationError` | task cancellation during a child statement interrupts the statement and rolls back the deferred transaction (LoomCore semantics). |

Compile-time diagnostics are listed in §4.5. A missing child row for a to-one key is not an error (§6.2).

## 9. Interaction with other specs

- `01-models-and-macros.md` — `@Table` member classification, the `hasRelationships` requirement on `Record`, reserved names, the full `UserFile` expansion, the `@Relation` declaration, `@View`'s refusal of relationship-shaped properties.
- `02-identifiers.md` — `ForeignKeyDescriptor`; `EntityIdentifier.columnCount` / `bind(to:at:)` drive single-column `IN (?, …)` vs row-value `IN (VALUES …)`; the `IN` renderer and its text are shared with `find(ids:)` and `delete(ids:)` (§6.7 rule 6); FK inference from typed IDs supplies `foreignKeys`; `references: .none` removes a descriptor but not to-one loading; views with keys as to-one targets.
- `03-query-dsl.md` — `QueryStorage.loadsRelationships`, `excludingRelationships()`, the fetch path that opens the deferred transaction and calls `From.loadRelationships`; `Columns` excludes relationships so `select(\.file)` does not compile; raw `fetch(_:as:)` does not load.
- `04-writes.md` — write methods ignore relationship properties; returned rows are unloaded; `find(_:id:)`, `require`, `find(_:ids:)` load.
- `06-repositories.md` — repository methods inherit the loading behaviour of the `Database` methods they delegate to.
- `07-observation.md` — child statements run inside the recorded read region, so observations include child tables; equality includes children.
- `08-live-objects.md` — `LiveRegistry` refreshes with `find(_:ids:)`, so `live.attributes` tracks child commits.
- `09-schema-and-migrations.md` — `validateSchema` calls `RelationshipLoader.validate(schema, on:)` in DEBUG (§6.4 rule 29); FK indexes (`idx_<table>_<col>`, or a wider index that starts with the column, §6.1 rule 6) make the to-many `IN` statement an index search per key (`SEARCH … USING INDEX`, §5.4) instead of a table scan.
- `10-database-and-configuration.md` — `read {}` / `write {}` and `isInTransaction` decide whether the fetch opens its own transaction; the 256-statement cache sizes the bucketing.
- `11-errors.md` — `unresolvedRelationship`, `ambiguousRelationship`.
- `12-loomcore-changes.md` — `quotedSQLIdentifier` (§3.6), task-relative `Database.isInTransaction` (§3.8), `recordingExecutedSQL` for the statement-count tests (§3.15).
- `13-roadmap.md` — `include(…)`, `@Relation(order:)`, composite foreign keys, relationships on views and joined tuples.

## 10. Prior art and rationale

**Single-statement JSON aggregation (jOOQ `MULTISET`, Kysely `jsonArrayFrom`, Drizzle relational queries).** One `SELECT` with `json_group_array(json_object(…))` subqueries returns parents and nested children in one round trip from one snapshot. Rejected for Loom: SQLite's `json_object` raises `JSON cannot hold BLOB values` for BLOB arguments, and Loom's default `UUID` and `Data` columns are BLOBs; working around it needs `hex()` / `base64()` per column and a second, JSON-based row decoder, which contradicts goal 4 (decode by index with `Bindable`). The snapshot consistency those libraries get for free is obtained here from the deferred transaction instead.

**SQLAlchemy `selectin` loading and `raiseload`.** `selectin` is exactly this spec's strategy: a second `SELECT … WHERE pk IN (…)` per relationship, chunked (SQLAlchemy uses 500 as well), ordered by the parent's key so that batches are cache-friendly. `raiseload` makes touching an unloaded relationship an error; Loom's equivalent is structural: value types have no lazy state, and an unloaded relationship is simply `nil` / `[]`.

**Django `prefetch_related`.** Same batching model, with the lesson that prefetching must be explicit about depth (`Prefetch("a__b")`) to stay predictable. Loom fixes depth at one and will add explicit paths through `include`.

**Room `@Relation` + `@Transaction`.** Room generates one query per relationship and requires `@Transaction` on the DAO method so that the parent and child queries see one snapshot. Loom opens that transaction itself (§6.6) because the macro, not the user, knows a fetch loads relationships.

**GRDB `including(all:)` / `including(optional:)`.** GRDB's eager `including(all:)` is also a per-association `IN` query inside the read transaction, and it preserves parent order and requires an explicit `order` for children. Loom borrows the strategy and the order rule and defaults child order to the primary key.

**Ecto `preload` / `%Ecto.Association.NotLoaded{}`.** Ecto makes "not loaded" an explicit value, and preloading a separate step. Loom keeps the explicitness (one level, `nil` / `[]` for unloaded) but folds the preload into the fetch because a value-type model without faulting would otherwise always need two calls.

**Toasty `Deferred`.** Toasty's deferred fields show that explicit unloaded state is the right fit for value types; it also shows the cost: every access site must handle the unloaded case. Loom narrows that cost by guaranteeing the first level is loaded.

**Fluent `.with()`.** Fluent loads eagerly only when asked and traps (`fatalError`) when an un-loaded relation is accessed. That runtime failure mode is what requirements 1 and 22 exist to prevent: there is no accessor to misuse.

**SwiftData / Core Data faulting.** Faults give transparent, unbounded traversal at the price of a context, a thread confinement model and identity semantics. Loom's goal 2 (value types, `Sendable`) rules this out for fetched rows; `Live<Entity>` (`08-live-objects.md`) offers reference semantics where they are wanted, still without faulting.

**Why syntactic inference instead of a required attribute.** The macro sees the full member list, so `File?` next to `File.ID` is unambiguous in the common case and needs no annotation; the attribute exists only for the cases the syntax cannot settle (two candidates, two inverses, a key typed through another spelling). Rejected alternative: inferring only from `@Relation`, which makes the running example noisier without making it safer, since the compiler still checks the generated calls.

**Why no to-one self-reference.** Swift stores an optional struct inline, so `var parent: Node?` inside `Node` has no layout. Making it work needs a wrapper type around the parent (an `indirect` enum, or a class), which the macro cannot put inside the user's stored property: the author would have to name the wrapper in the property's type and unwrap it at every use, and a class wrapper would also give up value semantics. Loading would not be worth much either: at depth one each child would carry its own copy of the parent, with that copy's relationships empty. Keeping `parentID` and asking for the parent when it is needed costs one by-key read and keeps the record a plain value.

**Why cross-type resolution at runtime.** A macro expansion sees one type's syntax and cannot read `Attributes`' members, so the inverse of `[Attributes]` must be found from `Attributes.foreignKeys` at runtime. DEBUG startup validation moves the failure to the first launch instead of the first fetch.

## 11. Test plan

**`RelationshipMacroTests`** (`LoomMacrosTests`, `assertMacroExpansion`)

- `toOneInferred`: `File?` with sibling `File.ID` → `loadToOne(… foreignKey: \.fileID …)` emitted; `file` absent from `Columns`, `Draft`, `Patch`, `columnNames`, `selectList`, `schema`.
- `toOneNullableKey`: sibling `File.ID?` → same call; compiles against the `KeyPath<P, C.ID?>` overload (checked in `RelationshipLoaderTests`).
- `toOneZeroCandidates`: `var note: Note?` without a `Note.ID` sibling → nullable column, in `Columns`, no loader call.
- `toOneModuleQualified`: `Models.File?` with `Models.File.ID` → relationship; with `File.ID` → column.
- `toOneAmbiguous`: two `File.ID` siblings → `relation.ambiguousToOne` with two fix-its.
- `toOneVia`: `@Relation(via: \Revision.previousFileID)` → call uses `foreignKey: \.previousFileID`; `\Self.previousFileID` produces the identical expansion.
- `toOneViaOtherSpelling`: `@Relation(via: \Self.fileID) var usage: FileUsage?` with `fileID: File.ID` → `loadToOne(… foreignKey: \.fileID, target: FileUsage.self …)` (rule 5).
- `keyPathRoot`: `via: \File.id` and `inverse: \User.id` → `relation.keyPathRoot` with a fix-it.
- `selfToOne`: in `Node`, each of `var parent: Node?`, `var parent: Optional<Node>`, `var parent: Self?`, `var parent: Node`, `@Column var parent: Node?` and `@Transient var parent: Node? = nil` → `relation.selfToOne` at the property, with or without a `parentID` sibling; in a `@View` the same diagnostic, not `relation.onView`; `var children: [Node]` → no diagnostic.
- `selfToManyExpansion`: `Node` with `var id: Node.ID`, `var parentID: Node.ID?`, `var children: [Node]` → `loadToMany(… inverse: nil, property: "children")`, one `ForeignKeyDescriptor` (for `parent_id`), and `parentID` stays a column.
- `sharedKeyToOne`: `var id: File.ID` with `var file: File?` → `loadToOne(… foreignKey: \.id …)`.
- `toOneViaNotFound`, `toOneNonOptional`, `optionalArray`, `mustBeVar`, `initializerRejected` (`= File(…)`), `initializerCanonical` (`= nil`, `= []` accepted and dropped), `conflictingAttributes`, `viaOnToMany`, `inverseOnToOne`, `keyPathShape`.
- `notARelationship`: `@Relation var count: Int`, `@Relation var note: Note?` without a `Note.ID` sibling, `@Relation(via: \Self.fileID) var usage: FileUsage` next to `fileID: File.ID`, `@Relation(inverse: \Document.authorID) var count: Int` and `@Relation` on a computed property → `relation.notARelationship` at the attribute; `@Relation(inverse: \Document.authorID) var note: Note?` → `relation.inverseOnToOne` and not `relation.notARelationship`.
- `toManyInferred`: bare `[Attributes]` → `loadToMany(… inverse: nil …)`; `@Column var tags: [String]` → column.
- `toManyInverse`: `@Relation(inverse: \Document.authorID) var authored: [Document]` → `inverse: \Document.authorID, property: "authored"`.
- `toManyNeedsPrimaryKey`: `[X]` in a table without PK → diagnostic.
- `viewRefusesRelationships`: `@View` with `var file: File?` and `var fileID: File.ID` → `relation.onView`; bare `[X]` in a view → `relation.onView`; `@Relation` in a view → `relation.onView`; `@Column var tags: [String]` in a view → JSON column.
- `referencesNoneStillToOne`: `@Column(references: .none) var fileID: File.ID` with `var file: File?` → `loadToOne` emitted.
- `hasRelationshipsEmitted`: present and `true` with relationships; absent without.
- `memberwiseInitDefaults` and `readSetsDefaults`: `file: File? = nil`, `attributes: [Attributes] = []`; `read` passes `file: nil, attributes: []`.
- `reservedNames`: user-declared `loadRelationships` or `hasRelationships` → reserved-name diagnostic (`01-models-and-macros.md`).

**`RelationshipLoaderTests`** (`LoomTests`)

The loader ships in the first phase of `13-roadmap.md`, before `Database.openInMemory(configuration:)`, the write methods and `Query` exist, so the suite's fixture uses none of them:

- the database is LoomCore's `Database.openInMemory()` followed by `setForeignKeys(true)`;
- each fixture table is created by executing `T.schema.createTableSQL()` and every statement of `T.schema.createIndexSQL()` (`09-schema-and-migrations.md` §6.1), parents before children;
- rows are written with the generated `T.insertSQL` and `T.insertBinder(_:)` through LoomCore's `query`;
- parents are read with a suite helper, `loadAll(T.self, where: "<sql>")`, which runs `SELECT <T.selectList> FROM "<t>" [WHERE <sql>] ORDER BY <key>` through LoomCore's `query` with `T.read(from:startingAt:)` and then calls `T.loadRelationships(into:on:)`.

A case that needs more is marked with what it needs and runs in the phase that delivers it (`13-roadmap.md` §2, "Test plans that span phases"): **[find]** needs `find` / `find(ids:)` and the write methods (`04-writes.md`), **[query]** needs `Query` (`03-query-dsl.md`), **[observation]** and **[live]** need `07-observation.md` and `08-live-objects.md`. Unmarked cases run on the fixture above. A marked case opens its database with `Database.openInMemory(configuration:)` and the running schema.

- `toOneLoads`: three `UserFile`s over two `File`s → each `file` set; the loader issues one statement for `file` and one for `attributes` (counted in the list returned by `recordingExecutedSQL`, `12` §3.15; "the recording" below). **[query]** the same through `db.from(UserFile.self).fetch()`: the recording holds `BEGIN DEFERRED TRANSACTION`, the parent statement, the two child statements and `COMMIT TRANSACTION`, five entries.
- `childStatementTexts`: for the rows of §5.1, the recording of the `loadRelationships(into:on:)` call holds exactly the two child texts of §5.1, character for character, with no parentheses around the `IN` predicate. **[find]** `find(File.self, ids:)` with two ids then records the same `file` text, and `statementStatistics` shows no new prepare (`02-identifiers.md` §6.7 rule 6).
- `childStatementPlan`: `EXPLAIN QUERY PLAN` of the two-column statement of §5.4, on a fixture whose hand-written `ForeignKeySchema` lists the two columns (so that `createIndexSQL()` derives `idx_membership_note_user_id_group_id`), contains `SEARCH membership_note USING INDEX idx_membership_note_user_id_group_id (user_id=? AND group_id=?)` and no `SCAN membership_note`; the plan of the `attributes` statement of §5.1 contains `SEARCH attributes USING INDEX idx_attributes_user_file_id (user_file_id=?)`.
- `toOneDangling`: `foreign_keys` off, insert a `UserFile` with an unknown `fileID` → `file == nil`, no error.
- `toOneNullable`: `Attachment` fixture from §5.3 → `nil` keys get `nil`; all-nil → no child statement.
- `toManyLoads`: children grouped per parent, parents without children get `[]`.
- `toManyOrdering`: children inserted out of order come back ordered by child PK; a child table without a primary key comes back in `rowid` order.
- `toOneToIdentifiedView`: `usage: FileUsage?` is loaded through `fileID`; a file without `user_file` rows yields `nil`. The fixture creates the view with a raw `CREATE VIEW` statement.
- `parentOrderPreserved`: parents read in descending `size` order are in that order after loading. **[query]** the same with `order(\.size, .desc)`.
- `emptyParents`: `loadRelationships(into:on:)` on an empty array issues no statement. **[query]** `where { $0.size < 0 }` → the recording holds `BEGIN DEFERRED TRANSACTION`, the parent statement and `COMMIT TRANSACTION`, and no child statement.
- `loaderOpensNoTransaction`: the recording of a direct `loadRelationships(into:on:)` call holds no statement that starts with `BEGIN` or with `SAVEPOINT` (§6.6 rule 5).
- `chunkingAt501`: 501 distinct keys → two child statements (500 + bucket 1); 1 200 keys → three (500, 500, bucket 256); all parents loaded correctly; padded duplicates have no effect.
- `bucketTexts`: over 1…500 keys, at most ten distinct statement texts are prepared per relationship.
- `compositeParentKey`: hand-written parent with `ID.columnCount == 2` and child descriptor with two columns → the recorded text contains `IN (VALUES (?, ?), (?, ?))` and no `IN ((`; correct grouping; with 501 parents two statements (500 + bucket 1).
- `depthOne`: `userFile.file` loaded, `userFile.file?.<relationship>` is `nil` / `[]`.
- `selfReferencingToMany`: a fetch of every row of a three-level `Node` tree → every node's `children` holds its direct children in key order, each child's own `children` is `[]`, root nodes (`parentID == nil`) are nobody's child; two statements in the recording. With a second self-reference column `rootID` and no `inverse:` → `.ambiguousRelationship(parent: "node", property: "children", candidates: ["parent_id", "root_id"])`.
- `recordsNeedNotBeHashable`: the fixtures of this suite include a parent and a child whose column types are `Equatable` only; to-one and to-many loading compile and run for them.
- `consistencyInsideTransaction` **[query]**: inside `db.read {}`, insert of a child from another task is blocked by the gate until the fetch returns; the fetched parents and children are from one snapshot (verified with a counter table).
- `noTransactionWithoutRelationships` **[query]**: fetching `User` opens no transaction: the recording holds one statement, the `SELECT`.
- `nestedUsesEnclosing` **[query]**: a fetch recorded inside the body of `write {}` and of `read {}` holds no statement that starts with `BEGIN` or with `SAVEPOINT`.
- `otherTasksTransactionDoesNotCount` **[query]**: while another task holds `write {}`, a fetch from this task waits at the gate and then records its own `BEGIN DEFERRED TRANSACTION`, its statements and `COMMIT TRANSACTION`.
- `excludingRelationships` **[query]**: properties stay `nil` / `[]`; the recording holds one statement, the `SELECT`.
- `projectionsDoNotLoad` **[query]**: `select(\.size, \.count)` and, on a joined query, `selectAll()` issue one statement (`selectAll()` exists only after a join, `03` §3.3).
- `writesIgnoreRelationships` **[find]**: `insert(UserFile(… file: someFile, attributes: [a, b]))` inserts no child rows; `update` likewise; returned row has `nil` / `[]`.
- `cascadeFromSchema` **[find]**: `onDelete: .cascade` child removed by SQLite on parent delete; default `.restrict` throws `foreignKeyViolation`.
- `findLoads` **[find]**: `find(UserFile.self, id:)` records the three statements of §5.2 between `BEGIN DEFERRED TRANSACTION` and `COMMIT TRANSACTION`, the texts LoomCore issues (`12-loomcore-changes.md` §3.15); `findIdsLoads` **[find]**; `observationReloads` **[observation]** (change a child row → observation of the parent emits once with the new child); `liveRefreshes` **[live]**.

**`RelationshipResolutionTests`** (`LoomTests`; the fixture of `RelationshipLoaderTests`, and "fetch" below means a direct `loadRelationships(into:on:)` call)

- `ambiguous`: `Document` with `authorID: User.ID` and `editorID: User.ID`; `User.authored: [Document]` without `inverse` → `.ambiguousRelationship(parent: "user", property: "authored", candidates: ["author_id", "editor_id"])`.
- `unresolved`: child with no FK to the parent → `.unresolvedRelationship(parent:property:)`.
- `inverseOverride`: `@Relation(inverse: \Document.authorID)` and `\Document.editorID` → distinct groups, no error.
- `errorNamesProperty`: the `property` of both errors is the Swift property name passed by the macro.
- `inverseWrongTarget`: `inverse` naming a descriptor whose `target` is another type → `.unresolvedRelationship`.
- `referencesNoneExcluded`: `@Column(references: .none) var userID: User.ID` → not a candidate → `.unresolvedRelationship`.
- `cacheOnce`: 100 fetches resolve once (spy on `foreignKeys` access through a test-only hook).
- `debugValidation`: `RelationshipLoader.validate(schema, on:)` throws for the ambiguous schema without issuing SQL (the recording is empty), and succeeds for the running example.

`CompileFailTests` (`03-query-dsl.md` §11): `@Relation(via: \.fileID)` (no root); `select(\.file)`; `User.profile: Profile?` together with `Profile.user: User?` (a to-one cycle across two types, §6.7 rule 2; the expected diagnostic is the compiler's `recursively contains it`); `@Relation(via: \Self.name) var file: File?` where `name` is a `String` (the generated `loadToOne` call does not type-check).

## 12. Open questions

1. **Relationships on `@View`.** To-one loading would work as it does for tables; to-many cannot, because no foreign key can point at a view. Proposed default: refuse both in 1.0 (`relation.onView`) and add to-one later, when there is a consumer that needs it.
2. **`selectAll()` and joined tuple rows.** Tuple rows `(UserFile, User)` do not load relationships. Proposed default: keep for 1.0; revisit with `include`.
3. **Bucket sizes.** `[1, 2, 4, 8, 16, 32, 64, 128, 256, 500]` trades up to 2× padded placeholders for ten cached texts. Proposed default: keep; make it a `DatabaseConfiguration` knob only if benchmarks show a need.
4. **`include(\.file.owner)`.** Depth beyond one via explicit paths on `Query` (`include` would set a loader plan instead of calling `loadRelationships`). Proposed default: roadmap, after observation ships; the one-level default stays.
5. **`@Relation(order:)`.** Child ordering by a column expression (`@Relation(order: \Attributes.key)`). Proposed default: roadmap; the macro argument space is reserved.
6. **Composite foreign keys.** `ForeignKeyDescriptor.columns` already carries several columns; the macros emit one. Proposed default: a type-level declaration in the style of `#Index` on the roadmap (`02-identifiers.md` §12).
7. **`[X]?` without `@Column`.** Currently an error. Proposed default: keep the error; `[X]` plus an empty array expresses "none".
8. **Many-to-many and has-one-through.** A `[Group]` on `User` through `Membership` has no direct foreign key, so `loadToMany` reports `.unresolvedRelationship`. Proposed default: not in 1.0; model the join table (`memberships: [Membership]`) and fetch the far side with a query. A `@Relation(through:)` is on the roadmap (`13-roadmap.md`).

Resolved since the first draft:

- **Root-less key path arguments.** Rejected by the compiler; the rooted form (`\Revision.fileID`, `\Self.fileID`) is the only form (§4.3).
- **`references: .none` and to-one loading.** A `.none` column is a valid to-one key and never an inverse (§4.4, §6.2).
- **Savepoint for a nested loading fetch.** None (§6.6).
- **Two texts for one by-key `IN` read.** The loader and `find(ids:)` use one renderer and one text (§5, §6.4).
- **The plan quoted in §5.4.** Replaced by the plan of the statement shown.
- **A loader test fixture that needed later phases.** The suite runs on a plain LoomCore database; cases that need more are marked (§11).
