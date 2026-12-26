import LoomCore

/// What a query selects.
enum Selection: Sendable {
  /// Whole records: `From`, then the first `joined` joined records (`selectAll()`).
  case records(joined: Int)
  /// The expressions of a `select`, in order.
  case expressions([any LoomCore.Expression])
}

/// One `JOIN` of a query. It carries what rendering needs of the joined record
/// (`03-query-dsl.md` §6.2 rule 6).
struct JoinClause: Sendable {
  enum Kind: Sendable {
    case inner
    case left
  }

  var kind: Kind
  var tableName: String
  var alias: String?
  var columnNames: [String]
  var predicate: any LoomCore.Expression<Bool>

  /// The alias when one was given, otherwise the table name (§3.4).
  var qualifier: String { alias ?? tableName }
}

/// A selection with the decoder of its rows.
struct Projection<Row>: Sendable {
  var selection: Selection
  var decode: RowDecoder<Row>
}

/// The clauses of a query that do not depend on its row type, and their rendering
/// (`03-query-dsl.md` §6.2).
struct QueryCore: Sendable {
  var database: Database?
  var tableName: String
  /// `From.selectList`.
  var selectList: String
  var selection: Selection = .records(joined: 0)
  var joins: [JoinClause] = []
  var predicates: [any LoomCore.Expression<Bool>] = []
  var groupBy: [any LoomCore.Expression] = []
  var having: [any LoomCore.Expression<Bool>] = []
  var orderings: [Ordering] = []
  var limit: Int?
  var offset: Int?
  var isDistinct = false
  var loadsRelationships = true

  init(database: Database?, tableName: String, selectList: String) {
    self.database = database
    self.tableName = tableName
    self.selectList = selectList
  }
}

// MARK: - Joins

extension QueryCore {
  /// The qualifier of a new join, after checking that the query does not use it yet
  /// (§6.9 rule 42). Qualifiers compare without regard to ASCII case, as SQLite compares them.
  func qualifier(forJoining tableName: String, as alias: String?) -> String {
    let qualifier = alias ?? tableName
    let folded = Self.asciiLowercased(qualifier)
    let used = [self.tableName] + joins.map(\.qualifier)
    precondition(
      !used.contains { Self.asciiLowercased($0) == folded },
      "Query: the qualifier \"\(qualifier)\" is already used in this query; "
        + "give the join an alias with join(_:as:on:)"
    )
    return qualifier
  }

  func joining<Other: Record>(
    _ kind: JoinClause.Kind,
    _ other: Other.Type,
    as alias: String?,
    on predicate: any LoomCore.Expression<Bool>
  ) -> QueryCore {
    var copy = self
    copy.joins.append(
      JoinClause(
        kind: kind,
        tableName: Other.tableName,
        alias: alias,
        columnNames: Other.columnNames,
        predicate: predicate
      )
    )
    return copy
  }

  private static func asciiLowercased(_ text: String) -> String {
    String(
      String.UnicodeScalarView(
        text.unicodeScalars.map { scalar in
          (65...90).contains(scalar.value) ? Unicode.Scalar(UInt8(scalar.value + 32)) : scalar
        }
      )
    )
  }
}

// MARK: - Rendering

extension QueryCore {
  /// `true` for a query of whole records without a clause that changes the number of rows
  /// other than `WHERE`: the queries `fetchCount` counts in its short form (§6.2 rule 10).
  private var countsInShortForm: Bool {
    guard case .records = selection else {
      return false
    }
    return groupBy.isEmpty && having.isEmpty && !isDistinct && limit == nil && offset == nil
  }

  /// The SELECT of `fetch`, or of `fetchOne` with `limitOne` (§6.2 rules 5 and 11).
  func selectStatement(limitOne: Bool = false) -> SQLStatement {
    var builder = SQLBuilder()
    appendSelect(to: &builder, limitOne: limitOne)
    return builder.makeStatement()
  }

  /// The statement of `fetchCount` (§6.2 rule 10).
  func countStatement() -> SQLStatement {
    var builder = SQLBuilder()
    if countsInShortForm {
      builder.appendLiteral("SELECT COUNT(*) FROM")
      appendSource(to: &builder)
      appendWhere(to: &builder)
    } else {
      builder.appendLiteral("SELECT COUNT(*) FROM (")
      appendSelect(to: &builder, limitOne: false)
      builder.appendLiteral(")")
    }
    return builder.makeStatement()
  }

  /// `DELETE FROM "t" [WHERE …]` (§6.4).
  func deleteStatement() -> SQLStatement {
    var builder = SQLBuilder()
    builder.appendLiteral("DELETE FROM")
    builder.appendLiteral(quotedSQLIdentifier(tableName))
    appendWhere(to: &builder)
    return builder.makeStatement()
  }

