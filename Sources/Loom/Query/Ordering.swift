import LoomCore

/// Sort direction for `order`.
public enum SortDirection: Sendable {
  /// `ASC`: smallest first.
  case asc
  /// `DESC`: largest first.
  case desc
}

/// `NULLS FIRST` / `NULLS LAST`.
public enum NullOrdering: Sendable {
  /// `NULLS FIRST`.
  case first
  /// `NULLS LAST`.
  case last
}

/// One `ORDER BY` term.
public struct Ordering: Sendable {
  let expression: any LoomCore.Expression
  let direction: SortDirection
  let nulls: NullOrdering?

  /// `expression ASC` or `expression DESC`, with `NULLS FIRST` or `NULLS LAST` when `nulls` is given.
  public init(_ expression: some LoomCore.Expression, _ direction: SortDirection = .asc, nulls: NullOrdering? = nil) {
    self.expression = expression
    self.direction = direction
    self.nulls = nulls
  }

  func append(to builder: inout SQLBuilder) {
    expression.append(to: &builder)
    var suffix = direction == .asc ? "ASC" : "DESC"
    switch nulls {
    case .first: suffix += " NULLS FIRST"
    case .last: suffix += " NULLS LAST"
    case nil: break
    }
    builder.appendLiteral(suffix)
  }
}

extension LoomCore.Expression {
  /// `expr ASC` for use inside `order { [...] }`.
  public func asc(nulls: NullOrdering? = nil) -> Ordering {
    Ordering(self, .asc, nulls: nulls)
  }

  /// `expr DESC` for use inside `order { [...] }`.
  public func desc(nulls: NullOrdering? = nil) -> Ordering {
    Ordering(self, .desc, nulls: nulls)
  }
}

// Clauses that do not depend on the joined tables: declared once, for every query type.
extension QueryProtocol {
  /// Orders by one column of `From`. Repeated calls append terms.
  public func order<V>(
    _ column: KeyPath<From.Columns, ColumnExpression<V>>,
    _ direction: SortDirection = .asc,
    nulls: NullOrdering? = nil
  ) -> Self {
    ordered(by: [Ordering(From.columns[keyPath: column], direction, nulls: nulls)])
  }

  /// `LIMIT n`. Bound as a parameter.
  public func limit(_ count: Int) -> Self {
    changing { $0.limit = count }
  }

  /// `OFFSET n`. Bound as a parameter. A query with an offset and no limit renders
  /// `LIMIT -1 OFFSET ?`.
  public func offset(_ count: Int) -> Self {
    changing { $0.offset = count }
  }

  /// `SELECT DISTINCT`.
  public func distinct() -> Self {
    changing { $0.isDistinct = true }
  }

  /// Skips relationship loading for record fetches. No effect on projections.
  public func excludingRelationships() -> Self {
    changing { $0.loadsRelationships = false }
  }
}
