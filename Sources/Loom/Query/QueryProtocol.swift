import LoomCore

/// What the five query types share: the members that do not depend on the joined tables
/// (`order(_:_:nulls:)`, `limit`, `offset`, `distinct`, `fetch`, `fetchOne`, `fetchCount`,
/// `observe`), and a name for "a query of any shape" (`some QueryProtocol<UserFile, String>`).
///
/// `Query` and `Query2` to `Query5` are the only conformers; application types do not adopt it.
public protocol QueryProtocol<From, Row>: SQLRenderable {
  /// The record the query starts from.
  associatedtype From: Record
  /// The element type `fetch()` returns.
  associatedtype Row: Sendable

  /// The clauses of the query. Loom reads and writes it.
  var storage: QueryStorage<Self> { get set }
}

/// Decodes one row of a query.
typealias RowDecoder<Row> =
  @DatabaseActor @Sendable (
    _ stmt: borrowing StatementHandle,
    _ index: inout ManagedIndex
  ) throws -> Row

/// Loads the relationships of fetched rows.
typealias RelationshipLoading<Row> = @DatabaseActor @Sendable (inout [Row], Database) async throws -> Void

/// The clauses of a query of type `Q`. Opaque: it has no public member and no public
/// initializer, and it is tied to `Q`, so code outside Loom can do nothing with it except copy
/// it between two queries of the same type.
public struct QueryStorage<Q: QueryProtocol>: Sendable {
  /// Everything that does not depend on the row type.
  var core: QueryCore
  /// Decodes one row.
  var decode: RowDecoder<Q.Row>
  /// `From.loadRelationships(into:on:)` while the rows are whole `From` records; `nil` once a
  /// `select` or `selectAll` has changed the row type.
  var relationshipLoader: RelationshipLoading<Q.Row>?
}

extension QueryStorage where Q.Row == Q.From {
  /// The storage of `db.from(T.self)` and `T.all()`.
  init(database: Database?) {
    core = QueryCore(database: database, tableName: Q.From.tableName, selectList: Q.From.selectList)
    decode = { stmt, index in try Q.From.read(from: stmt, startingAt: &index) }
    relationshipLoader = { rows, database in try await Q.From.loadRelationships(into: &rows, on: database) }
  }
}

extension QueryStorage {
  /// The same clauses for another query type with the same rows: what a join returns.
  func retyped<Other: QueryProtocol>(core: QueryCore) -> QueryStorage<Other> where Other.Row == Q.Row {
    QueryStorage<Other>(core: core, decode: decode, relationshipLoader: relationshipLoader)
  }

  /// The same clauses with another selection: what `select` and `selectAll` return.
  func projected<Other: QueryProtocol>(_ projection: Projection<Other.Row>) -> QueryStorage<Other> {
    var core = core
    core.selection = projection.selection
    return QueryStorage<Other>(core: core, decode: projection.decode, relationshipLoader: nil)
  }
}

extension QueryProtocol {
  /// The database the query executes on; `nil` for unbound queries made with `T.all()`.
  public var database: Database? {
    get { storage.core.database }
    set { storage.core.database = newValue }
  }
}

// What the clause methods of the five query types share.
extension QueryProtocol {
  func changing(_ change: (inout QueryCore) -> Void) -> Self {
    var copy = self
    change(&copy.storage.core)
    return copy
  }

  func filtered(by predicate: any LoomCore.Expression<Bool>) -> Self {
    changing { $0.predicates.append(predicate) }
  }

  func filteredGroups(by predicate: any LoomCore.Expression<Bool>) -> Self {
    changing { $0.having.append(predicate) }
  }

  func ordered(by orderings: [Ordering]) -> Self {
    changing { $0.orderings.append(contentsOf: orderings) }
  }

  func grouped(by expressions: [any LoomCore.Expression]) -> Self {
    changing { $0.groupBy.append(contentsOf: expressions) }
  }

  /// The namespace of the join at `position`, qualified as that join is.
  func joined<Columns: ColumnNamespace>(_ position: Int) -> Columns {
    Columns(qualifier: storage.core.joins[position].qualifier)
  }
}

extension Database {
  /// Starts a query over `type`, bound to this database.
  public nonisolated func from<T: Record>(_ type: T.Type) -> Query<T, T> {
    Query(storage: QueryStorage(database: self))
  }
}

extension Record {
  /// Starts an unbound query over `Self`. Execute it with `fetch(on:)`, or use it as a
  /// `ViewDefinition.query` or a subquery.
  public static func all() -> Query<Self, Self> {
    Query(storage: QueryStorage(database: nil))
  }
}
