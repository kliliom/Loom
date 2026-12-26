import LoomCore

extension QueryProtocol where Row: Bindable {
  /// The query as a scalar subquery expression, for `in(_:)` and comparisons.
  public var subquery: Subquery<Row> {
    Subquery(statement())
  }
}

/// A SELECT rendered as `(SELECT …)` inside another statement. Holds the rendered statement
/// (text and binders) of the query it was made from.
public struct Subquery<Value: Bindable>: LoomCore.Expression {
  /// The type of the one column the SELECT returns.
  public typealias ExpressionValue = Value

  let statement: SQLStatement

  /// A subquery over `statement`, which must be one SELECT of one column.
  public init(_ statement: SQLStatement) {
    self.statement = statement
  }

  /// Appends `(SELECT …)` with the binders of the SELECT.
  public func append(to builder: inout SQLBuilder) {
    builder.appendLiteral("(")
    appendSelect(to: &builder)
    builder.appendLiteral(")")
  }

  /// The SELECT without parentheses, with its binders.
  func appendSelect(to builder: inout SQLBuilder) {
    builder.appendLiteral(statement.sql)
    for binder in statement.binders {
      builder.appendBinder(binder)
    }
  }
}

/// `(needle IN (SELECT …))` / `(needle NOT IN (SELECT …))`, with exactly one pair of
/// parentheses around the SELECT.
public struct InSubquery<Needle: LoomCore.Expression, Value: Bindable>: LoomCore.Expression {
  /// A predicate.
  public typealias ExpressionValue = Bool

  let needle: Needle
  let subquery: Subquery<Value>
  let isNegated: Bool

  /// Appends the needle, `IN (` or `NOT IN (`, the SELECT with its binders, and `))`.
  public func append(to builder: inout SQLBuilder) {
    builder.appendLiteral("(")
    needle.append(to: &builder)
    builder.appendLiteral(isNegated ? "NOT IN (" : "IN (")
    subquery.appendSelect(to: &builder)
    builder.appendLiteral("))")
  }
}

extension LoomCore.Expression where ExpressionValue: Bindable {
  /// `(self IN (SELECT …))`. The subquery selects this expression's value type.
  public func `in`(_ subquery: Subquery<ExpressionValue>) -> InSubquery<Self, ExpressionValue> {
    InSubquery(needle: self, subquery: subquery, isNegated: false)
  }

  /// `(self NOT IN (SELECT …))`.
  public func notIn(_ subquery: Subquery<ExpressionValue>) -> InSubquery<Self, ExpressionValue> {
    InSubquery(needle: self, subquery: subquery, isNegated: true)
  }
}

extension LoomCore.Expression {
  /// For an optional-valued needle against a subquery of the wrapped type.
  public func `in`<Wrapped: Bindable>(_ subquery: Subquery<Wrapped>) -> InSubquery<Self, Wrapped>
  where ExpressionValue == Wrapped? {
    InSubquery(needle: self, subquery: subquery, isNegated: false)
  }

  /// `NOT IN` for an optional-valued needle against a subquery of the wrapped type.
  public func notIn<Wrapped: Bindable>(_ subquery: Subquery<Wrapped>) -> InSubquery<Self, Wrapped>
  where ExpressionValue == Wrapped? {
    InSubquery(needle: self, subquery: subquery, isNegated: true)
  }
}
