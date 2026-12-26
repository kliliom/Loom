# 03 — Query DSL

## 1. Purpose

This spec defines `Query`, the value type behind `db.from(T.self)`, and the types it becomes when tables are joined (`Query2` to `Query5`): their clauses, how a query renders to a LoomCore `SQLStatement`, how rows are decoded, how it executes (fetch, count, observe, bulk update and delete), and the operator rules that keep predicates type-safe. Repositories (`06`), observation (`07`) and views (`09`) all build on it.

In this spec `Expression` always means `LoomCore.Expression`. Foundation declares a struct of the same name, so source files that import both write `LoomCore.Expression` or the alias `SQLExpression` (`12` §3.17); Loom's own sources do.

## 2. Requirements

1. MUST: `db.from(T.self)` returns a query whose clause methods are pure and order-independent; `select(…).where { … }` and `where { … }.select(…)` describe the same statement.
2. MUST: predicates are built from LoomCore `Expression` values over the generated `Columns`; a misspelled column or a type mismatch is a compile error.
3. MUST: no predicate renders `= NULL` or `<> NULL` from a `nil` literal. `col == nil` and `col != nil` render `IS NULL` and `IS NOT NULL`; `.isNull()` and `.isNotNull()` are the named forms; `.is(_:)` and `.isNot(_:)` are null-safe equality against a value that may be `nil` at run time. The named comparisons accept no `nil` literal: `col.eq(nil)` does not compile (§3.6).
4. MUST: a comparison between two `EntityID` columns or values compiles only when both identify the same entity type. `IN` against a subquery follows the same rule. `IN` against an array follows it as a deprecation warning until LoomCore 2.0 (§6.6).
5. MUST: `select` with one key path or one expression makes that value's type the row type; with two or more it makes the row a tuple of the value types. A `select` takes at least one selection. The row type is concrete from then on: after any further clause or join the query's `Row` is still `V`, so everything that depends on the row type (`observe` deduplication, `subquery`, `@Fetch`) sees it.
6. MUST: joins add a column namespace per joined table; left joins type the joined record as `Optional` and lift its columns to optional. Every clause method, `select`, `selectAll`, the fetch methods and `observe` are available after a join, in the same expression. A query joins at most four tables (five tables in all, §6.9).
7. MUST: every statement is rendered with quoted, table-qualified identifiers and bound values only. The counts of `limit(_:)` and `offset(_:)` are bound as well, so the SQL text of a query shape is constant across value changes. The limits rendered as literals are the `1` of `fetchOne()` and the `-1` of an `offset` without a `limit`; neither is a value of the caller's (§6.2 rule 9).
8. MUST: every execution of a query runs inside LoomCore's `cached {}` scope: `fetch`, `fetchOne`, `fetchCount`, each refetch of `observe`, and the bulk `update` and `delete`. The raw `db.fetch(_:as:)` of §3.7 opens no such scope; its statement is cached only when the caller wraps the call in `db.cached {}` (`10-database-and-configuration.md` §6.6 rule 3).
9. MUST: fetches of whole records load relationships per `05-relationships.md`; projections never do.
10. MUST: an unbound query (`T.all()`) executed without a database throws `LoomORMError.unboundQuery`.
11. MUST: a bulk `update` or `delete` on a joined or projected query does not compile. One that has no predicate, or assigns a primary-key column, fails before any statement reaches the database.
12. SHOULD: the rendering of a query is obtainable without executing it (`statement()`), for logging and tests.
13. SHOULD: predicates stay cheap for the type checker. The spec states the measured ceiling for comparisons written with operators (§6.5 rule 28) and declares a named method for every comparison operator and both connectives (§3.6), for predicates beyond it.
14. MAY: a raw `SQLStatement` is decodable into any `RowDecodable` or tuple of `Bindable`s.
15. MUST: a query written as one expression, with any supported number of joins followed by any clauses, type-checks within the budget of §6.5 (200 ms) and yields the row type the clauses describe, with no type annotation, when each of its closures keeps to §6.5 rule 28: at most five comparisons written with operators, and any number written with the named methods. A mistake inside one of its closures is reported at that closure with a message about the mistake, not as a failure to type-check the expression.
16. MUST: the closure of a bulk `update` runs in the caller's isolation, so it can read actor-isolated and non-`Sendable` state; only the collected assignments cross to `DatabaseActor`.
17. MUST: `eq`, `neq`, `lt`, `gt`, `lte` and `gte` exist on every expression with a `Bindable` value type, and `and` and `or` on every `Bool` expression. They render what `==`, `!=`, `<`, `>`, `<=`, `>=`, `&&` and `||` render and accept the operands those operators accept, except the `nil` literal. Each name has exactly one declaration in Loom, so that the time to type-check a predicate written with them grows linearly with its length (§6.5 rule 30).
18. MUST: `fetchCount()` returns the number of rows `fetch()` returns for the same query, whatever its clauses; that includes an aggregate projection without `GROUP BY`, which is one row (§6.2 rule 10).
19. MUST: a left-joined record decodes as `nil` only when every one of its columns is NULL in the row. A row that carries a value in any column of the record is decoded, or fails as a direct fetch of the record would; it is never reported as "no match" (§6.3 rule 15).

## 3. Public API

### 3.1 The query value

```swift
import LoomCore

/// A SELECT (or bulk UPDATE / DELETE) over one table or view.
///
/// `Row` is the element type `fetch()` returns: `From` until a `select` changes it, a column
/// value after `select(\.a)`, a tuple of column values after `select(\.a, \.b)`.
///
/// A query is a value. Every clause method returns a new query and never touches the database.
public struct Query<From: Record, Row: Sendable>: QueryProtocol {
  public var storage: QueryStorage<Self>
}

/// A query over `From` and one joined record: what `join` and `leftJoin` return on a `Query`.
/// A left-joined record appears as `Optional`. After `selectAll()` the row is a tuple of
/// records.
public struct Query2<From: Record, J1: JoinedRecord, Row: Sendable>: QueryProtocol {
  public var storage: QueryStorage<Self>
}

/// `From` and two, three and four joined records, in join order.
public struct Query3<From: Record, J1: JoinedRecord, J2: JoinedRecord, Row: Sendable>: QueryProtocol {
  public var storage: QueryStorage<Self>
}
public struct Query4<From: Record, J1: JoinedRecord, J2: JoinedRecord, J3: JoinedRecord, Row: Sendable>: QueryProtocol {
  public var storage: QueryStorage<Self>
}
public struct Query5<From: Record, J1: JoinedRecord, J2: JoinedRecord, J3: JoinedRecord, J4: JoinedRecord, Row: Sendable>: QueryProtocol {
  public var storage: QueryStorage<Self>
}

/// What the five query types share: the members that do not depend on the joined tables
/// (§3.2, §3.5), and a name for "a query of any shape" (`some QueryProtocol<UserFile, String>`).
///
/// The five types above are the only conformers; application types do not adopt it.
public protocol QueryProtocol<From, Row>: SQLRenderable {
  associatedtype From: Record
  associatedtype Row: Sendable

  /// The clauses of the query. Loom reads and writes it.
  var storage: QueryStorage<Self> { get set }
}

/// The clauses of a query of type `Q`. Opaque: it has no public member and no public
/// initializer, and it is tied to `Q`, so code outside Loom can do nothing with it except copy
/// it between two queries of the same type.
public struct QueryStorage<Q: QueryProtocol>: Sendable {
  var database: Database?
  var selection: Selection
  var joins: [JoinClause]
  var predicates: [any Expression<Bool>]
  var groupBy: [any Expression]
  var having: [any Expression<Bool>]
  var orderings: [Ordering]
  var limit: Int?
  var offset: Int?
  var isDistinct: Bool
  var loadsRelationships: Bool
  /// Decodes one row.
  var decode: @DatabaseActor @Sendable (borrowing StatementHandle, inout ManagedIndex) throws -> Q.Row
  /// `From.loadRelationships(into:on:)` while the rows are whole `From` records; `nil` once a
  /// `select` or `selectAll` has changed the row type.
  var relationshipLoader: (@DatabaseActor @Sendable (inout [Q.Row], Database) async throws -> Void)?
}

extension QueryProtocol {
  /// The database the query executes on; `nil` for unbound queries made with `T.all()`.
  public var database: Database? { get set }
}

extension Database {
  /// Starts a query over `type`, bound to this database.
  public nonisolated func from<T: Record>(_ type: T.Type) -> Query<T, T>
}

extension Record {
  /// Starts an unbound query over `Self`. Execute it with `fetch(on:)`, or use it as a
  /// `ViewDefinition.query` or a subquery.
  public static func all() -> Query<Self, Self>
}
```

There is one query type per number of tables, and the type changes as tables are joined:

```swift
db.from(UserFile.self)                               // Query<UserFile, UserFile>
  .join(File.self) { $0.fileID == $1.id }            // Query2<UserFile, File, UserFile>
  .leftJoin(User.self) { $0.userID == $2.id }        // Query3<UserFile, File, User?, UserFile>
  .select { ($1.path, $2.name) }                     // Query3<UserFile, File, User?, (String, String?)>
```

Callers rarely write these types: a chain is one expression and its type is inferred. A function that returns or accepts a query without fixing its shape names the protocol, `some QueryProtocol<UserFile, String>`; through the protocol the shared members are available (`order(_:)` by key path, `limit`, `offset`, `distinct`, `fetch`, `fetchOne`, `fetchCount`, `observe`, `statement`, `subquery`), and the members that take a closure over the tables are not, because their parameter list depends on the concrete type.

`Selection`, `JoinClause` and the column-alias bookkeeping are internal. No query type has a public initializer: `from` and `all` are the only sources, and `join` and `leftJoin` the only way to the joined types.

What a query stores, and why it is `Sendable`:

- the *results* of the caller's clause closures: expression values, orderings and numbers. Every LoomCore expression is `Sendable`. The closures themselves are called once and never stored (§6.1 rule 2);
- two functions that Loom creates, `decode` and `relationshipLoader`. `from` and `all` set them to `From.read` and `From.loadRelationships`; `select` and `selectAll` replace `decode` with one that reads the selected values or records and set `relationshipLoader` to `nil`; `join` keeps both. They are `@Sendable` and capture only metatypes, never a value the caller supplied.

`Row` cannot be decoded from its type alone, because a tuple cannot conform to a protocol; that is why the decoder is stored.

### 3.2 Filtering, ordering, grouping, paging

```swift
/// Sort direction for `order`.
public enum SortDirection: Sendable { case asc, desc }

/// `NULLS FIRST` / `NULLS LAST`.
public enum NullOrdering: Sendable { case first, last }

/// One `ORDER BY` term.
public struct Ordering: Sendable {
  public init(_ expression: some Expression, _ direction: SortDirection = .asc, nulls: NullOrdering? = nil)
}

extension Expression {
  /// `expr ASC` / `expr DESC` for use inside `order { [...] }`.
  public func asc(nulls: NullOrdering? = nil) -> Ordering
  public func desc(nulls: NullOrdering? = nil) -> Ordering
}

// Clauses that do not depend on the joined tables: declared once, for every query type.
extension QueryProtocol {
  /// Orders by one column of `From`. Repeated calls append terms.
  public func order<V>(
    _ column: KeyPath<From.Columns, ColumnExpression<V>>,
    _ direction: SortDirection = .asc,
    nulls: NullOrdering? = nil
  ) -> Self

  /// `LIMIT n`. Bound as a parameter.
  public func limit(_ count: Int) -> Self

  /// `OFFSET n`. Bound as a parameter. A query with an offset and no limit renders
  /// `LIMIT -1 OFFSET ?`.
  public func offset(_ count: Int) -> Self

  /// `SELECT DISTINCT`.
  public func distinct() -> Self

  /// Skips relationship loading for record fetches. No effect on projections.
  public func excludingRelationships() -> Self
}

// Clauses whose closure receives the column namespaces: members of each query type, with one
// closure parameter per table. These are the members of `Query`; §3.4 gives the joined types.
extension Query {
  /// Adds a predicate. Several `where` calls are folded with `AND` in call order and render
  /// what `&&` between the same predicates in one closure renders (§6.2 rule 8).
  ///
  /// The closure receives one `Columns` namespace per table in the query, in order:
  /// `From.Columns` first, then each join's. Here that is a single parameter, so `$0` is
  /// `From.Columns`. The closure runs once, inside this call.
  public func `where`<E: Expression>(
    _ build: (From.Columns) -> E
  ) -> Self where E.ExpressionValue == Bool

  /// Orders by arbitrary expressions over all tables. Repeated calls append terms.
  public func order(
    _ build: (From.Columns) -> [Ordering]
  ) -> Self

  /// `GROUP BY` the given expressions. Repeated calls append terms.
  public func group(
    by build: (From.Columns) -> [any Expression]
  ) -> Self

  /// `HAVING`. Several calls are folded with `AND` in call order, as for `where`
  /// (§6.2 rule 8).
  public func having<E: Expression>(
    _ build: (From.Columns) -> E
  ) -> Self where E.ExpressionValue == Bool
}
```

Clause closures are not `@escaping` and not `@Sendable`: they are called before the clause method returns and only their result is kept.

### 3.3 Projections

