import LoomCore

/// One selected expression: the row is its value.
func projection<E: LoomCore.Expression>(_ expression: E) -> Projection<E.ExpressionValue>
where E.ExpressionValue: Bindable {
  Projection(
    selection: .expressions([expression]),
    decode: { stmt, index in try E.ExpressionValue.column(of: stmt, at: &index) }
  )
}

/// Two or more columns selected by key path: the row is the tuple of their values.
func projection<Columns, V0: Bindable, V1: Bindable, each V: Bindable>(
  of columns: Columns,
  _ first: KeyPath<Columns, ColumnExpression<V0>>,
  _ second: KeyPath<Columns, ColumnExpression<V1>>,
  _ rest: repeat KeyPath<Columns, ColumnExpression<each V>>
) -> Projection<(V0, V1, repeat each V)> {
  var expressions: [any LoomCore.Expression] = [columns[keyPath: first], columns[keyPath: second]]
  for keyPath in repeat each rest {
    expressions.append(columns[keyPath: keyPath])
  }
  return Projection(
    selection: .expressions(expressions),
    decode: { stmt, index in
      (
        try V0.column(of: stmt, at: &index),
        try V1.column(of: stmt, at: &index),
        repeat try (each V).column(of: stmt, at: &index)
      )
    }
  )
}

/// The expressions a `select` closure returns as a tuple: the row is the tuple of their values.
///
/// The closure is passed in before it is called, so that the fixed selections and the rest of
/// the caller's signature arrive as one pack; the two direct ways of taking the returned tuple
/// apart do not build (`03-query-dsl.md` §6.10 rule 46).
func projection<each T: LoomCore.Expression>(
  _ build: () -> (repeat each T)
) -> Projection<(repeat (each T).ExpressionValue)>
where repeat (each T).ExpressionValue: Bindable {
  let selected = build()
  var expressions: [any LoomCore.Expression] = []
  for expression in repeat each selected {
    expressions.append(expression)
  }
  return Projection(
    selection: .expressions(expressions),
    decode: { stmt, index in (repeat try (each T).ExpressionValue.column(of: stmt, at: &index)) }
  )
}
