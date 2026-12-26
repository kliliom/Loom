import LoomCore

extension LoomORMError {
  /// Maps a LoomCore error raised by a write against `table` to an ORM error.
  ///
  /// Returns `nil` when `error` is not a `LoomError` with `sqlite == .constraint`; callers
  /// rethrow such errors unchanged. `table` is the unquoted name of the table the statement
  /// wrote and fills `uniqueViolation`/`notNullViolation` when the message cannot be parsed;
  /// `columns` is then empty and `column` is `""`.
  public static func constraintError(from error: any Error, table: String) -> LoomORMError? {
    guard let loom = error as? LoomError, loom.sqlite == .constraint else {
      return nil
    }
    return constraintError(extended: loom.sqliteExtended, message: loom.message, table: table)
  }

  /// The case for a constraint failure with the extended code `extended` and SQLite's text
  /// `message` (`11-errors.md` §6.1 rules 2 to 5). The code selects the case; the message only
  /// fills associated values, with the one exception of a `RESTRICT` failure, which SQLite
  /// reports with the trigger code and the foreign-key text.
  static func constraintError(
    extended: SQLiteExtendedResultCode?,
    message: String,
    table: String
  ) -> LoomORMError {
    switch extended {
    case SQLiteExtendedResultCode.constraintUnique?, SQLiteExtendedResultCode.constraintPrimaryKey?:
      let parsed = parseUnique(message, table: table)
      return .uniqueViolation(table: parsed.table, columns: parsed.columns)
    case SQLiteExtendedResultCode.constraintForeignKey?:
      return .foreignKeyViolation(message: message)
    case SQLiteExtendedResultCode.constraintTrigger? where message == restrictMessage:
      return .foreignKeyViolation(message: message)
    case SQLiteExtendedResultCode.constraintNotNull?:
      let parsed = parseNotNull(message, table: table)
      return .notNullViolation(table: parsed.table, column: parsed.column)
    case SQLiteExtendedResultCode.constraintCheck?:
      return .checkViolation(message: text(of: message, after: checkPrefix) ?? message)
    default:
      return .constraintViolation(message: message)
    }
  }

  /// SQLite's fixed text for a foreign-key failure, `RESTRICT` included.
  private static let restrictMessage = "FOREIGN KEY constraint failed"
  private static let uniquePrefix = "UNIQUE constraint failed: "
  private static let notNullPrefix = "NOT NULL constraint failed: "
  private static let checkPrefix = "CHECK constraint failed: "

  /// The rest of `message` after `prefix`, `nil` when it does not start with it. A `String`:
  /// LoomCore declares a `Substring` of its own, the SQL function.
  private static func text(of message: String, after prefix: String) -> String? {
    message.hasPrefix(prefix) ? String(message.dropFirst(prefix.count)) : nil
  }

  /// The table and columns of a `UNIQUE` message, parsed in the order of §6.1 rule 4. A text
  /// that does not fit yields the `table` argument and no columns (rule 5).
  static func parseUnique(_ message: String, table: String) -> (table: String, columns: [String]) {
    let fallback = (table: table, columns: [String]())
    guard let list = text(of: message, after: uniquePrefix) else {
      return fallback
    }
    // An index name can hold "." and ", ", so this test precedes any splitting.
    if list.hasPrefix("index '") {
      return fallback
    }
    guard let dot = list.firstIndex(of: ".") else {
      return fallback
    }
    let parsedTable = String(list[..<dot])
    guard !parsedTable.isEmpty else {
      return fallback
    }
    let columns = list[list.index(after: dot)...].components(separatedBy: ", \(parsedTable).")
    guard !columns.contains(where: \.isEmpty) else {
      return fallback
    }
    return (parsedTable, columns)
  }

  /// The table and column of a `NOT NULL` message, split at the first `.`. A text that does
  /// not fit yields the `table` argument and `""` (rule 5).
  static func parseNotNull(_ message: String, table: String) -> (table: String, column: String) {
    let fallback = (table: table, column: "")
    guard let item = text(of: message, after: notNullPrefix), let dot = item.firstIndex(of: ".") else {
      return fallback
    }
    let parsedTable = String(item[..<dot])
    let column = String(item[item.index(after: dot)...])
    guard !parsedTable.isEmpty, !column.isEmpty else {
      return fallback
    }
    return (parsedTable, column)
  }
}