```swift
// Members of each query type; these are the members of `Query`. A projection returns the same
// query type with another `Row`.
extension Query {
  /// Selects one column of `From`. The row becomes the column's value type:
  /// `select(\.size)` is `Query<UserFile, Int>`.
  public func select<V: Bindable>(
    _ column: KeyPath<From.Columns, ColumnExpression<V>>
  ) -> Query<From, V>

  /// Selects two or more columns of `From`. The row becomes a tuple of the column value types.
  public func select<V0: Bindable, V1: Bindable, each V: Bindable>(
    _ first: KeyPath<From.Columns, ColumnExpression<V0>>,
    _ second: KeyPath<From.Columns, ColumnExpression<V1>>,
    _ rest: repeat KeyPath<From.Columns, ColumnExpression<each V>>
  ) -> Query<From, (V0, V1, repeat each V)>

  /// Selects one expression, which may be an aggregate. The row becomes its value type, which
  /// must be `Bindable` so it can be decoded.
  public func select<E: Expression>(
    _ build: (From.Columns) -> E
  ) -> Query<From, E.ExpressionValue> where E.ExpressionValue: Bindable

  /// Selects two or more expressions as a tuple. Every value type must be `Bindable`.
  public func select<E0: Expression, E1: Expression, each E: Expression>(
    _ build: (From.Columns) -> (E0, E1, repeat each E)
  ) -> Query<From, (E0.ExpressionValue, E1.ExpressionValue, repeat (each E).ExpressionValue)>
    where E0.ExpressionValue: Bindable, E1.ExpressionValue: Bindable, repeat (each E).ExpressionValue: Bindable

  /// `selectAll()` returns one record per table, so it exists on the joined types (§3.4).
  @available(*, unavailable, message: "selectAll() needs a join; an unjoined query already returns whole records")
  public func selectAll() -> Self
}
```

A single selection has an overload of its own, and the tuple overloads take two fixed selections before the pack. Two things follow:

- `select()` with nothing selected does not exist.
- The row type of a single selection is the value type itself, written without a pack: `db.from(UserFile.self).select(\.size)` is `Query<UserFile, Int>`. `Int` is `Equatable` and `Bindable`, so `observe` picks its deduplicating overload and `.subquery` exists, also at the end of a longer chain. A pack never stands for exactly one selection. With a declaration returning `(V0, repeat each V)`, Swift 6.4 does not reduce the row type of an empty pack to `V0` inside the expression that made it: a chained `.subquery` is rejected and a chained `observe` falls back to the plain overload (requirement 5).

The parameter packs in `select` range over the selected *values* only and resolve from the arguments of one call. The joined tables are not a pack (§10).

Relationship properties are not members of `Columns`, so `select(\.file)` does not compile.

### 3.4 Joins

```swift
/// What a query can join: a record (`join`) or an optional record (`leftJoin`). `Columns` is
/// the namespace later clauses receive for the joined table.
///
/// `Record` refines this protocol (`01` §3.3) and `Optional` conforms when it wraps a record.
/// Those are the only conformances; application types do not adopt it.
public protocol JoinedRecord: RowDecodable {
  associatedtype Columns: ColumnNamespace
}

/// A left-joined record: `nil` when every column of the record is NULL in the row, which is
/// what a left join produces where it found no match (§6.3 rule 15).
extension Optional: RowDecodable where Wrapped: Record {
  /// Covers `Wrapped.columnNames.count` columns. They are probed in order with
  /// `StatementHandle.isNull(at:)` (`12` §3.7). If every one of them is NULL the result is `nil`
  /// and `index` moves past them. Otherwise `Wrapped.read` decodes them and throws what it
  /// throws for any row.
  public static func read(from stmt: borrowing StatementHandle, startingAt index: inout ManagedIndex) throws -> Wrapped?
}
extension Optional: JoinedRecord where Wrapped: Record {
  public typealias Columns = NullableColumns<Wrapped.Columns>
}

/// Wraps a column namespace so every column reads as optional.
@dynamicMemberLookup
public struct NullableColumns<Base: ColumnNamespace>: ColumnNamespace {
  public init(qualifier: String)

  /// A non-optional column becomes `ColumnExpression<V?>`.
  public subscript<V>(dynamicMember keyPath: KeyPath<Base, ColumnExpression<V>>) -> ColumnExpression<V?>

  /// An already-optional column keeps its type; no `V??`.
  public subscript<V>(dynamicMember keyPath: KeyPath<Base, ColumnExpression<V?>>) -> ColumnExpression<V?>
}

extension Query {
  /// `JOIN other [AS alias] ON predicate`. The result has `Other.Columns` as the last closure
  /// parameter of every clause.
  ///
  /// The `on` closure takes the namespaces of every table already in the query, then the
  /// joined table's, as separate parameters: `$0`, `$1`, … or named.
  public func join<Other: Record, E: Expression>(
    _ other: Other.Type,
    as alias: String? = nil,
    on build: (From.Columns, Other.Columns) -> E
  ) -> Query2<From, Other, Row> where E.ExpressionValue == Bool

  /// `LEFT JOIN other [AS alias] ON predicate`. The joined record is `Optional` and, in later
  /// clauses, its columns are lifted to optional types. Inside this `on` closure they have
  /// their own types.
  public func leftJoin<Other: Record, E: Expression>(
    _ other: Other.Type,
    as alias: String? = nil,
    on build: (From.Columns, Other.Columns) -> E
  ) -> Query2<From, Other?, Row> where E.ExpressionValue == Bool
}
```

`Optional` does not conform to `Record`, so an optional record is accepted only as a joined record: `db.from(UserFile?.self)` does not compile ("instance method 'from' requires that 'UserFile?' conform to 'Record'"), and neither does `EntityID<UserFile?, Int>` ("type 'UserFile?' does not conform to protocol 'Record'"). Its `RowDecodable` conformance is public, so `db.fetch(statement, as: UserFile?.self)` (§3.7) compiles and decodes an all-NULL row as `nil`, the meaning it has in a left join. §6.3 rule 15 gives the rule and its one limit, a matched row whose columns are all NULL.

**The joined query types.** `Query2` to `Query5` have the members `Query` has in §3.2 and §3.3 (`where`, `order { }`, `group(by:)`, `having`, the four `select` forms), each with one more closure parameter per joined table and returning its own type. They add `selectAll()`, and all but `Query5` have `join` and `leftJoin`, which return the next type:

| Type | Closure parameters | Row of `selectAll()` | `join(Other.self)` returns |
|---|---|---|---|
| `Query<From, Row>` | `(From.Columns)` | unavailable | `Query2<From, Other, Row>` |
| `Query2<From, J1, Row>` | `(From.Columns, J1.Columns)` | `(From, J1)` | `Query3<From, J1, Other, Row>` |
| `Query3<From, J1, J2, Row>` | `(From.Columns, J1.Columns, J2.Columns)` | `(From, J1, J2)` | `Query4<From, J1, J2, Other, Row>` |
| `Query4<From, J1, J2, J3, Row>` | `(From.Columns, J1.Columns, J2.Columns, J3.Columns)` | `(From, J1, J2, J3)` | `Query5<From, J1, J2, J3, Other, Row>` |
| `Query5<From, J1, J2, J3, J4, Row>` | `(From.Columns, J1.Columns, J2.Columns, J3.Columns, J4.Columns)` | `(From, J1, J2, J3, J4)` | unavailable |

`leftJoin(Other.self)` returns the same type as `join` with `Other?` in place of `Other`. The members of `Query2` in full:

```swift
extension Query2 {
  public func `where`<E: Expression>(
    _ build: (From.Columns, J1.Columns) -> E
  ) -> Self where E.ExpressionValue == Bool

  public func order(_ build: (From.Columns, J1.Columns) -> [Ordering]) -> Self

  public func group(by build: (From.Columns, J1.Columns) -> [any Expression]) -> Self

  public func having<E: Expression>(
    _ build: (From.Columns, J1.Columns) -> E
  ) -> Self where E.ExpressionValue == Bool

  /// Key paths select columns of `From`; use the closure form for columns of joined tables.
  public func select<V: Bindable>(
    _ column: KeyPath<From.Columns, ColumnExpression<V>>
  ) -> Query2<From, J1, V>

  public func select<V0: Bindable, V1: Bindable, each V: Bindable>(
    _ first: KeyPath<From.Columns, ColumnExpression<V0>>,
    _ second: KeyPath<From.Columns, ColumnExpression<V1>>,
    _ rest: repeat KeyPath<From.Columns, ColumnExpression<each V>>
  ) -> Query2<From, J1, (V0, V1, repeat each V)>

  public func select<E: Expression>(
    _ build: (From.Columns, J1.Columns) -> E
  ) -> Query2<From, J1, E.ExpressionValue> where E.ExpressionValue: Bindable

  public func select<E0: Expression, E1: Expression, each E: Expression>(
    _ build: (From.Columns, J1.Columns) -> (E0, E1, repeat each E)
  ) -> Query2<From, J1, (E0.ExpressionValue, E1.ExpressionValue, repeat (each E).ExpressionValue)>
    where E0.ExpressionValue: Bindable, E1.ExpressionValue: Bindable, repeat (each E).ExpressionValue: Bindable

  /// Selects every table of the query as a tuple of records, `From` first, then the joined
  /// records in join order. A left-joined record appears as `Optional`.
  public func selectAll() -> Query2<From, J1, (From, J1)>

  public func join<Other: Record, E: Expression>(
    _ other: Other.Type,
    as alias: String? = nil,
    on build: (From.Columns, J1.Columns, Other.Columns) -> E
  ) -> Query3<From, J1, Other, Row> where E.ExpressionValue == Bool

  public func leftJoin<Other: Record, E: Expression>(
    _ other: Other.Type,
    as alias: String? = nil,
    on build: (From.Columns, J1.Columns, Other.Columns) -> E
  ) -> Query3<From, J1, Other?, Row> where E.ExpressionValue == Bool
}
```

`Query3`, `Query4` and `Query5` repeat these declarations with the parameter lists and result types of the table. `Query5` declares `join` and `leftJoin` as unavailable, so that the limit has a message of its own:

```swift
extension Query5 {
  @available(*, unavailable, message: "a query joins at most 4 tables; use a view or raw SQL for more")
  public func join<Other: Record, E: Expression>(
    _ other: Other.Type,
    as alias: String? = nil,
    on build: (From.Columns, J1.Columns, J2.Columns, J3.Columns, J4.Columns, Other.Columns) -> E
  ) -> Never where E.ExpressionValue == Bool

  // leftJoin likewise.
}
```

`join` and `leftJoin` keep `Row`. Joining after a `select` is allowed; the selection made earlier stays, and later clauses see the new namespace.

**Qualifiers and aliases.** Every table of a query has a qualifier: its alias when one is given, otherwise its table name. `join(File.self, as: "f")` renders the clause as `"file" AS "f"` and every column of that namespace as `"f"."path"`. `From` has no alias; a self-join puts the alias on the joined side (§5 row 6).

Qualifiers must be distinct within a query, compared without regard to ASCII case. `join` and `leftJoin` check this when they are called and stop the program with a precondition failure that names the qualifier: `Query: the qualifier "attributes" is already used in this query; give the join an alias with join(_:as:on:)`. Joining a table that the query already contains therefore needs an alias. The rule and its reasons are in §6.9 rule 42.

### 3.5 Execution

```swift
// Execution does not depend on the joined tables: declared once, for every query type.
extension QueryProtocol {
  /// Renders the SELECT without executing it. This is the requirement of `SQLRenderable`
  /// (`09` §3.1), which lets an unbound query be a `ViewDefinition.query`.
  public func statement() -> SQLStatement

  /// Executes the SELECT and decodes every row. Record rows get their relationships loaded
  /// unless `excludingRelationships()` was called.
  ///
  /// - Parameter database: overrides the bound database; required for unbound queries.
  public func fetch(on database: Database? = nil) async throws -> [Row]

  /// `fetch` with `LIMIT 1`; returns the first row or `nil`. The `1` is a literal in the SQL
  /// text, not a bound value, and replaces any `limit` of the query. An `offset` is kept and
  /// stays bound: `LIMIT 1 OFFSET ?` (§6.2 rules 9 and 11).
  public func fetchOne(on database: Database? = nil) async throws -> Row?

  /// The number of rows `fetch` would return.
  ///
  /// A query of whole records (no `select`; `selectAll()` counts as whole records) without
  /// `GROUP BY`, `HAVING`, `DISTINCT`, `LIMIT` or `OFFSET` renders
  /// `SELECT COUNT(*) FROM "t" [<joins>] [WHERE …]`. Every other query, which includes every
  /// `select` projection, renders `SELECT COUNT(*) FROM (<query>)`, because the short form
  /// counts the wrong thing for it (§6.2 rule 10).
  public func fetchCount(on database: Database? = nil) async throws -> Int

  /// Re-runs `fetch` after every commit that touches the tables it read and delivers every
  /// result. A second overload in `extension QueryProtocol where Row: Equatable` suppresses
  /// results equal to the last one delivered; both are specified in `07-observation.md` §3.3.
  /// On an unbound query without `on:` the observation fails with `.unboundQuery` on its first
  /// `next()`.
  public func observe(on database: Database? = nil) -> ValueObservation<[Row]>
}

/// Assignment collector for bulk updates. A value: it holds the assigned expressions, which
/// are `Sendable`.
///
///     try await db.from(UserFile.self).where { $0.userID == user.id }.update {
///       $0.set(\.count, to: $0.count + 1)
///       $0.set(\.size, to: 0)
///     }
@dynamicMemberLookup
public struct Updates<From: TableRecord>: Sendable {
  /// The column itself, for use on the right-hand side of an assignment.
  public subscript<V>(dynamicMember keyPath: KeyPath<From.Columns, ColumnExpression<V>>) -> ColumnExpression<V> { get }

  /// `"column" = ?`.
  public mutating func set<V: Bindable>(_ column: KeyPath<From.Columns, ColumnExpression<V>>, to value: V)

  /// `"column" = <expression>`.
  public mutating func set<V: Bindable, E: Expression>(
    _ column: KeyPath<From.Columns, ColumnExpression<V>>,
    to expression: E
  ) where E.ExpressionValue == V
}

/// Bulk writes are members of `Query` alone, for a table record and whole-record rows: a
/// query with a join is another type, and a projection has another `Row`.
extension Query where Row == From, From: TableRecord {
  /// `DELETE FROM "t" WHERE …`. Returns the number of deleted rows. Refuses to run without a
  /// predicate unless `allRows: true` is passed.
  public func delete(on database: Database? = nil, allRows: Bool = false) async throws -> Int

  /// `UPDATE "t" SET … WHERE …` with assignments collected from `build`. Returns the number of
  /// updated rows. Refuses to run without a predicate unless `allRows: true` is passed.
  ///
  /// `build` runs once, in the caller's isolation, before the method first suspends: it may
  /// read actor-isolated state and capture non-`Sendable` values. `isolation` is filled in by
  /// the compiler; callers do not pass it.
  public func update(
    on database: Database? = nil,
    allRows: Bool = false,
    isolation: isolated (any Actor)? = #isolation,
    _ build: (inout Updates<From>) -> Void
  ) async throws -> Int

  /// Sets one column to a value for every matching row.
  public func update<V: Bindable>(
    _ column: KeyPath<From.Columns, ColumnExpression<V>>,
    to value: V,
    on database: Database? = nil,
    allRows: Bool = false
  ) async throws -> Int
}

extension QueryProtocol where Row: Bindable {
  /// The query as a scalar subquery expression, for `in(_:)` and comparisons.
  public var subquery: Subquery<Row> { get }
}

/// A SELECT rendered as `(SELECT …)` inside another statement. Holds the rendered statement
/// (text and binders) of the query it was made from.
public struct Subquery<Value: Bindable>: Expression {
  public typealias ExpressionValue = Value
  public init(_ statement: SQLStatement)
  public func append(to builder: inout SQLBuilder)
}

/// `(needle IN (SELECT …))` / `(needle NOT IN (SELECT …))`, with exactly one pair of
/// parentheses around the SELECT.
public struct InSubquery<Needle: Expression, Value: Bindable>: Expression {
  public typealias ExpressionValue = Bool
  public func append(to builder: inout SQLBuilder)
}

extension Expression where ExpressionValue: Bindable {
  public func `in`(_ subquery: Subquery<ExpressionValue>) -> InSubquery<Self, ExpressionValue>
  public func notIn(_ subquery: Subquery<ExpressionValue>) -> InSubquery<Self, ExpressionValue>
}

extension Expression {
  /// For an optional-valued needle against a subquery of the wrapped type.
  public func `in`<Wrapped: Bindable>(_ subquery: Subquery<Wrapped>) -> InSubquery<Self, Wrapped> where ExpressionValue == Wrapped?
  public func notIn<Wrapped: Bindable>(_ subquery: Subquery<Wrapped>) -> InSubquery<Self, Wrapped> where ExpressionValue == Wrapped?
}
```

