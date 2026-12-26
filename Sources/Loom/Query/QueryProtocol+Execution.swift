import LoomCore

// Execution does not depend on the joined tables: declared once, for every query type
// (`03-query-dsl.md` §3.5).
extension QueryProtocol {
  /// Renders the SELECT without executing it. This is the requirement of `SQLRenderable`,
  /// which lets an unbound query be a `ViewDefinition.query`.
  public func statement() -> SQLStatement {
    storage.core.selectStatement()
  }

  /// Executes the SELECT and decodes every row. Record rows get their relationships loaded
  /// unless `excludingRelationships()` was called.
  ///
  /// The SELECT runs inside `cached {}`. When relationships are loaded, the SELECT and the
  /// relationship statements run in one deferred transaction, or in the transaction the calling
  /// task is already in.
  ///
  /// - Parameter database: overrides the bound database; required for unbound queries.
  /// - Throws: `LoomORMError.unboundQuery` when the query is unbound and `database` is `nil`.
  @DatabaseActor
  public func fetch(on database: Database? = nil) async throws -> [Row] {
    try await rows(of: storage.core.selectStatement(), on: database)
  }

  /// `fetch` with `LIMIT 1`; returns the first row or `nil`. The `1` is a literal in the SQL
  /// text, not a bound value, and replaces any `limit` of the query. An `offset` is kept and
  /// stays bound: `LIMIT 1 OFFSET ?`.
  ///
  /// - Parameter database: overrides the bound database; required for unbound queries.
  /// - Throws: `LoomORMError.unboundQuery` when the query is unbound and `database` is `nil`.
  @DatabaseActor
  public func fetchOne(on database: Database? = nil) async throws -> Row? {
    try await rows(of: storage.core.selectStatement(limitOne: true), on: database).first
  }

  /// The number of rows `fetch` would return.
  ///
  /// A query of whole records (no `select`; `selectAll()` counts as whole records) without
  /// `GROUP BY`, `HAVING`, `DISTINCT`, `LIMIT` or `OFFSET` renders
  /// `SELECT COUNT(*) FROM "t" [<joins>] [WHERE …]`. Every other query, which includes every
  /// `select` projection, renders `SELECT COUNT(*) FROM (<query>)`, because the short form
  /// counts the wrong thing for it.
  ///
  /// - Parameter database: overrides the bound database; required for unbound queries.
  /// - Throws: `LoomORMError.unboundQuery` when the query is unbound and `database` is `nil`.
  @DatabaseActor
  public func fetchCount(on database: Database? = nil) async throws -> Int {
    let database = try boundDatabase(database)
    let statement = storage.core.countStatement()
    let counts = try await database.cached {
      try await database.query(statement) { stmt, index, _ in try Int.column(of: stmt, at: &index) }
    }
    database.warnIfOpenedWithoutConfiguration()
    return counts.first ?? 0
  }

  /// The argument, else the bound database (§6.7).
  func boundDatabase(_ database: Database?) throws -> Database {
    guard let database = database ?? storage.core.database else {
      throw LoomORMError.unboundQuery
    }
    return database
  }

  /// Runs `statement` inside `cached {}` and loads relationships when the rows are whole
  /// `From` records that have any, as one unit with the SELECT (§6.3 rules 19 and 20).
  @DatabaseActor
  private func rows(of statement: SQLStatement, on database: Database?) async throws -> [Row] {
    let database = try boundDatabase(database)
    let decode = storage.decode
    let loader = storage.core.loadsRelationships && From.hasRelationships ? storage.relationshipLoader : nil
    let rows = try await database.cached {
      guard let loader else {
        return try await database.query(statement) { stmt, index, _ in try decode(stmt, &index) }
      }
      let load: @DatabaseActor (Database) async throws -> [Row] = { database in
        var rows = try await database.query(statement) { stmt, index, _ in try decode(stmt, &index) }
        try await loader(&rows, database)
        return rows
      }
      // A transaction the calling task is already in is used as it is: a read has nothing to
      // roll back, so no savepoint.
      if database.isInTransaction {
        return try await load(database)
      }
      return try await database.transaction(kind: .deferred, load)
    }
    database.warnIfOpenedWithoutConfiguration()
    return rows
  }
}