  /// `UPDATE "t" SET … [WHERE …]`; `versionColumn` is bumped after the assignments (§6.4 rule 25).
  func updateStatement(_ assignments: [Assignment], bumping versionColumn: String?) -> SQLStatement {
    var builder = SQLBuilder()
    builder.appendLiteral("UPDATE")
    builder.appendLiteral(quotedSQLIdentifier(tableName))
    builder.appendLiteral("SET")
    for (position, assignment) in assignments.enumerated() {
      if position > 0 {
        builder.appendLiteral(",")
      }
      builder.appendLiteral("\(quotedSQLIdentifier(assignment.column)) =")
      assignment.value.append(to: &builder)
    }
    if let versionColumn {
      let column = quotedSQLIdentifier(versionColumn)
      builder.appendLiteral(", \(column) = (\(quotedSQLIdentifier(tableName)).\(column) + 1)")
    }
    appendWhere(to: &builder)
    return builder.makeStatement()
  }

  private func appendSelect(to builder: inout SQLBuilder, limitOne: Bool) {
    builder.appendLiteral(isDistinct ? "SELECT DISTINCT" : "SELECT")
    switch selection {
    case .records(let joined):
      var list = selectList
      for join in joins.prefix(joined) {
        let qualifier = quotedSQLIdentifier(join.qualifier)
        for column in join.columnNames {
          list += ", \(qualifier).\(quotedSQLIdentifier(column))"
        }
      }
      builder.appendLiteral(list)
    case .expressions(let expressions):
      Self.appendList(expressions, to: &builder)
    }
    builder.appendLiteral("FROM")
    appendSource(to: &builder)
    appendWhere(to: &builder)
    if !groupBy.isEmpty {
      builder.appendLiteral("GROUP BY")
      Self.appendList(groupBy, to: &builder)
    }
    if !having.isEmpty {
      builder.appendLiteral("HAVING")
      Self.appendConjunction(having, to: &builder)
    }
    if !orderings.isEmpty {
      builder.appendLiteral("ORDER BY")
      for (position, ordering) in orderings.enumerated() {
        if position > 0 {
          builder.appendLiteral(",")
        }
        ordering.append(to: &builder)
      }
    }
    appendLimit(to: &builder, limitOne: limitOne)
  }

  /// `"table"` and the joins.
  private func appendSource(to builder: inout SQLBuilder) {
    builder.appendLiteral(quotedSQLIdentifier(tableName))
    for join in joins {
      var clause = join.kind == .left ? "LEFT JOIN " : "JOIN "
      clause += quotedSQLIdentifier(join.tableName)
      if let alias = join.alias {
        clause += " AS \(quotedSQLIdentifier(alias))"
      }
      builder.appendLiteral(clause + " ON")
      join.predicate.append(to: &builder)
    }
  }

  private func appendWhere(to builder: inout SQLBuilder) {
    guard !predicates.isEmpty else {
      return
    }
    builder.appendLiteral("WHERE")
    Self.appendConjunction(predicates, to: &builder)
  }

  /// §6.2 rule 9: bound counts; the literals are the `1` of `fetchOne` and the `-1` of an
  /// offset without a limit.
  private func appendLimit(to builder: inout SQLBuilder, limitOne: Bool) {
    if limitOne {
      builder.appendLiteral("LIMIT 1")
    } else if let limit {
      builder.appendLiteral("LIMIT")
      limit.append(to: &builder)
    } else if offset != nil {
      builder.appendLiteral("LIMIT -1")
    }
    if let offset {
      builder.appendLiteral("OFFSET")
      offset.append(to: &builder)
    }
  }

  private static func appendList(_ expressions: [any LoomCore.Expression], to builder: inout SQLBuilder) {
    for (position, expression) in expressions.enumerated() {
      if position > 0 {
        builder.appendLiteral(",")
      }
      expression.append(to: &builder)
    }
  }

  /// The predicates folded from the left with `AND`, in the fragments a chain of LoomCore's
  /// `BinaryOperation` appends: `p1`, `( p1 AND p2 )`, `( ( p1 AND p2 ) AND p3 )` (§6.2 rule 8).
  private static func appendConjunction(_ predicates: [any LoomCore.Expression<Bool>], to builder: inout SQLBuilder) {
    for _ in predicates.dropFirst() {
      builder.appendLiteral("(")
    }
    for (position, predicate) in predicates.enumerated() {
      if position > 0 {
        builder.appendLiteral("AND")
      }
      predicate.append(to: &builder)
      if position > 0 {
        builder.appendLiteral(")")
      }
    }
  }
}