Bulk `update` and `delete` exist on `Query<From, From>` over a table record and nowhere else. On a joined query the call does not compile ("value of type 'Query2<UserFile, File, UserFile>' has no member 'delete'"), and neither does it on a projection (the constraint `Row == From` fails: "requires the types … 'Int' and 'UserFile' be equivalent", worded slightly differently for a chained and for a split expression). SQLite's `DELETE` has no join form and Loom does not render `UPDATE … FROM`, so a condition on another table is written as a subquery predicate (§5 row 19).

### 3.6 Operators and NULL

LoomCore provides `==`, `!=`, `<`, `>`, `<=`, `>=` (with mixed-optionality overloads), `== nil` / `!= nil` rendering `IS NULL` / `IS NOT NULL` (`12` §3.12), `&&`, `||`, `!`, `+ - * / %`, `like` (also on `String?`), `isNull`, `isNotNull`, typed `in(array:)` / `in(values:)` (`12` §3.13), `ifNull`, and the function set. Loom adds a named form of each comparison operator and connective, SQL `IS`, and `BETWEEN`:

```swift
// Named forms of the comparison operators. Each name is declared once, here, and nowhere else
// in Loom (requirement 17).
extension Expression where ExpressionValue: Bindable {
  /// `(self = other)`: the named form of `==`.
  ///
  /// `other` is a value or an expression whose value type is this expression's, its optional,
  /// or its wrapped type. The `nil` literal is not accepted; use `isNull()`.
  public func eq<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
    where R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
          ExpressionValue.NonNull: Equatable

  /// `(self <> other)`: the named form of `!=`. Operands as for `eq`.
  public func neq<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
    where R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
          ExpressionValue.NonNull: Equatable

  /// `(self < other)`: the named form of `<`. Operands as for `eq`, of a `Comparable` type.
  public func lt<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
    where R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
          ExpressionValue.NonNull: Comparable

  /// `(self > other)`: the named form of `>`.
  public func gt<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
    where R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
          ExpressionValue.NonNull: Comparable

  /// `(self <= other)`: the named form of `<=`.
  public func lte<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
    where R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
          ExpressionValue.NonNull: Comparable

  /// `(self >= other)`: the named form of `>=`.
  public func gte<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
    where R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
          ExpressionValue.NonNull: Comparable
}

// Named forms of the connectives.
extension Expression where ExpressionValue == Bool {
  /// `(self AND other)`: the named form of `&&`.
  public func and<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
    where R.ExpressionValue == Bool

  /// `(self OR other)`: the named form of `||`.
  public func or<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
    where R.ExpressionValue == Bool
}

extension Expression where ExpressionValue: Bindable {
  /// SQL `IS`: null-safe equality with a value. `NULL IS NULL` is true. Renders `(expr IS ?)`.
  /// For an optional-valued expression the argument is optional, so a run-time `nil` works
  /// and so does the literal: `col.is(nil)`.
  public func `is`(_ value: ExpressionValue) -> BinaryOperation<Self, ExpressionValue, Bool>
  /// SQL `IS NOT`.
  public func isNot(_ value: ExpressionValue) -> BinaryOperation<Self, ExpressionValue, Bool>

  /// SQL `IS` between two expressions of the same value type.
  public func `is`<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool> where R.ExpressionValue == ExpressionValue
  public func isNot<R: Expression>(_ other: R) -> BinaryOperation<Self, R, Bool> where R.ExpressionValue == ExpressionValue
}

/// `(operand BETWEEN ? AND ?)`.
public struct BetweenExpression<Operand: Expression, Bound: Bindable>: Expression {
  public typealias ExpressionValue = Bool
  public func append(to builder: inout SQLBuilder)
}

extension Expression where ExpressionValue: Bindable & Comparable {
  public func between(_ low: ExpressionValue, _ high: ExpressionValue) -> BetweenExpression<Self, ExpressionValue>
}

extension Expression {
  /// For an optional-valued operand. NULL operands do not match.
  public func between<Wrapped: Bindable & Comparable>(_ low: Wrapped, _ high: Wrapped) -> BetweenExpression<Self, Wrapped>
    where ExpressionValue == Wrapped?
}
```

Which form to use:

| Intent | Write | Renders |
|---|---|---|
| column is NULL | `$0.deletedAt == nil` or `$0.deletedAt.isNull()` | `("t"."deleted_at" IS NULL)` |
| column is not NULL | `$0.deletedAt != nil` or `$0.deletedAt.isNotNull()` | `("t"."deleted_at" IS NOT NULL)` |
| equal to a value that is never `nil` | `$0.name == name` | `("t"."name" = ?)` |
| equal to an optional value, `nil` meaning "is NULL" | `$0.nick.is(nick)` | `("t"."nick" IS ?)` |
| equal to an optional value, `nil` meaning "match nothing" | `$0.nick == nick` | `("t"."nick" = ?)` |

`$0.nick == nick` with `nick == nil` at run time binds NULL and matches no row. That is SQL's meaning of `=` and is kept: the SQL text of a query must not depend on its values (requirement 7). When `nil` should match NULL rows, `.is(_:)` says so.

**Named comparisons.** `eq`, `neq`, `lt`, `gt`, `lte`, `gte`, `and` and `or` build the same `BinaryOperation` values as `==`, `!=`, `<`, `>`, `<=`, `>=`, `&&` and `||`, so the SQL is the same (§5 rows 23 and 24). They exist for the type checker: each name has one declaration, where each comparison operator has three or four overloads, and that is what keeps a predicate of many terms cheap (§6.5 rules 28 to 30).

`NonNull` is an associated type of `Bindable` (`12` §3.21): `Wrapped.NonNull` for `Optional<Wrapped>`, and the type itself for every other type. The constraint `R.ExpressionValue.NonNull == ExpressionValue.NonNull` therefore accepts, in one declaration, the combinations that LoomCore's operators declare as separate overloads: both sides of one type, either side the optional of the other, both optional. The argument is a value or an expression:

```swift
$0.size.gt(1024)                // column with a value
$0.userID.eq(user.id)           // typed-id column with an id
$0.createdAt.gte(maybeDate)     // TextDate? column with a TextDate?; nil binds NULL and matches nothing, as with >=
$1.size.lt(10)                  // left-joined column, ColumnExpression<Int?>, with an Int
$0.id.eq($1.userID)             // column with column; the second is optional after a left join
$0.size.sum().gt(10)            // aggregate, Int?, with an Int
$0.size.gt(1024).or($0.count.eq(0)).and($0.userID.neq(user.id))
```

`and` and `or` have no precedence between them: a chain nests in call order. The last line renders `((("user_file"."size" > ?) OR ("user_file"."count" = ?)) AND ("user_file"."user_id" <> ?))`, whereas `$0.size > 1024 || $0.count == 0 && $0.userID != user.id` groups the `AND` first. Named comparisons may also be joined with `&&` and `||`.

What does not compile, with the compiler's message (Swift 6.4.2):

| Call | Message |
|---|---|
| `$0.size.eq("x")` | "instance method 'eq' requires the types 'Int' and 'String' be equivalent" |
| `$0.userID.eq(file.id)` (§6.6 rule 33) | "instance method 'eq' requires the types 'EntityID<User, Int>' and 'EntityID<File, UUID>' be equivalent" |
| `$0.size.eq(nil)` | "generic parameter 'R' could not be inferred" |
| `$0.size.gt(1).and($0.count)` | "instance method 'and' requires the types 'ColumnExpression<Int>.ExpressionValue' (aka 'Int') and 'Bool' be equivalent" |
| `$0.kind.lt(Kind.archived)`, `Kind` a raw-value enum that is not `Comparable` | "instance method 'lt' requires that 'Kind' conform to 'Comparable'" |

The `nil` literal is refused on purpose, so that no named comparison can render `= NULL` (requirement 3). A NULL test is `isNull()`, `isNotNull()` or `== nil`; equality with a value that may be `nil` and should then match NULL rows is `is(_:)`. An implicit member needs its type written, `$0.kind.eq(Kind.archived)` and not `.eq(.archived)`, because the parameter is generic ("type 'Expression' has no member 'archived'"); the operators have the same limit.

`Bindable` refines `Expression`, so these methods are members of plain values as well, as `is` and `between` are: `1.lt($0.size)` renders `(? < "user_file"."size")`.

### 3.7 Raw statements

```swift
extension Database {
  /// Executes `statement` and decodes every row with `R.read`.
  ///
  /// The call opens no `cached {}` scope: outside one, the statement is prepared for this call
  /// and finalised after it. Wrap a hot statement in `db.cached { }` (`10` §6.6 rule 3).
  public func fetch<R: RowDecodable>(_ statement: SQLStatement, as type: R.Type) async throws -> [R]

  /// Executes `statement` and decodes every row as a tuple of bindables, in column order.
  /// Not cached unless the caller is inside `db.cached { }`, as above.
  public func fetch<each V: Bindable>(_ statement: SQLStatement, as type: (repeat each V).Type) async throws -> [(repeat each V)]
}
```

Model metadata interpolates into raw SQL:

```swift
let minSize = 1024
let stmt: SQLStatement = """
  SELECT \(UserFile.selectList, mode: .raw) FROM \(UserFile.tableName, mode: .raw)
  WHERE \(UserFile.columns.size > minSize)
  """
let rows = try await db.fetch(stmt, as: UserFile.self)
```

`selectList` and `tableName` are trusted identifiers from generated code; `.raw` is appropriate. `UserFile.columns.size` is a `ColumnExpression` and interpolates as an expression with its values bound. Rows fetched this way have relationship properties at `nil` / `[]` (see `05` §6.5).

Neither overload enables statement caching, unlike the execution of a query (§6.3 rule 20). A raw statement often has a text of its own per call site, or a shape that changes from call to call, and would push the generated statements out of the cache. A caller with a hot raw statement opts in: `try await db.cached { try await db.fetch(stmt, as: UserFile.self) }` (`10` §6.6 rule 3). Inside a `cached {}` scope that is already open, a `write {}` wrapped in one for example, the raw statement is cached like any other.

## 4. Macro expansion

None. The DSL consumes `Columns`, `selectList`, `tableName`, `read` from `01-models-and-macros.md`.

## 5. Generated SQL

All statements for the running example. `<UF>` stands for `UserFile.selectList`, that is `"user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count"`.

SQL is shown in the normalised form defined in `00` (Conventions): whitespace runs collapsed, no space inside parentheses or before commas. LoomCore's `SQLBuilder` joins fragments with single spaces, so `statement().sql` reads `( "user_file"."size" > ? )` and `SUM( "user_file"."size" )` where this table shows `("user_file"."size" > ?)` and `SUM("user_file"."size")`. Tests compare through `normalizedSQL(_:)` from `LoomTesting`.

