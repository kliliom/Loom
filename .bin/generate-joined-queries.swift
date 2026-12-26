// Generates Sources/Loom/Query/JoinedQueries.swift: `Query2` to `Query5` and their members, which
// repeat one template (Specs/03-query-dsl.md §3.4, §6.9 rule 44). `Query` itself is written by hand
// in Sources/Loom/Query/Query.swift and is the template's reference.
//
// Usage: swift .bin/generate-joined-queries.swift            writes the file
//        swift .bin/generate-joined-queries.swift --print    prints it instead
//
// The generated file is checked in; building Loom runs no generator. `GeneratedSourceTests` runs
// this script with --print and fails when the output differs from the file.

import Foundation

/// The largest number of tables in one query (§6.9 rule 41).
let maximumTables = 5

let counts = ["", "one", "two", "three", "four"]

func joinedQuery(tables: Int) -> String {
  let joins = tables - 1
  let name = "Query\(tables)"
  let records = (1...joins).map { "J\($0)" }
  let recordList = records.joined(separator: ", ")
  let parameters = ["From: Record"] + records.map { "\($0): JoinedRecord" } + ["Row: Sendable"]
  var declaration = "public struct \(name)<\(parameters.joined(separator: ", "))>: QueryProtocol {"
  if declaration.count > 120 {
    declaration = "public struct \(name)<\n  \(parameters.joined(separator: ",\n  "))\n>: QueryProtocol {"
  }
  let namespaces = (["From.Columns"] + records.map { "\($0).Columns" }).joined(separator: ", ")
  let arguments = (["From.columns"] + (0..<joins).map { "joined(\($0))" }).joined(separator: ", ")
  let tuple = "(From, \(recordList))"
  let result = { (row: String) in "\(name)<From, \(recordList), \(row)>" }
  let expressionRow = "(E0.ExpressionValue, E1.ExpressionValue, repeat (each E).ExpressionValue)"
  let bindings = (1...joins).map { "    let c\($0): J\($0).Columns = joined(\($0 - 1))" }
    .joined(separator: "\n")
  let bound = (0...joins).map { "c\($0)" }.joined(separator: ", ")
  let reads = (["From"] + records).map { "              try \($0).read(from: stmt, startingAt: &index)" }
    .joined(separator: ",\n")
  let summary =
    joins == 1
    ? """
    /// A query over `From` and one joined record: what `join` and `leftJoin` return on a `Query`.
    /// A left-joined record appears as `Optional`. After `selectAll()` the row is a tuple of
    /// records.
    """
    : "/// A query over `From` and \(counts[joins]) joined records, in join order."

  var text = """
    \(summary)
    \(declaration)
      /// The clauses of the query. Opaque outside Loom; the clause methods read and write it.
      public var storage: QueryStorage<Self>

      init(storage: QueryStorage<Self>) {
        self.storage = storage
      }
    }

    extension \(name) {
      /// Adds a predicate; several calls are folded with `AND` in call order.
      public func `where`<E: LoomCore.Expression>(
        _ build: (\(namespaces)) -> E
      ) -> Self where E.ExpressionValue == Bool {
        filtered(by: build(\(arguments)))
      }

      /// Orders by arbitrary expressions over all tables. Repeated calls append terms.
      public func order(
        _ build: (\(namespaces)) -> [Ordering]
      ) -> Self {
        ordered(by: build(\(arguments)))
      }

      /// `GROUP BY` the given expressions. Repeated calls append terms.
      public func group(
        by build: (\(namespaces)) -> [any LoomCore.Expression]
      ) -> Self {
        grouped(by: build(\(arguments)))
      }

      /// `HAVING`; several calls are folded with `AND` in call order.
      public func having<E: LoomCore.Expression>(
        _ build: (\(namespaces)) -> E
      ) -> Self where E.ExpressionValue == Bool {
        filteredGroups(by: build(\(arguments)))
      }

      /// Selects one column of `From`; use the closure form for columns of joined tables.
      public func select<V: Bindable>(
        _ column: KeyPath<From.Columns, ColumnExpression<V>>
      ) -> \(result("V")) {
        \(result("V"))(storage: storage.projected(projection(From.columns[keyPath: column])))
      }

      /// Selects two or more columns of `From` as a tuple.
      public func select<V0: Bindable, V1: Bindable, each V: Bindable>(
        _ first: KeyPath<From.Columns, ColumnExpression<V0>>,
        _ second: KeyPath<From.Columns, ColumnExpression<V1>>,
        _ rest: repeat KeyPath<From.Columns, ColumnExpression<each V>>
      ) -> \(result("(V0, V1, repeat each V)")) {
        \(result("(V0, V1, repeat each V)"))(
          storage: storage.projected(projection(of: From.columns, first, second, repeat each rest))
        )
      }

      /// Selects one expression, which may be an aggregate.
      public func select<E: LoomCore.Expression>(
        _ build: (\(namespaces)) -> E
      ) -> \(result("E.ExpressionValue")) where E.ExpressionValue: Bindable {
        \(result("E.ExpressionValue"))(
          storage: storage.projected(projection(build(\(arguments))))
        )
      }

      /// Selects two or more expressions as a tuple.
      public func select<E0: LoomCore.Expression, E1: LoomCore.Expression, each E: LoomCore.Expression>(
        _ build: (\(namespaces)) -> (E0, E1, repeat each E)
      ) -> \(result(expressionRow))
      where E0.ExpressionValue: Bindable, E1.ExpressionValue: Bindable, repeat (each E).ExpressionValue: Bindable {
        let c0 = From.columns
    \(bindings)
        return \(result(expressionRow))(
          storage: storage.projected(projection { build(\(bound)) })
        )
      }

      /// Selects every table of the query as a tuple of records, `From` first, then the joined
      /// records in join order. A left-joined record appears as `Optional`.
      public func selectAll() -> \(result(tuple)) {
        \(result(tuple))(
          storage: storage.projected(
            Projection(
              selection: .records(joined: \(joins)),
              decode: { stmt, index in
                (
    \(reads)
                )
              }
            )
          )
        )
      }

    """

  for (method, kind, joined, article) in [
    ("join", "inner", "Other", "`JOIN other [AS alias] ON predicate`."),
    ("leftJoin", "left", "Other?", "`LEFT JOIN other [AS alias] ON predicate`; the joined record is `Optional`."),
  ] {
    let signature = """
        public func \(method)<Other: Record, E: LoomCore.Expression>(
          _ other: Other.Type,
          as alias: String? = nil,
          on build: (\(namespaces), Other.Columns) -> E
      """
    if tables == maximumTables {
      text += """

          /// Unavailable: a query joins at most \(joins) tables. Use a view or raw SQL for more.
          @available(*, unavailable, message: "a query joins at most \(joins) tables; use a view or raw SQL for more")
        \(signature)
          ) -> Never where E.ExpressionValue == Bool {
            fatalError("a query joins at most \(joins) tables")
          }

        """
    } else {
      let next = "Query\(tables + 1)"
      text += """

          /// \(article)
          ///
          /// The `on` closure takes the namespaces of every table already in the query, then the
          /// joined table's own. `alias` qualifies the joined table in later clauses and in the SQL;
          /// without one the table name does.
          ///
          /// - Precondition: no table of the query is already qualified with the alias, or with the
          ///   table name when there is no alias. A table joined twice needs an alias.
        \(signature)
          ) -> \(next)<From, \(recordList), \(joined), Row> where E.ExpressionValue == Bool {
            let added = Other.Columns(qualifier: storage.core.qualifier(forJoining: Other.tableName, as: alias))
            let predicate = build(\(arguments), added)
            return \(next)(storage: storage.retyped(core: storage.core.joining(.\(kind), other, as: alias, on: predicate)))
          }

        """
    }
  }
  return text + "}\n"
}

var output = """
  // Generated by .bin/generate-joined-queries.swift. Do not edit: change the script and run it.

  import LoomCore


  """
output += (2...maximumTables).map(joinedQuery).joined(separator: "\n")

if CommandLine.arguments.contains("--print") {
  print(output, terminator: "")
} else {
  let script = URL(fileURLWithPath: #filePath)
  let target = script.deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/Loom/Query/JoinedQueries.swift")
  try output.write(to: target, atomically: true, encoding: .utf8)
}
