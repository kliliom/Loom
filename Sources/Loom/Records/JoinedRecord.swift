import LoomCore

/// What a query can join: a record (`join`) or an optional record (`leftJoin`). `Columns` is
/// the namespace later clauses receive for the joined table.
///
/// `Record` refines this protocol and `Optional` conforms when it wraps a record.
/// Those are the only conformances; application types do not adopt it.
public protocol JoinedRecord: RowDecodable {
  /// The column namespace query closures receive for this record: the generated `Columns` type
  /// for a record, `NullableColumns` over it for an optional record.
  associatedtype Columns: ColumnNamespace
}