| # | Swift | SQL |
|---|---|---|
| 1 | `db.from(UserFile.self).where { $0.size > 1024 }` | `SELECT <UF> FROM "user_file" WHERE ("user_file"."size" > ?)` |
| 2 | `db.from(UserFile.self).select(\.size, \.count).where { $0.userID == user.id }` | `SELECT "user_file"."size", "user_file"."count" FROM "user_file" WHERE ("user_file"."user_id" = ?)` |
| 3 | `db.from(UserFile.self).select { ($0.userID, $0.size.sum()) }.group { [$0.userID] }.having { $0.size.sum() > 10 }` | `SELECT "user_file"."user_id", SUM("user_file"."size") FROM "user_file" GROUP BY "user_file"."user_id" HAVING (SUM("user_file"."size") > ?)` |
| 4 | `db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.select { ($0.id, $1.path) }` | `SELECT "user_file"."id", "file"."path" FROM "user_file" JOIN "file" ON ("user_file"."file_id" = "file"."id")` |
| 5 | `db.from(User.self).leftJoin(UserFile.self) { $0.id == $1.userID }.selectAll()` | `SELECT "user"."id", "user"."name", <UF> FROM "user" LEFT JOIN "user_file" ON ("user"."id" = "user_file"."user_id")` |
| 6 | `db.from(Attributes.self).join(Attributes.self, as: "other") { $0.userFileID == $1.userFileID && $0.id != $1.id }.select { ($0.key, $1.key) }` | `SELECT "attributes"."key", "other"."key" FROM "attributes" JOIN "attributes" AS "other" ON (("attributes"."user_file_id" = "other"."user_file_id") AND ("attributes"."id" <> "other"."id"))` |
| 7 | `db.from(UserFile.self).order(\.size, .desc).order(\.id).limit(20).offset(40)` | `SELECT <UF> FROM "user_file" ORDER BY "user_file"."size" DESC, "user_file"."id" ASC LIMIT ? OFFSET ?` |
| 8 | `db.from(UserFile.self).where { $0.userID == user.id }.update { $0.set(\.count, to: $0.count + 1); $0.set(\.size, to: 0) }` | `UPDATE "user_file" SET "count" = ("user_file"."count" + ?), "size" = ? WHERE ("user_file"."user_id" = ?)` |
| 9 | `db.from(Attributes.self).where { $0.key.like("tmp%") }.delete()` | `DELETE FROM "attributes" WHERE ("attributes"."key" LIKE ?)` |
| 10 | `db.from(UserFile.self).where { $0.userID.in(db.from(User.self).select(\.id).where { $0.name.like("a%") }.subquery) }` | `SELECT <UF> FROM "user_file" WHERE ("user_file"."user_id" IN (SELECT "user"."id" FROM "user" WHERE ("user"."name" LIKE ?)))` |
| 11 | `db.from(UserFile.self).where { $0.size > 0 }.fetchCount()` | `SELECT COUNT(*) FROM "user_file" WHERE ("user_file"."size" > ?)` |
| 12 | `db.from(UserFile.self).group { [$0.userID] }.fetchCount()` | `SELECT COUNT(*) FROM (SELECT <UF> FROM "user_file" GROUP BY "user_file"."user_id")` |
| 13 | `db.from(UserFile.self).where { $0.file.isNull() }` | does not compile: `file` is not a column |
| 14 | `db.from(AuditEntry.self).where { $0.createdAt == nil \|\| $0.createdAt > TextDate(cutoff) }` | `SELECT … FROM "audit_log" WHERE (("audit_log"."created_at" IS NULL) OR ("audit_log"."created_at" > ?))` |
| 15 | `db.from(AuditEntry.self).where { $0.createdAt.is(maybeDate) }` | `SELECT … FROM "audit_log" WHERE ("audit_log"."created_at" IS ?)` |
| 16 | `db.from(UserFile.self).where { $0.size.between(1, 100) && $0.fileID.in(array: ids) }` | `SELECT <UF> FROM "user_file" WHERE (("user_file"."size" BETWEEN ? AND ?) AND ("user_file"."file_id" IN (?, ?, ?)))` |
| 17 | `db.from(AuditEntry.self).where { $0.revision > 0 }.update(\.actor, to: "system")` | `UPDATE "audit_log" SET "actor" = ?, "revision" = ("audit_log"."revision" + 1) WHERE ("audit_log"."revision" > ?)` |
| 18 | `db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.leftJoin(Attributes.self) { $0.id == $2.userFileID }.where { $2.key == nil && $1.path.like("a%") }.select { ($0.id, $1.path, $2.value) }` | `SELECT "user_file"."id", "file"."path", "attributes"."value" FROM "user_file" JOIN "file" ON ("user_file"."file_id" = "file"."id") LEFT JOIN "attributes" ON ("user_file"."id" = "attributes"."user_file_id") WHERE (("attributes"."key" IS NULL) AND ("file"."path" LIKE ?))` |
| 19 | `db.from(UserFile.self).where { $0.fileID.in(db.from(File.self).where { $0.path.like("b%") }.select(\.id).subquery) }.delete()` | `DELETE FROM "user_file" WHERE ("user_file"."file_id" IN (SELECT "file"."id" FROM "file" WHERE ("file"."path" LIKE ?)))` |
| 20 | `db.from(UserFile.self).select { $0.size.sum() }.fetchCount()` | `SELECT COUNT(*) FROM (SELECT SUM("user_file"."size") FROM "user_file")` |
| 21 | `db.from(UserFile.self).select(\.size).where { $0.size > 5 }.fetchCount()` | `SELECT COUNT(*) FROM (SELECT "user_file"."size" FROM "user_file" WHERE ("user_file"."size" > ?))` |
| 22 | `db.from(UserFile.self).join(File.self) { $0.fileID == $1.id }.order(\.size).fetchCount()` | `SELECT COUNT(*) FROM "user_file" JOIN "file" ON ("user_file"."file_id" = "file"."id")` |
| 23 | `db.from(UserFile.self).where { $0.size.gt(1024).or($0.count.eq(0)) }` | `SELECT <UF> FROM "user_file" WHERE (("user_file"."size" > ?) OR ("user_file"."count" = ?))` |
| 24 | `db.from(User.self).leftJoin(UserFile.self) { $0.id.eq($1.userID) }.where { $1.size.lt(10).or($1.id.isNull()) }` | `SELECT "user"."id", "user"."name" FROM "user" LEFT JOIN "user_file" ON ("user"."id" = "user_file"."user_id") WHERE (("user_file"."size" < ?) OR ("user_file"."id" IS NULL))` |
| 25 | `db.from(UserFile.self).where { $0.size > 1024 }.where { $0.count > 0 }` | `SELECT <UF> FROM "user_file" WHERE (("user_file"."size" > ?) AND ("user_file"."count" > ?))` |
| 26 | `db.from(UserFile.self).where { $0.size > 1024 }.where { $0.count > 0 }.where { $0.size < 4096 }` | `SELECT <UF> FROM "user_file" WHERE ((("user_file"."size" > ?) AND ("user_file"."count" > ?)) AND ("user_file"."size" < ?))` |

Rows 11, 12 and 20 to 22 are the two renderings of `fetchCount` (§6.2 rule 10). Row 20 counts one row, the row its aggregate query returns, whatever the table holds; the short form would count the table's rows. Row 22 keeps the short form through a join and drops the `ORDER BY`. Rows 23 and 24 use the named comparisons of §3.6 and render what the operators render. Rows 25 and 26 are two and three `where` calls: the predicates are folded from the left, and each fold adds a pair of parentheses (§6.2 rule 8). They are the texts of `.where { $0.size > 1024 && $0.count > 0 }` and of the same closure with `&& $0.size < 4096` appended.

Row 16 is shown for three ids; the number of `?` follows the array (§6.2 rule 12). The query of row 18 is `Query3<UserFile, File, Attributes?, (UserFile.ID, String, String?)>`: every clause after the two joins is part of one expression, and `$2.value` is `String?` because the table is left-joined.

## 6. Semantics and edge cases

### 6.1 Closure parameters

1. A clause closure takes one parameter per table of the query, in order: `From.Columns`, then each joined table's namespace. For `Query<UserFile, UserFile>` the closure type is `(UserFile.Columns) -> E`, so `$0` is the namespace. After one join (`Query2<UserFile, File, UserFile>`) it is `(UserFile.Columns, File.Columns) -> E`, so `$0` and `$1` are available. Join `on` closures take the same namespaces plus the joined table's as one more parameter (§3.4). These are ordinary multi-parameter closures, so two Swift rules apply:
   - A closure that uses anonymous parameters must mention the highest-numbered one. After one join `{ $0.size > 1 }` does not compile ("contextual closure type '(UserFile.Columns, File.Columns) -> …' expects 2 arguments, but 1 was used in closure body"). Name the parameters and discard the unused ones, `{ userFile, _ in userFile.size > 1 }`, or write the clause before the join (rule 4).
   - A closure cannot take the namespaces as one tuple: `{ t in t.0.fileID == t.1.id }` is the same error. `$2` on a two-table query is also that error ("expects 2 arguments, but 3 were used in closure body").
2. A clause method calls its closure once, immediately, and stores the returned expression. `From.Columns` is created with the table name as qualifier; each joined namespace with its qualifier (§3.4), which is known because joins are recorded in order. Nothing is deferred to render time, so closures may capture anything, including non-`Sendable` values, as long as the *expression* they return is `Sendable` — which every LoomCore expression is.
3. Rendering walks the stored expressions into a `SQLBuilder`. A query is rendered on every execution; the cost is string building, and the prepared statement is served from the cache when the text matches.
4. Because a `where` closure before a `join` sees only the namespaces that exist at that point, predicates over a joined table come after the join. Clause *order* is otherwise free (requirement 1): a clause over the tables already present may come before or after a later join, and renders the same.

### 6.2 Rendering

