import LoomCore

/// The current schema of an application.
public struct Schema: Sendable {
  /// The `@Table` types of the application. The order does not matter for foreign keys:
  /// tables are created in dependency order, and tables that do not depend on each other keep
  /// the order given here.
  public var tables: [any TableRecord.Type]
  /// The `@View` types of the application, created after the tables in the order given: a
  /// view that reads another view must come after it.
  public var views: [any ViewRecord.Type]
  /// A schema of `tables` and `views`.
  public init(tables: [any TableRecord.Type], views: [any ViewRecord.Type] = []) {
    self.tables = tables
    self.views = views
  }

  /// All `CREATE` statements in dependency order, as one script: each statement is followed by
  /// a line feed, `;` and a line feed. The same `Schema` renders the same text
  /// in every process. For seeding migrations and tests. Throws what `createTableSQL()` throws.
  public func renderDDL() throws -> String {
    try createStatements().map { $0 + "\n;\n" }.joined()
  }

  /// The statements of `renderDDL()`, one element each and without terminators: every table in
  /// dependency order, each followed by its indexes, then the views in the order of `views`.
  func createStatements() throws -> [String] {
    var statements: [String] = []
    for table in tablesInDependencyOrder() {
      let schema = table.schema
      statements.append(try schema.createTableSQL())
      statements += schema.createIndexSQL()
    }
    statements += try createViewStatements().map(\.sql)
    return statements
  }

  /// `CREATE VIEW "name" AS <definition>` for each view, in the order of `views`. SQLite stores
  /// a view in exactly this form, so stored and rendered texts are equal when the definition
  /// is unchanged (§6.3 rule 19).
  func createViewStatements() throws -> [(name: String, sql: String)] {
    try views.map { view in
      (
        view.tableName,
        "CREATE VIEW \(quotedSQLIdentifier(view.tableName)) AS \(try view.definition.renderedSelect())"
      )
    }
  }

  /// `tables` sorted by foreign-key targets; the sort is stable (§6.1 rule 8). The next table is
  /// always the first one not placed yet whose targets are all placed. A target is matched by
  /// table name without regard to ASCII case; the table itself and tables the schema does not
  /// list do not count. When the remaining tables reference each other in a cycle, the first of
  /// them is placed.
  func tablesInDependencyOrder() -> [any TableRecord.Type] {
    let names = tables.map { SQLName.folded($0.tableName) }
    let listed = Set(names)
    let targets: [Set<String>] = tables.indices.map { index in
      var result = Set<String>()
      for foreignKey in tables[index].schema.foreignKeys {
        guard let target = foreignKey.resolvedTargetTable.map(SQLName.folded) else { continue }
        if target != names[index], listed.contains(target) {
          result.insert(target)
        }
      }
      return result
    }

    var placedNames = Set<String>()
    var isPlaced = [Bool](repeating: false, count: tables.count)
    var ordered: [any TableRecord.Type] = []
    ordered.reserveCapacity(tables.count)
    while ordered.count < tables.count {
      let remaining = tables.indices.filter { !isPlaced[$0] }
      guard let next = remaining.first(where: { targets[$0].isSubset(of: placedNames) }) ?? remaining.first else {
        break
      }
      isPlaced[next] = true
      placedNames.insert(names[next])
      ordered.append(tables[next])
    }
    return ordered
  }
}
