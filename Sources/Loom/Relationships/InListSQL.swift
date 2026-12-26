import LoomCore

/// The one renderer of by-key `IN` statements (`02-identifiers.md` §6.7 rule 6,
/// `05-relationships.md` §6.4): relationship batches, `find(ids:)` and `delete(ids:)` all use
/// it, so Loom has one text per `(table, columns, bucket, order)` and not one per caller.
@DatabaseActor
enum InListSQL {
  /// Maximum number of keys bound by one `IN` list.
  nonisolated static let chunkSize = 500

  /// Sizes a chunk is padded to, so a table has at most ten `IN`-list texts per statement shape.
  nonisolated static let buckets: [Int] = [1, 2, 4, 8, 16, 32, 64, 128, 256, 500]

  private struct Key: Hashable {
    var isDelete: Bool
    var table: String
    var columns: [String]
    var count: Int
    var orderBy: [String]
  }

  private static var cache: [Key: String] = [:]

  /// `SELECT <selectList> FROM "<table>" WHERE "<table>"."<col>" IN (?, …)` for one column and
  /// `WHERE ("<table>"."<a>", "<table>"."<b>") IN (VALUES (?, ?), …)` for several, with
  /// `ORDER BY "<table>"."<col>"[, …]` when `orderBy` is not empty. `count` is the number of keys.
  static func select<R: Record>(_ record: R.Type, columns: [String], count: Int, orderBy: [String] = []) -> String {
    let key = Key(isDelete: false, table: R.tableName, columns: columns, count: count, orderBy: orderBy)
    if let sql = cache[key] {
      return sql
    }
    let table = quotedSQLIdentifier(R.tableName)
    var sql = "SELECT \(R.selectList) FROM \(table) WHERE \(predicate(table: table, columns: columns, count: count))"
    if !orderBy.isEmpty {
      sql += " ORDER BY " + orderBy.map { "\(table).\(quotedSQLIdentifier($0))" }.joined(separator: ", ")
    }
    cache[key] = sql
    return sql
  }

  /// `DELETE FROM "<table>" WHERE <the same predicate>`, without `RETURNING`: the caller reads the
  /// change count.
  static func delete<R: Record>(_ record: R.Type, columns: [String], count: Int) -> String {
    let key = Key(isDelete: true, table: R.tableName, columns: columns, count: count, orderBy: [])
    if let sql = cache[key] {
      return sql
    }
    let table = quotedSQLIdentifier(R.tableName)
    let sql = "DELETE FROM \(table) WHERE \(predicate(table: table, columns: columns, count: count))"
    cache[key] = sql
    return sql
  }

  /// The `IN` predicate, with no parentheses around it. `table` is already quoted.
  private static func predicate(table: String, columns: [String], count: Int) -> String {
    let qualified = columns.map { "\(table).\(quotedSQLIdentifier($0))" }
    if qualified.count == 1 {
      let placeholders = [String](repeating: "?", count: count).joined(separator: ", ")
      return "\(qualified[0]) IN (\(placeholders))"
    }
    // A row value on the left and a VALUES list on the right: the form SQLite documents for a
    // row-value IN. A parenthesised list of row values is not rendered.
    let group = "(" + [String](repeating: "?", count: qualified.count).joined(separator: ", ") + ")"
    let groups = [String](repeating: group, count: count).joined(separator: ", ")
    return "(\(qualified.joined(separator: ", "))) IN (VALUES \(groups))"
  }

  /// Splits `keys` into chunks of at most `chunkSize`, each padded to the next bucket size by
  /// repeating its last key. Duplicates in an `IN` list are harmless.
  nonisolated static func chunks<Key>(_ keys: [Key]) -> [[Key]] {
    var result: [[Key]] = []
    var start = 0
    while start < keys.count {
      let end = min(start + chunkSize, keys.count)
      var chunk = Array(keys[start..<end])
      if let last = chunk.last, let bucket = buckets.first(where: { $0 >= chunk.count }) {
        chunk.append(contentsOf: repeatElement(last, count: bucket - chunk.count))
      }
      result.append(chunk)
      start = end
    }
    return result
  }
}