5. Clause order: `SELECT [DISTINCT] <selection> FROM <from> [<joins>] [WHERE <p>] [GROUP BY <g>] [HAVING <h>] [ORDER BY <o>] [LIMIT <n> [OFFSET ?]]`. `<n>` is `?`, or one of the two literals of rule 9: `-1` and `1`.
6. `<selection>` is `From.selectList` plus, for `selectAll`, each joined table's columns in `columnNames` order, quoted and qualified with that table's qualifier (for an unaliased join this is the record's `selectList`); for projections, the rendered expressions in order. A join records the joined record's `tableName` and `columnNames` when it is made, so rendering needs nothing from `J1` … `J4` beyond `JoinedRecord`.
7. `<from>` is `"table"`; a join is `JOIN "table" [AS "alias"] ON ( … )` or `LEFT JOIN …`. Identifiers are quoted with the same algorithm as `ColumnExpression` (`12` §3.6 `quotedSQLIdentifier`).
8. Several `where` calls. A query keeps its predicates in call order and folds them from the left into one expression, each step a LoomCore `BinaryOperation` with `AND`: one predicate renders as it is, two as `(p1 AND p2)`, three as `((p1 AND p2) AND p3)`, and so on. A `BinaryOperation` renders its own outer parentheses, so n predicates get n − 1 pairs around the pair each comparison already has (§5 rows 25 and 26); there is no form without the outer pair.
    - The result is the text that `&&` between the same predicates in one closure renders, because `&&` builds the same left-nested `BinaryOperation`: `.where { a }.where { b }` and `.where { a && b }` are one statement text and one entry of the statement cache, with the binders in call order.
    - A predicate that is itself a disjunction keeps its own parentheses inside the fold: `.where { a || b }.where { c }` renders `((a OR b) AND c)`.
    - The fold is over all `where` calls of the query, whether they come before or after a join (§6.1 rule 4), and `fetchCount` and the bulk writes render the same `WHERE` text.
    - `having` follows the same rule: several `having` calls fold from the left into the one expression after `HAVING`, `.having { $0.size.sum() > 10 }.having { $0.size.sum() < 100 }` giving `HAVING ((SUM("user_file"."size") > ?) AND (SUM("user_file"."size") < ?))`.
    - `group(by:)` appends, as both forms of `order` do: the terms of every call are rendered in call order, separated by commas, after one `GROUP BY`. `.group { [$0.userID] }.group { [$0.fileID] }` renders `GROUP BY "user_file"."user_id", "user_file"."file_id"`, the text of `.group { [$0.userID, $0.fileID] }`.
9. `LIMIT` and `OFFSET`. The counts given to `limit(_:)` and `offset(_:)` are bound: `LIMIT ?` and `LIMIT ? OFFSET ?`. `offset` without `limit` renders `LIMIT -1 OFFSET ?`. `fetchOne()` renders its limit as the literal `1`: `LIMIT 1`, and `LIMIT 1 OFFSET ?` on a query with an offset (rule 11). No other count is rendered as a literal.
    - A bound count keeps the SQL text of a query shape constant while the page changes. Paging through a list uses one entry of LoomCore's statement cache and adds one to `statementStatistics.prepares`, and the text that identifies a query for `@Fetch` (§12 Q1) does not change with the page.
    - A bound `LIMIT` does not keep SQLite from compiling the statement again. Measured with `sqlite3_stmt_status(…, SQLITE_STMTSTATUS_REPREPARE, …)` over five executions of one prepared statement, the same value bound before each: on Apple's SQLite 3.54.0 (macOS system library) a statement whose `LIMIT` is a bound parameter is compiled again inside `sqlite3_step` on every execution that follows a bind of that parameter, also when the value is the one bound before. `… LIMIT ?` and `… LIMIT ? OFFSET ?` count five re-prepares, and so does `SELECT COUNT(*) FROM (… LIMIT ?)`, the wrapped count of rule 10. On Apple's 3.43.2 (iOS 18.6 simulator runtime) such a statement is never compiled again.
    - A literal limit is not affected, with or without a bound offset: `LIMIT 1`, `LIMIT 1 OFFSET ?`, `LIMIT 5 OFFSET ?` and `LIMIT -1 OFFSET ?` count no re-prepare on either version. Neither do the comparisons `= ?`, `> ?` and `IN (?)`. `LIKE ?` and `GLOB ?` are compiled again on both versions. With `SQLITE_DBCONFIG_ENABLE_QPSG` on, nothing is.
    - So "one prepared statement for every page" holds for LoomCore's cache, which is what `statementStatistics` counts, and not for SQLite's compile work on 3.54.0. `fetchOne` is the limit whose value never changes: a literal costs it no cache entry and spares the first-row read the second compilation. Whether `limit(_:)` should follow is §12 Q11.
10. `fetchCount()` returns the number of rows `fetch()` would return (requirement 18). It has two renderings, and either returns exactly one row:
    - short, `SELECT COUNT(*) FROM <from> [<joins>] [WHERE <p>]`: for a query of whole records (no `select`; `selectAll()` counts as whole records) that has no `GROUP BY`, `HAVING`, `DISTINCT`, `LIMIT` or `OFFSET`. `ORDER BY` terms are left out; they do not change the number of rows;
    - wrapped, `SELECT COUNT(*) FROM (<query>)`, where `<query>` is the statement `fetch()` runs: for every other query. `distinct()` gives `SELECT COUNT(*) FROM (SELECT DISTINCT …)`.

    Every `select` takes the wrapped form because Loom cannot tell whether a selected expression is an aggregate, and for an aggregate the short form is wrong: `select { $0.size.sum() }` without `group` returns one row, also when no row matches, while `SELECT COUNT(*) FROM "user_file"` returns the number of rows in the table (§5 row 20). Over a table of three rows `fetch` returns 1 row where the short form says 3; with a `where` that matches nothing, 1 row where the short form says 0. `HAVING` takes the wrapped form because in the short form it would filter the count itself: `SELECT COUNT(*) FROM "user_file" HAVING (SUM("user_file"."size") > ?)` returns no row at all when the predicate is false. Wrapping a plain projection costs nothing: SQLite flattens the subquery, and `EXPLAIN QUERY PLAN` shows the plan of the short form for `SELECT COUNT(*) FROM (SELECT "user_file"."size" FROM "user_file" WHERE …)`, also with a join (3.54.0). Two selected columns of the same name, as in a self-join, are accepted inside the wrapper. In the wrapped form a query that SQLite rejects is rejected with the same message, so `fetchCount` fails where `fetch` fails; `having` without `group` on whole records is the usual case ("HAVING clause on a non-aggregate query"). The short form differs from `fetch` in one respect: it does not render the ordering terms, so a mistake in one of them (an aggregate in `order` on a query without `group`: "misuse of aggregate: SUM()") fails `fetch` and not `fetchCount`.
11. `fetchOne` replaces any limit of the query with the literal `1` and binds no value for it. It does not touch `offset`, which stays bound: `db.from(UserFile.self).order(\.id).limit(20).offset(2).fetchOne()` executes `SELECT <UF> FROM "user_file" ORDER BY "user_file"."id" ASC LIMIT 1 OFFSET ?` and returns the third row. The query value itself is unchanged; `statement()` on it still renders `LIMIT ? OFFSET ?`.
12. `in(array:)` renders one `?` per element, so arrays of different lengths are different statements. An empty array renders LoomCore's always-false form `(x IN (NULL) AND 0)`. Callers with large or highly variable lists should batch or use a subquery; `find(ids:)` buckets its lists for this reason (`02` §6.7).
13. The statement is built with LoomCore `SQLBuilder`: literals via `appendLiteral`, expressions via `Expression.append(to:)`, bound values via `appendBinder`; `makeStatement()` produces the `SQLStatement`.
14. A `Subquery` renders `(SELECT …)`. `in(_:)` renders `(needle IN (SELECT …))` through `InSubquery`, which appends the subquery's statement without the extra parentheses. LoomCore's own `in(subquery:)` given a `Subquery` would render `IN ((SELECT …))`. SQLite 3.54 reads the doubled form as the same row set, but that is not documented behaviour and Loom does not emit it.

### 6.3 Decoding

15. Record rows: `From.read(from:startingAt:)` consumes `From.columnNames.count` columns. `selectAll` tuples decode `From` then each join in order. An `Optional<Record>` element is `nil` exactly when every one of the record's columns is NULL in the row (requirement 19): the decoder probes them in order with `isNull(at:)`, stops at the first that is not NULL and calls `Wrapped.read`; when all are NULL it moves the index past them, so the next element starts at its own first column, and yields `nil`.
    - The test is on all columns, not on the key columns. A row that carries a value is therefore always decoded. A matched row of a keyed view whose key column is NULL while another column is not fails with LoomCore's `.nullValue`, as it does when the view is fetched directly (`02` §6.13 rule 4); testing the key alone would report it as "no match" and drop the value.
    - The rule is exact for every record that cannot have all its columns NULL in a row of its own. That covers every table with a primary key, whose key columns are never NULL (`09` §6.1 rule 2), and every table with a `NOT NULL` column: only the padding of the join makes all their columns NULL.
    - Its limit is a matched row in which every column of the record is NULL. A table without a primary key whose columns are all nullable can hold such a row, and so can a view. That row decodes as `nil`, the same as no match, because nothing in the record's columns tells the two apart (measured with a keyless table `"note"("user_id", "text")` that holds a row of two NULLs: the left join returns `NULL, NULL` both for the user that row matches and for a user no row matches). A record that must be told apart needs a primary key or one `NOT NULL` column; where the table cannot change, a raw statement can select `"note"."rowid" IS NOT NULL` beside the record's columns (§3.7).
16. Value rows: a single selected value, and each element of a tuple, decodes with `V.column(of:at:)` through the managed index; `Optional` values decode NULL as `nil`. The stored `decode` function (§3.1) does this; `select` builds it, since only `select` knows the value types. `fetch` is declared once on `QueryProtocol` and calls whatever decoder the query carries.
17. A `select` expression whose value type is optional (`sum()` returns `T?`, left-join columns) decodes as optional. A non-optional column of a left-joined table is unreachable without the lifting in `NullableColumns`, which is why the lifting exists.
18. Projections yield the *column's* value type, which is the type of the `Columns` member. For a property with a representation (`@Column(as: TextDate.self) var createdAt: Date?`) that is the representation: `select(\.createdAt)` gives `TextDate?`, and `.value` converts it (`01` §3.4). Whole-record fetches convert in the generated `read`.
19. Relationship loading: when the rows are whole `From` records (`Row == From`: no `select` or `selectAll` was applied, so `relationshipLoader` is set; joins do not change this) and `From.hasRelationships` and `loadsRelationships` are true, `fetch` runs the SELECT and `From.loadRelationships(into:on:)` as one unit. If the calling task is already inside a transaction (`db.isInTransaction`), they run in it as they are, with no savepoint: a read has nothing to roll back. Otherwise they run inside `db.transaction(kind: .deferred)` so both see one snapshot. When there is nothing to load, the SELECT runs alone (`05` §6.6).
20. Every execution of a query runs inside `db.cached { }`: the SELECT of `fetch`, `fetchOne` and `fetchCount`, the statements that load relationships, each refetch of `observe`, and the bulk `update` and `delete` of §6.4. The cache key is the SQL text; queries of the same shape with different values hit the same prepared statement. The raw `db.fetch(_:as:)` of §3.7 is not a query in this sense and opens no scope: its statement is cached only inside a `db.cached {}` the caller opened (`10` §6.6 rule 3).

### 6.4 Bulk writes

21. A joined or projected query has no bulk methods (§3.5), so those two cases never reach run time. Checks before any statement, in this order, each throwing `LoomORMError.unsupported` with the message given, in which `<verb>` is `update` or `delete`:
    - the query has `GROUP BY`, `HAVING`, `DISTINCT`, `ORDER BY`, `LIMIT` or `OFFSET`: `"bulk <verb> on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET"`. The text is the same whichever of the six clauses the query has. SQLite's `UPDATE` and `DELETE` have no `GROUP BY`, `HAVING` or `DISTINCT`. They take `ORDER BY`, `LIMIT` and `OFFSET` only in a library compiled with `SQLITE_ENABLE_UPDATE_DELETE_LIMIT`; without the option the clauses are not part of the grammar (SQLite's documentation; no such build was at hand to confirm the syntax error). Apple's 3.54.0 (macOS system library) is compiled with it: `sqlite_compileoption_used('ENABLE_UPDATE_DELETE_LIMIT')` is 1 and `DELETE FROM "attributes" ORDER BY "id" LIMIT 1` deletes one row. On Apple's 3.43.2 (iOS 18.6 simulator runtime) the option is compiled in as well and the same statement deletes one row. The oldest supported system library (iOS 17.0, macOS 14.0) was not run. Loom does not make a statement depend on a compile-time option of the library it runs on, so it never renders these clauses in a bulk write. It refuses the query instead of leaving them out, because the statement without its `LIMIT` would write more rows than the query selects;
    - there is no predicate and `allRows` is `false`: `"bulk <verb> without a predicate; pass allRows: true"`;
    - for `update`, no assignment was made: `"bulk update without an assignment"`;
    - for `update`, an assignment targets a column in `From.schema.primaryKey`: `"bulk update assigns the primary-key column <column>"`, in which `<column>` is the SQL column name, unquoted (`id`, `user_id`). With several such assignments the message names the first in assignment order.

    The messages hold names and no value (`11-errors.md` requirement 7).
22. Primary keys cannot be assigned in bulk because live objects, observation row filters and relationship caches address rows by key (`07`, `08`). Change a key by deleting and inserting. `@Column(update: false)` is not checked here: it removes a column from the row-level writes Loom generates (`updateSQL`, `Patch`, the conflict branch of `upsertSQL`), whereas a bulk update names its columns explicitly, as raw SQL would (§12 Q7). Row 17 of §5 assigns such a column.
23. A column assigned twice in one `update` closure keeps the last assignment.
24. Bulk statements never use `RETURNING`; the count comes from `execReturningChangeCount` (`12` §3.5). They run as a single autocommit statement unless the caller is inside a transaction.
25. Version column. For a type with `@Column(version: true)` — found as `(From.self as? any IdentifiedTableRecord.Type)?.versionColumn` (`04` §3.1); a table without a key has none — a bulk `update` appends `"<version>" = ("<table>"."<version>" + 1)` (normalised form; the `1` is a literal, not a bound value) after the caller's assignments, unless the caller assigned that column. Holders of older snapshots then get `.staleEntity` from their next full-row `update`, exactly as after a single-row write (`04` §6.5). Row 17 of §5 shows the rendering.
26. Bulk updates never touch relationship properties.
27. Constraint failures map through `LoomORMError.constraintError(from:table:)` (`11`).

### 6.5 Type checking budget

28. **The ceiling for operators.** The budget is 200 ms for one expression. A clause closure stays within it with at most five comparisons written with operators (`==`, `!=`, `<`, `>`, `<=`, `>=`). Every further operator comparison in the same closure multiplies the time by about four, whichever way the comparisons are joined (`&&`, `||`, `.and`, `.or`). Measured with Swift 6.4.2 and `-Xfrontend -debug-time-expression-type-checking`, one closure per row; the low figure is for columns compared with typed values, the high one for integer literals, left-joined columns and aggregates. The figures hold with every overload of `12` §3.12 present (rule 29):

    | Operator comparisons in one closure | Time to type-check the expression |
    |---|---|
    | 4 | 8 to 28 ms |
    | 5 | 24 to 120 ms |
    | 6 | 80 to 530 ms |
    | 7 | 0.4 to 2.4 s |
    | 8 | 1.8 to 6.9 s |
    | 9 | 6.5 s at the low end; otherwise the error "the compiler is unable to type-check this expression in reasonable time; try breaking up the expression into distinct sub-expressions" |

    A predicate with more terms is written in one of three ways, which render the same conditions:
    - a conjunction is split over several `where` calls, which are folded with `AND` and render the text of the single closure (rule 8). The costs of the closures add up instead of multiplying: twelve comparisons in six `where` calls take 13 ms, ten in two calls 50 to 60 ms;
    - a disjunction cannot be split that way. It is written with the named comparisons (rule 30);
    - or its parts are bound to constants inside the closure, five operator comparisons at most in each: `{ c in let small = c.size < 10 || c.count < 10 || c.size == 0 || c.count == 0; let mine = c.userID == user.id || c.fileID == file.id || c.size > 4096 || c.count > 100; return small || mine }` takes about 21 ms for its eight comparisons, because the statements of a closure with several statements are checked one by one.
29. Loom adds no operator overloads. Every operator comes from LoomCore, and the cost of rule 28 comes from the number of declarations the type checker has to choose from for each one: `<`, `>`, `<=` and `>=` have four generic overloads each, one per combination of optional and non-optional operands; `==` and `!=` have three, plus three pairs from `12` §3.12 that take the `nil` literal on one side: the `SQLNull` pair, which renders `IS NULL`, and two pairs on `Optional where Wrapped: Bindable`, one for an optional and one for an optional of an optional, which return `Bool` and keep `value == nil` on a plain Swift optional unambiguous; `&&` and `||` have one. A single comparison resolves in a few milliseconds. In a chain the candidates multiply, which is the factor of four. None of the three pairs changes the figures. The `SQLNull` overloads were measured with and without them. So were the `Optional` overloads. For the four of the first level, 92 fixtures were type-checked three times with them and three times without, namely four to nine operator comparisons over typed values, integer literals, optional values, left-joined columns and aggregates, joined with `||`, `&&` and `.or`, the three remedies of rule 28, the named and mixed predicates of rule 30, and six closures with a mistake (§6.9 rule 45). For every fixture that takes 20 ms or more the two medians differ by between −2 % and +5 %, and for the others by less than 0.7 ms; over all fixtures the mean ratio is 1.001, and the runs of one configuration spread by 4 % at the median. A fixture that does not type-check fails in both with the same diagnostic. With all eight, sixteen predicates of five to eight comparisons over typed values, integer literals, optional columns and mixed operators took between 0.8 % less and 4.0 % more time than with none, the largest differences with integer literals (`12` §12 open question 12). An overload that Loom declared for one of these operators would be one more candidate in every predicate of every module that imports Loom; Loom adds methods instead.
30. **Named comparisons.** `eq`, `neq`, `lt`, `gt`, `lte`, `gte`, `and` and `or` (§3.6) have one declaration each, so the type checker has nothing to choose and the time grows linearly with the length of the predicate: 6 named comparisons joined with `.or` take 1 ms, 8 take 1.2 ms, 24 take 4.5 ms and 48 take 17 ms; the figures are the same with optional operands and with `||` in place of `.or`.
    - It is the comparisons that must be named. `.and` and `.or` between operator comparisons do not help, because each comparison is still chosen among LoomCore's overloads: seven or eight comparisons joined with `.and` or `.or` take between 0.8 and 1.1 times as long as the same comparisons joined with `&&` or `||`, and nine comparisons with integer literals fail either way.
    - Named comparisons may be joined with either the methods or the operators.
    - In a mixed predicate only the operator comparisons count towards the ceiling of rule 28: ten named and two operator comparisons take 7 ms, eight named and four operator comparisons 25 ms.
    - The single declaration is the property to keep (requirement 17). With one more declaration per name the cost is exponential again: a copy of LoomCore's operator overloads under the eight names took 28 ms for 8 comparisons over non-optional columns and failed at 16; over optional columns it took 260 ms for 8 and failed at 12 (§10).

    `TypeCheckerBudgetTests` (§11) compiles its fixtures with `-Xfrontend -warn-long-expression-type-checking=200` and fails on any warning.
