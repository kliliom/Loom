import LoomCore

// Named forms of the comparison operators (`03-query-dsl.md` §3.6). Each name is declared once,
// here, and nowhere else in Loom: a second declaration under one of these names makes the time
// to type-check a long predicate exponential again (§6.5 rule 30).
extension LoomCore.Expression where ExpressionValue: Bindable {
  /// `(self = other)`: the named form of `==`.
  ///
  /// `other` is a value or an expression whose value type is this expression's, its optional,
  /// or its wrapped type. The `nil` literal is not accepted; use `isNull()`.
  public func eq<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where
    R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
    ExpressionValue.NonNull: Equatable
  {
    BinaryOperation(left: self, right: other, sqlOperator: "=")
  }

  /// `(self <> other)`: the named form of `!=`. Operands as for `eq`.
  public func neq<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where
    R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
    ExpressionValue.NonNull: Equatable
  {
    BinaryOperation(left: self, right: other, sqlOperator: "<>")
  }

  /// `(self < other)`: the named form of `<`. Operands as for `eq`, of a `Comparable` type.
  public func lt<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where
    R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
    ExpressionValue.NonNull: Comparable
  {
    BinaryOperation(left: self, right: other, sqlOperator: "<")
  }

  /// `(self > other)`: the named form of `>`.
  public func gt<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where
    R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
    ExpressionValue.NonNull: Comparable
  {
    BinaryOperation(left: self, right: other, sqlOperator: ">")
  }

  /// `(self <= other)`: the named form of `<=`.
  public func lte<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where
    R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
    ExpressionValue.NonNull: Comparable
  {
    BinaryOperation(left: self, right: other, sqlOperator: "<=")
  }

  /// `(self >= other)`: the named form of `>=`.
  public func gte<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where
    R.ExpressionValue: Bindable, R.ExpressionValue.NonNull == ExpressionValue.NonNull,
    ExpressionValue.NonNull: Comparable
  {
    BinaryOperation(left: self, right: other, sqlOperator: ">=")
  }
}

// Named forms of the connectives.
extension LoomCore.Expression where ExpressionValue == Bool {
  /// `(self AND other)`: the named form of `&&`.
  public func and<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where R.ExpressionValue == Bool {
    BinaryOperation(left: self, right: other, sqlOperator: "AND")
  }

  /// `(self OR other)`: the named form of `||`.
  public func or<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where R.ExpressionValue == Bool {
    BinaryOperation(left: self, right: other, sqlOperator: "OR")
  }
}

extension LoomCore.Expression where ExpressionValue: Bindable {
  /// SQL `IS`: null-safe equality with a value. `NULL IS NULL` is true. Renders `(expr IS ?)`.
  /// For an optional-valued expression the argument is optional, so a run-time `nil` works
  /// and so does the literal: `col.is(nil)`.
  public func `is`(_ value: ExpressionValue) -> BinaryOperation<Self, ExpressionValue, Bool> {
    BinaryOperation(left: self, right: value, sqlOperator: "IS")
  }

  /// SQL `IS NOT`.
  public func isNot(_ value: ExpressionValue) -> BinaryOperation<Self, ExpressionValue, Bool> {
    BinaryOperation(left: self, right: value, sqlOperator: "IS NOT")
  }

  /// SQL `IS` between two expressions of the same value type.
  public func `is`<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where R.ExpressionValue == ExpressionValue {
    BinaryOperation(left: self, right: other, sqlOperator: "IS")
  }

  /// SQL `IS NOT` between two expressions of the same value type.
  public func isNot<R: LoomCore.Expression>(_ other: R) -> BinaryOperation<Self, R, Bool>
  where R.ExpressionValue == ExpressionValue {
    BinaryOperation(left: self, right: other, sqlOperator: "IS NOT")
  }
}

/// `(operand BETWEEN ? AND ?)`.
public struct BetweenExpression<Operand: LoomCore.Expression, Bound: Bindable>: LoomCore.Expression {
  /// A predicate.
  public typealias ExpressionValue = Bool

  let operand: Operand
  let low: Bound
  let high: Bound

  /// Appends `(operand BETWEEN ? AND ?)` with both bounds bound.
  public func append(to builder: inout SQLBuilder) {
    builder.appendLiteral("(")
    operand.append(to: &builder)
    builder.appendLiteral("BETWEEN")
    low.append(to: &builder)
    builder.appendLiteral("AND")
    high.append(to: &builder)
    builder.appendLiteral(")")
  }
}

extension LoomCore.Expression where ExpressionValue: Bindable & Comparable {
  /// `(self BETWEEN low AND high)`, both bounds bound and inclusive.
  public func between(_ low: ExpressionValue, _ high: ExpressionValue) -> BetweenExpression<Self, ExpressionValue> {
    BetweenExpression(operand: self, low: low, high: high)
  }
}

extension LoomCore.Expression {
  /// For an optional-valued operand. NULL operands do not match.
  public func between<Wrapped: Bindable & Comparable>(
    _ low: Wrapped,
    _ high: Wrapped
  ) -> BetweenExpression<Self, Wrapped>
  where ExpressionValue == Wrapped? {
    BetweenExpression(operand: self, low: low, high: high)
  }
}
