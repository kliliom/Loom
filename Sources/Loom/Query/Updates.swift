import LoomCore

/// One `"column" = <expression>` of a bulk update.
struct Assignment: Sendable {
  var column: String
  var value: any LoomCore.Expression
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
  var assignments: [Assignment] = []

  init() {}

  /// The column itself, for use on the right-hand side of an assignment.
  public subscript<V>(dynamicMember keyPath: KeyPath<From.Columns, ColumnExpression<V>>) -> ColumnExpression<V> {
    From.columns[keyPath: keyPath]
  }

  /// `"column" = ?`.
  public mutating func set<V: Bindable>(_ column: KeyPath<From.Columns, ColumnExpression<V>>, to value: V) {
    assign(From.columns[keyPath: column].columnName, value)
  }

  /// `"column" = <expression>`.
  public mutating func set<V: Bindable, E: LoomCore.Expression>(
    _ column: KeyPath<From.Columns, ColumnExpression<V>>,
    to expression: E
  ) where E.ExpressionValue == V {
    assign(From.columns[keyPath: column].columnName, expression)
  }

  /// A column assigned twice keeps the last assignment, at the place of the first
  /// (`03-query-dsl.md` §6.4 rule 23).
  private mutating func assign(_ column: String, _ value: any LoomCore.Expression) {
    if let position = assignments.firstIndex(where: { $0.column == column }) {
      assignments[position].value = value
    } else {
      assignments.append(Assignment(column: column, value: value))
    }
  }
}