31. Mixed numeric types do not compare (`Int` column vs `Int64` literal); cast the Swift value, not the column.
32. Arithmetic operators need a `Numeric` value type, which `Optional` is not. On a nullable or left-joined numeric column write `$0.count.ifNull(0) + 1`.

### 6.6 Typed identifiers

33. `$0.userID == user.id` compiles because both sides are `Expression<User.ID>`. `$0.userID == file.id` is a compile error. The named comparisons follow the same rule: `$0.userID.eq(user.id)` compiles and `$0.userID.eq(file.id)` does not (§3.6).
34. `in(_:)` with a `Subquery` requires the subquery's `Row` to equal the column's value type (or its wrapped type for an optional column), so a `User.ID` column accepts only subqueries selecting `User.ID`. A mismatch is a compile error.
35. `in(array:)` and `in(values:)` resolve to LoomCore's typed overloads when the element type matches (`$0.fileID.in(array: fileIDs)`). LoomCore 1.x keeps its older unconstrained overloads, deprecated, so `$0.fileID.in(array: userIDs)` still compiles, with the warning "the element type does not match the expression's value type". It becomes an error when LoomCore 2.0 removes them (`12` §6.9 rule 44). Loom's own sources build with warnings as errors.

### 6.7 Unbound queries

36. `T.all()` has `database == nil`. `fetch()` without `on:` throws `LoomORMError.unboundQuery`; `fetch(on: db)` binds for that call. `ViewDefinition.query(T.all().select(…))` renders through the unbound path; `statement()` never needs a database.
37. A bound query executed with `on:` uses the argument, not the bound database.

### 6.8 Concurrency

38. Every query type is `Sendable`: its one stored property is a `QueryStorage`, which holds expression values, orderings, numbers, and the two `@Sendable` functions of §3.1 (row decoder and relationship loader), which Loom creates and which capture no caller state. A closure passed to a clause method is never stored. `Row` is `Sendable` because rows cross from `DatabaseActor` to the caller. Execution hops to `DatabaseActor` inside `fetch`; callers may be on any actor.
39. Cancellation: LoomCore interrupts the running statement and throws `CancellationError`; a cancelled relationship-loading fetch rolls back its deferred transaction.
40. The closure form of bulk `update` declares `isolation: isolated (any Actor)? = #isolation`, which makes the method run on the caller's actor (or on no actor, for a nonisolated caller). It creates an empty `Updates<From>`, calls `build` there, and then awaits the statement on `DatabaseActor` with the finished `Updates`, which is `Sendable`. `build` is a plain non-escaping, non-`Sendable` closure. Without the isolated parameter the method would be nonisolated and `async`, and a call from `@MainActor` or `@DatabaseActor` code would be rejected ("sending value of non-Sendable type '(inout Updates<UserFile>) -> Void' risks causing data races"). It is the pattern of the closure-form `db.update` (`04` §6.13). The other clause methods are synchronous and run on the caller's actor without it.

### 6.9 Joins

41. **Limit.** A query joins at most four tables, five tables in all. A fifth `join` or `leftJoin` does not compile; the error is the message of `Query5`'s unavailable declarations, "a query joins at most 4 tables; use a view or raw SQL for more", whether the five joins are one expression or not. Queries over more tables go through a `@View` (`09`) or raw SQL (§3.7).
42. **Distinct qualifiers.** The qualifiers of a query (§3.4) are distinct, compared without regard to ASCII case, which is how SQLite compares table names and aliases. SQLite does not enforce this itself. It looks a qualified column up in every table of the `FROM` clause that carries the qualifier and reports "ambiguous column name" only when more than one of them has the column; a statement that names no such column is accepted. Measured on 3.54.0:
    - the same table twice, as `FROM "attributes" JOIN "attributes"` or with the aliases `"a"` and `"A"`: every column is in both, so the first qualified column fails ("ambiguous column name: attributes.key"), while `SELECT COUNT(*)` over the same `FROM` clause runs;
    - two different tables under one qualifier, as in `FROM "user_file" JOIN "file" AS "user_file"`, an alias equal to another table's name: `"user_file"."size"` and `"user_file"."path"` are accepted, each being a column of one of the two tables only, and `"user_file"."id"` fails. The accepted statement stops working when a migration gives the other table a column of that name: after `ALTER TABLE "file" ADD COLUMN "size" INTEGER` it fails with "ambiguous column name: user_file.size".

    A duplicate qualifier therefore yields a statement that fails, or one that works until two tables share a column name. Loom allows neither: it checks in `join` and `leftJoin` and fails with a `precondition` (checked in debug and release builds) instead of throwing:
    - clause methods do not throw, and neither do `statement()`, `subquery` and `observe`; a thrown error would have to be stored in the query and surface only where it is executed, far from the line that caused it;
    - the outcome depends on the query's source text only, never on data: the same call fails every time, including in a test that only builds the query;
    - rendering it anyway would produce SQL that SQLite rejects at prepare time with a message that does not name the Swift call, or SQL that SQLite accepts today and rejects after a schema change.

    An alias computed at run time is subject to the same check; callers that build aliases dynamically make them unique.
43. **Left joins.** In clauses after `leftJoin`, the joined namespace is `NullableColumns`, so every column is `ColumnExpression<V?>`; an already-optional column keeps its type. `$1.size + 1` on such a column does not compile (rule 32); `$1.size.ifNull(0) + 1` does. Inside the `on` closure of the `leftJoin` call itself the new table's columns have their declared types, because the predicate is evaluated before the join pads the row with NULL; tables left-joined earlier appear lifted there too.
44. **Mechanical copies.** `Query2` to `Query5` and their members repeat one template (§3.4). They live in one source file generated from that template by a script in the package; the generated file is checked in, so building Loom runs no generator. `GeneratedSourceTests` regenerates it and fails when the result differs from the file in the repository. `Query` itself is written by hand and is the template's reference.
45. **Errors stay local.** Because the shape of a query is its type, a member such as `where` or `join` has exactly one declaration for any receiver, and the compiler checks a closure against that one parameter list. A mistake inside a closure of a long chain is therefore reported at the closure with its own message: a misspelled column ("value of type 'User.Columns' has no member 'nam'"), a wrong value type ("binary operator '==' cannot be applied to operands of type 'ColumnExpression<String>' and 'Int'"), a parameter count that does not match the tables (rule 1). The named comparisons keep it, for the same reason, one declaration per name: inside a predicate of eight named comparisons after two joins a misspelled column is reported as "value of type 'File.Columns' has no member 'pth'" and a wrong value type as "instance method 'eq' requires the types 'String' and 'Int' be equivalent", both with no measurable delay. Among operator comparisons the compiler finds the mistake by trying the overloads, so the message stays specific and takes longer the more comparisons the closure holds: among five, a misspelled column is reported after 0.4 s, a wrong value type after 0.8 s and an id of another entity after 3.5 s. `CompileFailTests` pins this (§11), because the alternative designs of §10 lose it.

### 6.10 Implementation notes

46. **The tuple `select`.** The expression form of `select` with two or more selections (§3.3) receives a closure that returns the tuple `(E0, E1, repeat each E)` and must turn it into a list of expressions and a decoder for `(E0.ExpressionValue, E1.ExpressionValue, repeat (each E).ExpressionValue)`. This rule changes no declaration of §3.3; it records what Swift 6.4.2 does with the two direct ways of writing the body, so that the implementation starts from the one that works:
    - passing the tuple the closure returned to a function whose parameter is `(repeat each T)` type-checks, and the compiler then crashes while it generates code: "error: compile command failed due to signal 5", in `SILGenFunction::emitSemanticStore` under `ArgEmitter::emitPackArg`. `swiftc -typecheck` passes; only a build shows it;
    - taking the tuple apart, `let (first, second, rest) = build(columns)`, does not compile: "pack expansion requires that 'each E' and '_' have the same shape".

    What works is to pass the closure itself, before it is called, to a helper that is generic over a single pack, so that the two fixed selections and the rest arrive as one pack:

    ```swift
    func open<each T: Expression>(
      _ build: (From.Columns) -> (repeat each T)
    ) -> (expressions: [any Expression], decode: @DatabaseActor @Sendable (borrowing StatementHandle, inout ManagedIndex) throws -> (repeat (each T).ExpressionValue))
    where repeat (each T).ExpressionValue: Bindable {
      let selected = build(columns)
      var expressions: [any Expression] = []
      for expression in repeat each selected { expressions.append(expression) }
      return (expressions, { stmt, index in (repeat try (each T).ExpressionValue.column(of: stmt, at: &index)) })
    }
    return open(build)   // inside select<E0, E1, each E>(_ build: (From.Columns) -> (E0, E1, repeat each E))
    ```

    Called with the closure of `select`, the helper's decoder has the type the query stores, `(…) throws -> (E0.ExpressionValue, E1.ExpressionValue, repeat (each E).ExpressionValue)`. Built against LoomCore with and without optimisation and run on an in-memory database: selections of two, four and five expressions render in order, and the decoders return rows of type `(Int, String)` and `(Int, String, Bool?, Int?)` with the stored values. `ProjectionTests` (§11) run in an ordinary build, which is where a regression of this kind shows.

## 7. Safety defaults

- Values are always bound; identifiers always quoted and qualified.
- A `nil` literal in a comparison means `IS NULL` / `IS NOT NULL`; it can no longer compile to a constant-false predicate. The named comparisons do not accept the literal at all.
- Bulk `update`/`delete` require a predicate or an explicit `allRows: true`, do not exist on joined or projected queries, and cannot assign primary keys. A query with `ORDER BY`, `LIMIT` or `OFFSET` is refused, never run without them, and no bulk statement depends on how the SQLite library was compiled.
- Bulk updates keep optimistic locking honest by bumping the version column.
- `.raw` interpolation is used only for generated identifiers (`selectList`, `tableName`); user strings go through binding.
- Two tables with the same qualifier fail fast, where the join is written, with a message that names the qualifier and the fix. That includes the cases SQLite would accept until a schema change makes a column name ambiguous (§6.9 rule 42).
- `fetchCount()` is the number of rows `fetch()` returns for every query shape. The short statement is used only where it cannot differ.
- A left-joined record is `nil` only when all its columns are NULL. A row with a value in any of them is decoded or fails; it is never dropped. The one case this cannot tell from "no match", a matched row made of NULLs alone, is stated in §6.3 rule 15.
- An optional record type is accepted only where a left join produced it; it is not a `Record`.
- A single-value projection keeps its `Equatable` row type, so observing it deduplicates without the caller asking.

## 8. Errors

| Condition | Error |
|---|---|
| `fetch()` on an unbound query | `LoomORMError.unboundQuery` |
| bulk write without predicate and without `allRows` | `LoomORMError.unsupported("bulk <verb> without a predicate; pass allRows: true")` (§6.4 rule 21) |
| bulk write on a grouped, distinct, ordered or limited query | `LoomORMError.unsupported("bulk <verb> on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET")` (§6.4 rule 21) |
| bulk write on a joined or projected query | compile error (§3.5) |
| bulk update assigning a primary-key column, or assigning nothing | `LoomORMError.unsupported("bulk update assigns the primary-key column <column>")`, `LoomORMError.unsupported("bulk update without an assignment")` (§6.4 rule 21) |
| a join whose qualifier is already used in the query | precondition failure (programming error, §6.9 rule 42) |
| a fifth join | compile error (§6.9 rule 41) |
| `selectAll()` on an unjoined query; `from` or `EntityID` over an optional record; `where`, `select` or `join` on a `some QueryProtocol` value | compile error (§3.3, §3.4, §3.1) |
| a named comparison with a `nil` literal, between two value types, or between ids of two entities; `and` / `or` with an operand that is not a `Bool` expression | compile error (§3.6) |
| a closure with too many operator comparisons: nine in most of the cases measured | compile error "the compiler is unable to type-check this expression in reasonable time; try breaking up the expression into distinct sub-expressions" (§6.5 rule 28); the named comparisons of §3.6 are the remedy |
| `fetchCount()` or `fetch()` of a query SQLite rejects, such as `having` without `group` on whole records | LoomCore `LoomError.sqlite` ("HAVING clause on a non-aggregate query"), from both (§6.2 rule 10) |
| a matched left-join row of a keyed view whose key column is NULL | LoomCore `LoomError.core(.nullValue)`, as for a direct fetch (§6.3 rule 15) |
| decoding mismatch (schema drift) | LoomCore `LoomError.core(.typeMappingFailed / .nullValue)` |
| SQLite errors | LoomCore `LoomError.sqlite` unchanged; constraint errors from bulk updates map through `LoomORMError.constraintError(from:table:)` (`11-errors.md`) |

## 9. Interaction with other specs

