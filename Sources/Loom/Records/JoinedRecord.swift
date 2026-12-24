import LoomCore

/// What a query can join: a record (`join`) or an optional record (`leftJoin`). `Columns` is
/// the namespace later clauses receive for the joined table.
///
/// `Record` refines this protocol (`01` §3.3) and `Optional` conforms when it wraps a record.
/// Those are the only conformances; application types do not adopt it.
public protocol JoinedRecord: RowDecodable {
  associatedtype Columns: ColumnNamespace
}

// Phase 4 (`03-query-dsl.md` §3.4) adds the `Optional` conformances (`RowDecodable` and
// `JoinedRecord` where `Wrapped: Record`) and `NullableColumns` together with the joins that
// use them. They are not declared in Phase 1.