- `00-overview.md`: the SQL normalisation convention used in §5.
- `01-models-and-macros.md`: `Columns`, `selectList`, `read`, `tableName`, `columnNames`, representations. `Record` refines `JoinedRecord` (§3.4), which supplies its `Columns` requirement.
- `02-identifiers.md`: typed-ID comparison rules, which the named comparisons follow; `find(ids:)` renders its own `IN` lists outside `Query`; a NULL key in a view row fails decoding (`02` §6.13 rule 4), also when the view is left-joined (§6.3 rule 15).
- `04-writes.md`: row-level writes use static SQL, not `Query`; bulk writes live here; the version column; the caller-isolated closure pattern of `db.update` (§6.8 rule 40).
- `05-relationships.md`: relationship loading after record fetches; `hasRelationships`.
- `06-repositories.md`: `Repository.all()` returns `Query<Entity, Entity>`; `Repository.count()` is `all().fetchCount()`, the short form of §6.2 rule 10; `Repository.observe(_:)` accepts `some QueryProtocol<Entity, Row>`, that is a query of any shape over the repository's entity.
- `07-observation.md`: `observe(on:)` wraps `fetch` in `read {}` and `recordingReadRegion`; its two overloads (plain and deduplicating) are specified there (§3.3), as extensions of `QueryProtocol`; `statement().sql` is the `@Fetch` key; `Fetch` and `FetchOne` take `some QueryProtocol<some Record, Row>`.
- `09-schema-and-migrations.md`: `ViewDefinition.query` takes an unbound query through the `SQLRenderable` protocol (`statement()`), which `QueryProtocol` refines; a view is also the way to query more than five tables. Key columns are never NULL in a table (`09` §6.1 rule 2), which is what makes the left-join rule exact for tables with a key.
- `10-database-and-configuration.md`: the `cached {}` policy (§6.6). Every execution of a query runs inside the scope; the raw `db.fetch(_:as:)` does only when the caller opens one (§6.6 rule 3, §6.3 rule 20 here).
- `12-loomcore-changes.md`: `execReturningChangeCount`, `quotedSQLIdentifier`, `StatementHandle.isNull(at:)`, `SQLNull` operators and the `== nil` overloads on `Optional` (§3.12; §6.5 rule 29 here), typed `in`, `like` on optional text, `isInTransaction`, `statementStatistics` and `recordingExecutedSQL` (§3.15), and `Bindable.NonNull` (`12` §3.21), the associated type the named comparisons are constrained on.

## 10. Prior art and rationale

- **StructuredQueries**: `$0` column closures, key-path `order`/`group`, `selectAll`-style tuple rows, `Draft`-aware writes. It removed `==` in favour of `eq`/`is` for NULL semantics and type-checker cost. Loom keeps LoomCore's operators: they ship in the core, read like the Swift they replace, and stay within the budget for the short predicates most queries have. It declares the named methods of §3.6 for the long ones, because the measurements of §6.5 rule 28 put a number on that cost: a factor of about four per operator comparison. What StructuredQueries made mandatory is here the documented way past five comparisons. Its `$0.title = "x"` assignment syntax relies on type-erasing the column to an existential, which LoomCore's concrete `BinaryOperation` results do not fit; `set(_:to:)` is the plain alternative.
- **NULL literals.** The first draft of this spec made `col == nil` a compile error through an `@available(*, unavailable)` overload. That does not work: Swift ranks every available overload above an unavailable one, so the standard library's `Optional == nil` was chosen, the comparison compiled, evaluated to `false`, and was bound as a constant. Giving the comparison its SQL meaning (`IS NULL`) is both achievable and what GRDB and SQLite.swift do.
- **GRDB**: `filter { $0.score > 10 }` closures and `order(\.score)`; `Column` namespaces; `== nil` as `IS NULL`. GRDB also turns `== value` into `IS NULL` when the value is `nil` at run time; rejected here because it makes the SQL text depend on values. Rejected too: string-named `Column("score")` as the primary API.
- **Kysely**: the `ExpressionBuilder` passed to callbacks is the model for passing `Columns` namespaces into closures; `jsonArrayFrom` nested selects inform `Subquery`.
- **Drizzle**: two query layers (SQL-like and relational) confuse users; Loom has one query DSL and relationships hang off record fetches.
- **jOOQ**: typed `Field` objects and `Record` results; `MULTISET` was evaluated and rejected for relationships (`05`).
- **SQLite.swift**: `Expression<T>` naming clashes with Foundation and SwiftUI; Loom uses `ColumnExpression` from LoomCore and `Query`, and documents `Loom.Query` for files importing SwiftData.
- **RelationalSwift**: `SelectSource` with pack-based `select { ($0.a, $0.b) }`, bound `LIMIT -1 OFFSET ?`, `orderBy/groupBy/having`, bulk `update(columns:values:)`. Kept. Its untyped `==` over `any Expression` is replaced by LoomCore's typed operators; joins are new.
- **Why one query type per number of tables.** Five shapes were built against LoomCore and measured with Swift 6.4.2 (`-warn-long-expression-type-checking`), each with the API of §3 and the same test program: chains of zero to four joins written as one expression, and expressions containing one mistake each.

  | Shape | Valid one-expression chains | A mistake inside a closure |
  |---|---|---|
  | `Query<From, Row, each Join>`; `join` returns the receiver's pack plus one element | nothing can follow the first `join` in the same expression: "pack expansion requires that '' and '_' have the same shape" | not reached |
  | `Query<From, Row, Joins>` with `Joins` a tuple, each method introducing a pack `where Joins == (repeat each J)` | three joins followed by one `where`, or two joins followed by `where` and `select`, take 3 to 5 seconds and end in "unable to type-check this expression in reasonable time" | not reached |
  | `Query<From, Row, Joins>` with `Joins` a tuple or a nominal list, and every clause method overloaded once per number of joins | under 20 ms each | with two or more joins, a misspelled column or a wrong value type inside `a == x && b == y` is reported after 2 to 3 seconds as "unable to type-check this expression in reasonable time"; so is a fifth join in the tuple form |
  | `Query<Tables, Row>` with the namespaces as an associated tuple type, so that clauses are declared once and only `join` is overloaded per number of joins | under 30 ms each | mostly specific when the joined query is held in a variable; the same timeout when the joins are part of the expression |
  | one type per number of tables: `Query`, `Query2` … `Query5` | under 30 ms each | a specific message in all 31 cases tried, none slower than 200 ms |

  The overloads are what hurt: when an expression fails, the type checker retries each closure against every overload of the method it is passed to, and with operators inside the closure that search runs out of time before it finds the one error worth reporting. With one type per shape, member lookup on the receiver settles the parameter list before the closure is looked at, so there is nothing to retry. The price is five public types where one would be nicer, a protocol to name "any query", a fixed limit (§6.9 rule 41) and generated declarations (rule 44); jOOQ pays the same price with `Record1` … `Record22`. Packs remain where one call supplies all the elements: the values of `select` and the raw tuple `fetch`.
- **Why each named comparison has one declaration.** Six ways of declaring `eq` … `gte` were built and timed with Swift 6.4.2 on predicates of 4 to 48 comparisons joined with `.or`, over non-optional columns, optional columns and a mix, against literals and against typed values. Each figure is the slowest case of its design that compiles:

  | Declarations per name | 8 comparisons | 12 | 16 | 24 | What it cannot do |
  |---|---|---|---|---|---|
  | a copy of LoomCore's operator overloads (three for `eq` and `neq`, four for the others) | 260 ms | error | error | error | — |
  | two generic ones: operands of one type, and an optional receiver with a non-optional operand | 7 ms | 94 ms | 700 ms | error | — |
  | a form taking a value and a generic form taking an expression | 71 ms | 2.5 s | error | not run | — |
  | forms taking a value only, `eq(_ value: ExpressionValue)` | 1.1 ms | 1.9 ms | 2.6 ms | 5.6 ms | compare two columns, so no join predicate |
  | one, generic, both sides of the same type | 0.7 ms | 1.2 ms | 1.9 ms | 3.7 ms | compare an optional column with a non-optional value: "instance method 'eq' requires the types 'ColumnExpression<String?>.ExpressionValue' (aka 'Optional<String>') and 'String' be equivalent". Every left-joined column is optional |
  | one, generic over `NonNull` (§3.6) | 1.2 ms | 1.7 ms | 2.4 ms | 4.5 ms | take the `nil` literal, which is intended |

  "error" is "the compiler is unable to type-check this expression in reasonable time". The copy of the operator overloads is the first row; over non-optional columns alone it takes 28 ms for 8 comparisons and 770 ms for 12. Every design that leaves the type checker two generic candidates for a call is exponential, at a smaller base than the operators have. The linear designs are those with one candidate per call, and of those only the declaration over `NonNull` accepts what the operator accepts. It needs a function from a value type to its non-optional type, which Swift can express only as an associated type of a protocol the value types already conform to. That protocol is `Bindable`, hence the addition to LoomCore (`12` §3.21) rather than a protocol of Loom's own: with the latter, a column of an application's own `Bindable` type, a raw-value enum for example, would have no `eq` until the application declared one more conformance. With `NonNull` on `Bindable`, such a type gets the default and needs nothing (checked with a generic id type and with a raw-value enum).
- **Why a left-joined record is `nil` when all its columns are NULL.** The alternative is to look at the key columns only. It is exact for tables as well, costs fewer probes, and is wrong in the one case where the two differ: a view row whose key is NULL and whose other columns are not would be dropped without a trace, where `02` §6.13 rule 4 makes the same row an error in a direct fetch. A record without a key has no key columns to look at in any case. A marker selected next to the record would remove the remaining limit (§6.3 rule 15) for rowid tables (`"t"."rowid" IS NOT NULL`), not for views, which have no rowid, and `Optional<Record>.read` must also work on a raw statement that selects the record's columns and nothing else (§3.4). The rule therefore uses what every such row carries, the record's own columns (§12 Q8).

## 11. Test plan

"The recording" below is the list `recordingExecutedSQL` returns (`12` §3.15). It holds every statement stepped, LoomCore's own transaction statements included, and those have exactly these texts: `BEGIN DEFERRED TRANSACTION`, `BEGIN IMMEDIATE TRANSACTION`, `BEGIN EXCLUSIVE TRANSACTION`, `COMMIT TRANSACTION`, `ROLLBACK TRANSACTION`, `SAVEPOINT <name>`, `RELEASE SAVEPOINT <name>` and `ROLLBACK TO SAVEPOINT <name>`. A savepoint statement is matched by its prefix, because the name is LoomCore's. `statementStatistics.prepares` counts the statements Loom passes in, cached or not; LoomCore's transaction statements are never cached and are not counted.

- `QueryRenderingTests`: every row of §5 that is a query (1 to 7, 10, 14 to 16, 18, 23 to 26) as a `normalizedSQL(statement().sql)` match. The rows that only execute, the bulk writes (8, 9, 17, 19) and `fetchCount` (11, 12, 20 to 22), have no `statement()` of their own: each is executed against the seeded database inside `recordingExecutedSQL`, and the recording must be that one statement, compared after `normalizedSQL`. Row 13 is a `CompileFailTests` fixture. Clause order independence (`select.where` vs `where.select` render identically); several `where` calls (§6.2 rule 8): two and three calls render rows 25 and 26, the same text as `&&` between the predicates in one closure, and bind their values in call order (checked through the rows a fetch returns); a `where` whose predicate is an `||` followed by a second `where` renders `((a OR b) AND c)`; a `where` before a join and one after it fold into one `WHERE`; two `having` calls render the `HAVING ((…) AND (…))` text of rule 8, and two `group(by:)` calls one `GROUP BY` with the terms of both in call order; `offset` without `limit`; `fetchOne` (§6.2 rules 9 and 11, through the recording): on a query without a limit the recorded text ends in `LIMIT 1`, with no `?` after `LIMIT`; `limit(5).fetchOne()` records the same text; `offset(3).fetchOne()` records a text that ends in `LIMIT 1 OFFSET ?`; and `statement()` of each query still renders the query's own limit, `LIMIT ?` where it has one; alias rendering; the two renderings of `fetchCount` (§6.2 rule 10): short for whole records with and without `where`, after a join, after `selectAll()` and with `order` (no `ORDER BY` in the count), wrapped for `select(\.a)`, `select { aggregate }`, `group`, `having`, `distinct`, `limit` and `offset`, with the binders of the inner statement in order; `Subquery` rendering and binder order; `in(_:)` renders one pair of parentheses.
- `QueryExecutionTests` (in-memory, migrated schema, seeded rows): `fetch`, `fetchOne` (the first row; `nil` on an empty result; with `offset(2)` the third row; one row from a query with `limit(20)`), `fetchCount`, paging with bound limit/offset, `distinct`, `group`/`having` tuples, relationship loading on record fetches and not on projections, `excludingRelationships`. Transaction rule of §6.3 rule 19: outside a transaction the recording of a relationship-loading fetch is `BEGIN DEFERRED TRANSACTION`, the SELECT, the loading statements and `COMMIT TRANSACTION`; inside `write {}` the recording of the fetch call alone holds no statement with the prefix `SAVEPOINT ` and none that starts with `BEGIN`; a fetch with nothing to load records its SELECT and nothing else. Requirement 18: `fetchCount()` equals `fetch().count` for every query of the rendering test over three seeded rows, among them an aggregate projection without `group` (1, where the short form would say 3), the same with a `where` that matches nothing (1, not 0), an aggregate projection with a `having` that is false (0) and with one that is true (1), `group` with `having`, `limit(2)` (2), and a self-join `selectAll()` with `distinct()`; `having` without `group` on whole records throws from `fetch` and from `fetchCount`.
- `JoinTests`: inner join tuples, left join producing `nil` records and lifted optional columns, `like` and `== nil` on a lifted column, self-join with alias, two joins with `$0`/`$1`/`$2`, a clause before a join renders like the same clause after it, a join after `select` keeps the selection, `selectAll` with an aliased table qualifies its columns with the alias. Qualifier precondition (exit tests): the same table joined twice without an alias, two aliases differing only in ASCII case, an alias equal to the `From` table's name, which SQLite would accept for columns the two tables do not share, and an alias equal to an earlier joined table's name; two aliases differing only in non-ASCII case are accepted. Left-join decoding (§6.3 rule 15): an unmatched row gives `nil` and a matched one the record, for tables with a rowid key, a `UUID` key and a composite key; a matched row whose nullable columns are all NULL decodes, because its key is not NULL; `selectAll()` over `(From, J1?, J2)` with `J1` unmatched decodes `J2` from its own columns; a table without a key whose columns are all nullable decodes a matched row that has a value and gives `nil` for a matched row of NULLs (the stated limit, pinned so that a change of rule shows); a keyed view left-joined so that a matched row has a NULL key and a value in another column throws `LoomError.core(.nullValue)` instead of returning `nil`; `db.fetch(statement, as: UserFile?.self)` over a raw left join follows the same rule.
- `JoinChainTests`: for 0, 1, 2, 3 and 4 joins, one expression that joins, then applies `where`, `order { }`, `group(by:)`, `having`, `limit`, and each of `select(\.a)`, `select(\.a, \.b)`, `select { e }`, `select { (e0, e1, …) }`, `selectAll()`, then `fetch`, `fetchOne`, `fetchCount`, `observe` and (for single values) `subquery`. Each result is assigned to a constant with a written type, so a wrong inferred query type or row fails the build: `Query2<UserFile, File, UserFile>`, `Query3<UserFile, File, Attributes?, (UserFile.ID, String, String?)>`, `[(UserFile, File, Attributes?)]`, `(User, UserFile?)?`. The file is part of `TypeCheckerBudgetTests`.
- `QueryProtocolTests`: a function returning `some QueryProtocol<UserFile, String>` from a joined, projected chain; on its result `limit(5).fetch()` returns `[String]`, `order(\.size, .desc).observe()` is the deduplicating observation, `.subquery` and `statement()` exist; the same value stored as `any QueryProtocol<UserFile, String>` renders the same SQL.
- `ProjectionTests`: single key path and single expression yield the element, not a tuple; mixed `Bindable` tuple decoding; aggregate optional results; a representation column projects as its representation type; expression tuples of two, three and six selections, optional values among them, build and decode in a debug and in a release build (§6.10 rule 46). Row-type regression: `q.select(\.size).where { … }.observe()` and `q.join(…).select { $1.path }.observe()` return the deduplicating observation (an equal refetch delivers nothing), `select(\.size, \.count).observe()` the plain one; `q.select(\.id).where { … }.subquery` compiles in one expression.
- `NullSemanticsTests`: `== nil`, `!= nil`, `nil ==`, `.isNull()`; `.is(nil)`, `.is(value)`, `.is(optionalValue)` with `nil` and non-`nil`; `== optionalValue` with `nil` matches nothing; all of them inside `&&` and under `!`.
- `NamedComparisonTests`: each of `eq`, `neq`, `lt`, `gt`, `lte`, `gte`, `and`, `or` renders the same `normalizedSQL` and binds the same values as its operator, for the operand pairs non-optional with non-optional, optional column with value, column with optional value, optional with optional, column with column, and aggregate with value; §5 rows 23 and 24; `a.or(b).and(c)` nests in call order; `eq(optionalValue)` with `nil` matches no row where `is(optionalValue)` matches the NULL rows; a typed-id column with `eq(user.id)`; a column of an application `Bindable` enum with `eq(Kind.archived)`, with no conformance beyond `Bindable`; named comparisons joined with `&&` and `||`; `1.lt($0.size)` renders the value on the left.
- `StatementCacheTests`: executing the same query shape with different values prepares once (`statementStatistics`, `12` §3.15); paging `limit(20).offset(n)` through ten values of `n` adds one to `prepares`, which counts LoomCore's cache and not SQLite's own re-compilation (§6.2 rule 9); `fetchOne` of one query shape adds one to `prepares` however often it runs; a relationship-loading fetch outside a transaction adds its SELECT and its loading statements to `prepares` and nothing for the transaction statements around them. Raw statements (§3.7, §6.3 rule 20): `db.fetch(stmt, as:)` called three times adds three to `prepares` and nothing to `cacheHits`; the same three calls inside `db.cached {}` add one and two.
- `TypeCheckerBudgetTests`: `BudgetFixtures.swift` and the `JoinChainTests` file, compiled with `-Xfrontend -warn-long-expression-type-checking=200`; any warning fails. The fixture file holds:
  - 30 representative predicates that keep to §6.5 rule 28: up to five operator comparisons per closure, over non-optional, optional, left-joined and aggregate operands, in `where`, `having` and `on` closures;
  - a 6-term and an 8-term `||` predicate, each written three ways: named comparisons joined with `.or`, named comparisons joined with `||`, and operator comparisons bound to `let` constants of at most five inside the closure;
  - a conjunction of twelve operator comparisons split over six `where` calls;
  - predicates of 24 and of 48 named comparisons, over non-optional and over optional columns. These pin requirement 17: with a second declaration under any of the eight names they no longer type-check within the budget.

  `CeilingFixtures.swift` holds the same 6-term and 8-term `||` predicates as single operator chains. It is not part of the failing set: it is compiled on its own with `-Xfrontend -debug-time-expression-type-checking` and the two times are written to the test log (80 to 530 ms and 1.8 to 6.9 s when rule 28 was measured). A time under 200 ms for the 8-term chain means the compiler or LoomCore's overloads have changed and rule 28 is due for a new measurement.
- `BulkWriteTests`: predicate-less refusal, `allRows: true`, refusal of a query with `order`, `limit`, `offset`, `group`, `having` or `distinct`, each before any statement runs (`recordingExecutedSQL` records nothing), primary-key assignment refusal, empty assignment refusal. Every refusal is `.unsupported` with the exact text of §6.4 rule 21, for `update` and for `delete`: `"bulk delete on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET"` for each of the six clauses, `"bulk update without a predicate; pass allRows: true"`, `"bulk update without an assignment"`, `"bulk update assigns the primary-key column id"`, and for `Membership` `"bulk update assigns the primary-key column user_id"`; a query with `limit` and no predicate reports the clause, the first check. A bulk write outside a transaction records its one statement and no transaction statement (§6.4 rule 24). `update` with value and expression, version column bumped and left alone when assigned, counts; a delete restricted through a subquery predicate (§5 row 19). Isolation of the closure form: `update { … }` called from a `@MainActor` function whose closure reads a property of the enclosing `@MainActor` class and a non-`Sendable` local, from a `@DatabaseActor` function, and from a nonisolated `async` function, all compile under Swift 6 mode and write the expected values.
- `QuerySendabilityTests`: a `Query` built from closures that capture a non-`Sendable` class instance is passed to a detached task and fetched there (compiles under Swift 6 mode; the closure's captured object is released when the clause method returns, checked with a weak reference).
- `GeneratedSourceTests`: the file declaring `Query2` to `Query5` regenerates byte-for-byte (§6.9 rule 44).
- `CompileFailTests` (fixtures under `Tests/CompileFail/`, one mistake per file, built by a CI script that expects failure): comparing `User.ID` with `File.ID`; `in(_:)` with a subquery of another ID type; `select()` with no selection; `select(\.file)`; `delete()` and `update` on a joined query and on a projected one; `selectAll()` on an unjoined query; `db.from(UserFile?.self)` and `EntityID<UserFile?, Int>`; `$1.size + 1` on a left-joined column; `.subquery` on a two-column selection; `where` on a `some QueryProtocol` value; assigning the `storage` of a `Query` to a `Query2`; the named comparisons of §3.6: `eq` between a `User.ID` column and a `File.ID` value and between two such columns, `eq(nil)`, `eq` between a `String` column and an `Int`, `and` with an `Int` column as operand, `lt` on a column whose value type is not `Comparable`. The fixtures other specs list (`01` §11, `02` §11, `04` §11, `05` §11, `06` §11) live in the same directory and run under the same script.
- `CompileFailTests`, message fixtures (§6.9 rule 45): each fixture names a fragment its diagnostic must contain, and the script also fails a fixture whose output contains "reasonable time". All are chains written as one expression: a fifth `join` ("at most 4 tables"); `{ $0.size > 1 }` and `{ t in t.0.size > 1 }` as a `where` after one join, and `$2` on a two-table query ("expects 2 arguments"); after two, three and four joins, a misspelled column in `where { a == x && b == y }`, in the `on` closure of the last join, and in the `on` closure of the first join ("has no member"); a `String` column compared with an `Int` after three joins ("cannot be applied to operands"); a closure over four tables that stops at `$2` ("expects 4 arguments"); inside a predicate of eight named comparisons after two joins, a misspelled column ("has no member"), a `String` column given an `Int` ("requires the types 'String' and 'Int' be equivalent") and an id of another entity ("requires the types"); `eq(nil)` ("could not be inferred").

## 12. Open questions

1. **Equality on `Query` for `@Fetch` identity** (`07` §12). Proposed default: `statement().sql` plus a caller-supplied `id`; storing bound values as `AnyHashable` is roadmap.
2. **`EXISTS` subqueries.** Proposed default: `Subquery<Bool>.exists` roadmap; `in(_:)` covers 1.0.
3. **Window functions and CTEs.** Roadmap; raw SQL covers them.
4. **Should `fetchOne` on a query with `order` but no `limit` warn?** Proposed default: no; it is the common idiom.
5. **Is four joins the right limit?** Each further table adds one generated type (`Query6`, eleven members) and costs nothing at run time. Since the types share no overloads it should not slow the type-checking of shorter chains either; that is not measured beyond `Query5`. Decided (project owner, 2026-12-24): four for 1.0, which covers every query in §5 with room to spare; raise it when a real schema needs it. A single variadic `Query` is not proposed; it would need a Swift that type-checks a member access on `join`'s result within the same expression and reports closure errors through overloads (§10).
6. **Assignment syntax for bulk updates** (`$0.count = $0.count + 1`). Proposed default: not in 1.0; it needs either type-erased column values or a family of operator overloads, both at odds with §6.5.
7. **Should a bulk `update` refuse columns declared `update: false`?** Proposed default: no (rule 22). A refusal needs per-column metadata that the runtime does not have today (`ColumnSchema` describes DDL only), and the statement names the column explicitly. Alternative: the macro emits the list and `update` throws `.unsupported`.
8. **A left-joined row made of NULLs alone** (§6.3 rule 15). Chosen: an optional record is `nil` when all its columns are NULL, which cannot tell a matched all-NULL row of a keyless, all-nullable table or of a view from no match. Alternatives: test the key columns only, which silently drops a view row with a NULL key; select a marker (`"t"."rowid" IS NOT NULL`) with every left-joined record in `selectAll()`, which is exact for rowid tables, does nothing for views, and leaves raw statements on the all-NULL rule. Proposed default: keep the rule and the documented limit.
9. **One declaration per comparison operator in LoomCore.** The constraint of §3.6 fits LoomCore's own operators. With `==`, `!=`, `<`, `>`, `<=`, `>=` each declared once over `NonNull`, a copy of LoomCore still passes its 625 tests unchanged, the message of §6.9 rule 45 for a wrong value type stays the same, and operator chains type-check in linear time: 8 `||`-joined comparisons in 8 ms and 24 in 17 ms, where today 8 take seconds and 9 mostly fail. The price is in LoomCore's public surface: 22 declarations become 6, both operands need a `Bindable` value type, and a comparison of two expressions of unrelated types reads "operator function '<' requires the types 'Int' and 'String' be equivalent" instead of "binary operator '<' cannot be applied to operands of type 'ColumnExpression<Int>' and 'ColumnExpression<String>'". Proposed default: not part of LoomCore 1.1.0 (`12`); it changes declarations that existing users compile against and deserves a decision of its own. If it is adopted, the ceiling of §6.5 rule 28 goes away and the named methods remain as a second spelling.
10. **A message of its own for `eq(nil)`.** A second, non-generic declaration `eq(_: SQLNull)`, marked unavailable with a text that points to `isNull()`, would replace "generic parameter 'R' could not be inferred". Measured for `eq` and `neq`: the time stays linear (48 named comparisons 19 ms against 17 ms) and `eq(nil)` reports the text of the declaration, but an id of another entity is then reported as "cannot convert value of type 'File.ID' (aka 'EntityID<File, UUID>') to expected argument type 'SQLNull'", which no longer names the type that was expected. Proposed default: no such declaration, since the typed-id message matters more (§6.6 rule 33); §3.6 documents what `eq(nil)` reports.
11. **A bound `LIMIT` is compiled again on every execution by SQLite 3.54.0** (§6.2 rule 9). Chosen: `fetchOne` renders the literal `LIMIT 1`, and `limit(_:)` stays bound, which keeps the SQL text of a query shape constant; the statement cache and the `@Fetch` identity (Q1) rely on that. Alternatives: render every `LIMIT` as a literal, which spares the re-compilation and costs one cache entry per page size; or turn `SQLITE_DBCONFIG_ENABLE_QPSG` on at `open`, after which neither `LIMIT ?` nor `LIKE ?` is compiled again, but SQLite then plans without the bound values, which gives up the `LIKE` prefix optimisation. Decided (project owner, 2026-12-24): the chosen form. Measure in LoomBench (`13-roadmap.md` Phase 7) before changing it.

Resolved since the first draft: a joined query is a type of its own per number of tables, not a parameter pack (§10); bulk writes on a joined query are compile errors; `BETWEEN` is a dedicated expression; `== nil` renders `IS NULL`; the named comparisons are declared, once each (§3.6); `fetchCount` wraps every projection (§6.2 rule 10).
